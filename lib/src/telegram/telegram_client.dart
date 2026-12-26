import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'td_engine.dart';
import 'telegram_api_keys.dart';
import 'telegram_models.dart';
import 'telegram_mods.dart';

/// Where sign-in stands, following TDLib's authorization states.
enum TgAuth {
  /// Not started, or TDLib is starting.
  starting,
  waitPhone,
  waitCode,
  waitPassword,

  /// The number has no Telegram account. Conest only logs in; it does not
  /// sign people up.
  noAccount,

  /// A QR code is shown for another Telegram app to scan.
  waitQr,
  ready,
  loggedOut,
  closed,
}

/// Ephemeral identity of a successful getMe for the pending relay batch.
/// Never persisted or sent to another device.
final class TelegramBridgeLogin {
  TelegramBridgeLogin._(this._actor);
  final int _actor;
}

/// A Telegram client over TDLib, the way other third-party clients are
/// built: chats, history, sending, files, reactions, folders. It signs in
/// with a phone number (code, then the 2FA password) or a QR code, never
/// signs up, and shows the sponsored messages Telegram requires in
/// channels. The login session lives in TDLib's own database on this
/// device, encrypted with a key kept in the vault, and is never copied to
/// other devices.
class TelegramClient extends ChangeNotifier {
  TelegramClient({
    required this.engine,
    required this.keys,
    required this.databaseDirectory,
    required this.filesDirectory,
    required this.databaseKey,
    TelegramMods? mods,
    this.languageCode = 'en',
    this.log,
    TelegramBridgeLogin? pausedBridgeLogin,
  }) : _resumingLogin = pausedBridgeLogin,
       mods = mods ?? TelegramMods();

  final TdEngine engine;
  final TelegramApiKeys keys;
  final String databaseDirectory;
  final String filesDirectory;

  /// Base64 of the 32 random bytes that encrypt TDLib's database.
  final String databaseKey;
  final TelegramMods mods;
  final String languageCode;
  final void Function(String line)? log;

  /// Called for each new message that arrives or is sent while the client
  /// runs (not for history loaded on request): the bridge to other devices.
  void Function(TgMessage message, TgChat chat)? onLiveMessage;

  TgAuth auth = TgAuth.starting;

  /// The tg://login link for the QR code while [auth] is waitQr.
  String? qrLink;

  /// Why the last sign-in step failed, in Telegram's words.
  String? authError;
  TelegramBridgeLogin? _resumingLogin;
  TelegramBridgeLogin? _login;
  bool _loggingOut = false;

  TelegramBridgeLogin? get bridgeLogin =>
      !_closed &&
          !_loggingOut &&
          auth == TgAuth.ready &&
          _login?._actor == selfUserId
      ? _login
      : null;

  int selfUserId = 0;
  // TDLib may re-enter ready without reporting closed first. While getMe
  // is outstanding, an earlier login cannot supply visible chat data.
  int _cachedActor = 0;
  String selfName = '';
  ({int actor, String name, Object revision})? _ownName;

  /// Opaque proof of the cached own name, scoped to this login. Compare
  /// by identity at use, never persist. No profile lookup is performed.
  Object? get ownNameRevision {
    final current = _ownName;
    if (_closed ||
        auth != TgAuth.ready ||
        current == null ||
        current.actor != selfUserId ||
        current.name != selfName ||
        current.name.trim().isEmpty) {
      return null;
    }
    return current.revision;
  }

  final Map<int, TgChat> chats = {};
  final Map<int, List<TgMessage>> _messages = {};
  // updateFile replaces progress only. Other history writes must invalidate
  // these locations before changing row order or file associations.
  static const _trackedFiles = 8;
  static const _locationsPerFile = 256;
  final _fileLocations = <int, List<({int chat, int index, int message})>>{};
  final Map<int, String> userNames = {};

  /// Users that are bots (their chats get no plugin command expansion).
  final Set<int> botUsers = {};
  List<TgFolder> folders = const [];
  final Map<int, TgFile> files = {};
  StreamSubscription<Map<String, dynamic>>? _subscription;
  bool _closed = false;
  int _startupGeneration = 0;
  VoidCallback? _retryChats;

  /// Single-use recovery for this login. Cached chats remain available.
  VoidCallback? get retryChats => _retryChats;
  final Set<int> _fullyLoaded = {};
  final _historyTurns = <int, Object>{};
  // Keep displayable rows from malformed replies without granting a read
  // on this window, even if a different screen reopens it.
  final _partialHistory = Expando<bool>();

  bool _needsLatest(int id) {
    final window = _messages[id];
    return window != null && _partialHistory[window] == true;
  }

  final _unreadAnchors =
      <int, ({TgChat chat, int actor, int marker, int id})>{};

  /// Only ordered history fetched from the latest row through the exact inbox
  /// marker can prove an anchor. Sparse cached IDs cannot.
  int? firstUnreadAnchor(int chatId) {
    final anchor = _unreadAnchors[chatId];
    if (anchor == null) return null;
    final chat = chats[chatId];
    if (identical(anchor.chat, chat) &&
        auth == TgAuth.ready &&
        selfUserId == anchor.actor &&
        chat!.unread > 0 &&
        chat.currentInboxMarker == anchor.marker) {
      final message = visibleMessage(chatId, anchor.id);
      if (message != null &&
          !message.outgoing &&
          message.content.kind != TgContentKind.deleted) {
        return anchor.id;
      }
    }
    _unreadAnchors.remove(chatId);
    return null;
  }

  void _noteHistoryChange(int chatId) {
    _historyTurns.remove(chatId);
    _unreadAnchors.remove(chatId);
  }

  /// A preview can exist without a loaded history. Apply the same filters
  /// at display time, while the exact chat and message are still current.
  bool showsPreview(TelegramBridgeLogin? login, TgChat chat, TgMessage? message) =>
      login != null &&
      identical(login, bridgeLogin) &&
      identical(chats[chat.id], chat) &&
      identical(chat.lastMessage, message) &&
      (message == null ||
          (message.chatId == chat.id &&
              ((mods.hiddenWords.isEmpty && mods.plugins.isEmpty) ||
                  !mods.hidden(message))));

  /// Messages of [chatId], oldest first, without those mods hide.
  List<TgMessage> messagesOf(int chatId) {
    if (auth != TgAuth.ready || selfUserId <= 0) return const [];
    return [
      for (final message in _messages[chatId] ?? const <TgMessage>[])
        if (!mods.hidden(message)) message,
    ];
  }

  /// Whether [chatId]'s whole history is loaded.
  bool historyComplete(int chatId) => _fullyLoaded.contains(chatId);

  /// Older rows would be immediately evicted, even when filters hide rows.
  bool historyWindowFull(int chatId) =>
      (_messages[chatId]?.length ?? 0) >= maxTelegramMessagesPerChat;

  TelegramEarlierHistory? _earlier;
  // Closing a route cannot cancel an already-issued TDLib request.
  bool _earlierPending = false;

  bool canBrowseEarlier(TgChat chat) =>
      !_closed &&
      auth == TgAuth.ready &&
      selfUserId > 0 &&
      chat.id != 0 &&
      identical(chats[chat.id], chat) &&
      historyWindowFull(chat.id) &&
      !historyComplete(chat.id) &&
      _messages[chat.id]!.first.id > 0 &&
      const {
        TgChatKind.private,
        TgChatKind.saved,
        TgChatKind.group,
      }.contains(chat.kind);

  TelegramEarlierHistory? earlierHistory(TgChat chat) {
    if (_earlier != null || !canBrowseEarlier(chat)) return null;
    final boundary = _messages[chat.id]!.first.id;
    return _earlier = TelegramEarlierHistory._(this, chat, boundary);
  }

  /// The chats of a list (`main`, `archive`, `folder:<id>`), newest first.
  List<TgChat> chatList([String list = 'main']) {
    if (auth != TgAuth.ready || selfUserId <= 0) return const [];
    final shown = [
      for (final chat in chats.values)
        if (chat.orders.containsKey(list)) chat,
    ]..sort((a, b) => b.orders[list]!.compareTo(a.orders[list]!));
    return shown;
  }

  String nameOf(int userId) => userNames[userId] ?? '';

  /// Starts TDLib. Sign-in then proceeds through [auth].
  Future<void> start() async {
    _subscription = engine.updates.listen((update) {
      try {
        _onUpdate(update);
      } catch (error) {
        log?.call('Telegram: update ${update['@type']} not taken: $error');
      }
    });
    // The first request makes TDLib report its authorization state.
    unawaited(
      engine
          .send({'@type': 'getOption', 'name': 'version'})
          .then<void>((_) {})
          .catchError((Object error) {
            log?.call('Telegram: start failed: $error');
          }),
    );
  }

  Future<void> close() async {
    _fileLocations.clear();
    _closed = true;
    _earlier?.close();
    _historyTurns.clear();
    _unreadAnchors.clear();
    await _subscription?.cancel();
    await engine.close();
  }

  /// Tells listeners something outside the client changed (mod settings).
  void refresh() {
    _earlier?.close();
    notifyListeners();
  }

  void _set(TgAuth next) {
    auth = next;
    notifyListeners();
  }

  // Sign-in.

  Future<void> _sendParameters() async {
    try {
      await _tdlibParameters();
    } catch (error) {
      authError = '$error';
      notifyListeners();
    }
  }

  Future<void> _sendEncryptionKey() async {
    try {
      await engine.send({
        '@type': 'checkDatabaseEncryptionKey',
        'encryption_key': databaseKey,
      });
    } catch (error) {
      authError = '$error';
      notifyListeners();
    }
  }

  Future<Map<String, dynamic>> _tdlibParameters() => engine.send({
    '@type': 'setTdlibParameters',
    'use_test_dc': false,
    'database_directory': databaseDirectory,
    'files_directory': filesDirectory,
    'database_encryption_key': databaseKey,
    'use_file_database': true,
    'use_chat_info_database': true,
    'use_message_database': true,
    'use_secret_chats': false,
    'api_id': keys.apiId,
    'api_hash': keys.apiHash,
    'system_language_code': languageCode,
    'device_model': 'Conest (unofficial Telegram client)',
    'system_version': 'Conest',
    'application_version': 'Conest',
  });

  Future<void> _authStep(Map<String, Object?> request) async {
    authError = null;
    try {
      await engine.send(request);
    } on TdError catch (error) {
      authError = error.message;
      notifyListeners();
      rethrow;
    }
  }

  Future<void> submitPhone(String phone) => _authStep({
    '@type': 'setAuthenticationPhoneNumber',
    'phone_number': phone.trim(),
  });

  Future<void> submitCode(String code) =>
      _authStep({'@type': 'checkAuthenticationCode', 'code': code.trim()});

  Future<void> submitPassword(String password) =>
      _authStep({'@type': 'checkAuthenticationPassword', 'password': password});

  Future<void> requestQrLogin() => _authStep({
    '@type': 'requestQrCodeAuthentication',
    'other_user_ids': <int>[],
  });

  /// Ends the session on Telegram's side and clears TDLib's database here.
  Future<void> logOut() async {
    _loggingOut = true;
    _resumingLogin = null;
    _login = null;
    await engine.send({'@type': 'logOut'});
  }

  // Updates.

  void _onUpdate(Map<String, dynamic> update) {
    _earlier?._observe(update);
    switch (update['@type']) {
      case 'updateAuthorizationState':
        _onAuthState(update['authorization_state']);
      case 'updateNewChat':
        _putChat(update['chat']);
      case 'updateChatTitle':
        final chat = chats[tdInt(update['chat_id'])];
        if (chat != null) {
          chat.title = tdText(update['title'], maxTelegramNameChars);
          notifyListeners();
        }
      case 'updateChatLastMessage':
        final chat = chats[tdInt(update['chat_id'])];
        if (chat != null) {
          _historyTurns.remove(chat.id);
          chat.lastMessage = TgMessage.parse(update['last_message']);
          for (final position in _list(update['positions'])) {
            chat.applyPosition(position);
          }
          notifyListeners();
        }
      case 'updateChatPosition':
        final chat = chats[tdInt(update['chat_id'])];
        if (chat != null) {
          chat.applyPosition(update['position']);
          notifyListeners();
        }
      case 'updateChatReadInbox':
        final chat = chats[tdInt(update['chat_id'])];
        if (chat != null && chat.applyInbox(update)) {
          _noteHistoryChange(chat.id);
          notifyListeners();
        }
      case 'updateChatPermissions':
        final chat = chats[tdInt(update['chat_id'])];
        final permissions = update['permissions'];
        // A restriction can retire an open composer. Lifting a default
        // restriction alone does not establish this account's right to post.
        if (chat != null &&
            chat.canPost &&
            permissions is Map &&
            permissions['can_send_basic_messages'] == false) {
          chat.canPost = false;
          notifyListeners();
        }
      case 'updateChatNotificationSettings':
        final chat = chats[tdInt(update['chat_id'])];
        if (chat != null) {
          chat.muted = TgChat.parse({
            'id': chat.id,
            'notification_settings': update['notification_settings'],
          }, selfUserId: selfUserId)!.muted;
          notifyListeners();
        }
      case 'updateChatFolders':
        folders = [
          for (final folder in _list(update['chat_folders']).take(64))
            ?TgFolder.parse(folder),
        ];
        notifyListeners();
      case 'updateUser':
        _putUser(update['user']);
      case 'updateNewMessage':
        final message = TgMessage.parse(update['message']);
        if (message != null) _addMessage(message, live: true);
      case 'updateMessageContent':
        _changeMessage(
          tdInt(update['chat_id']),
          tdInt(update['message_id']),
          (message) =>
              message.copyWith(content: TgContent.parse(update['new_content'])),
          previewContent: true,
        );
      case 'updateMessageEdited':
        final date = tdInt(update['edit_date']);
        final editedAt = date == null ? null : tdDateTime(date);
        if (date != null && editedAt == null) break;
        _changeMessage(
          tdInt(update['chat_id']),
          tdInt(update['message_id']),
          (message) => message.copyWith(
            editedAt: editedAt,
          ),
        );
      case 'updateMessageInteractionInfo':
        final (counts, mine) = TgMessage.parseReactions(
          update['interaction_info'],
        );
        _changeMessage(
          tdInt(update['chat_id']),
          tdInt(update['message_id']),
          (message) => message.copyWith(reactions: counts, myReactions: mine),
        );
      case 'updateDeleteMessages':
        _onDeleted(update);
      case 'updateMessageSendSucceeded':
        final message = TgMessage.parse(update['message']);
        final old = tdInt(update['old_message_id']);
        if (message != null && old != null) {
          final list = _messages[message.chatId];
          _fileLocations.clear();
          list?.removeWhere((m) => m.id == old);
          final chat = chats[message.chatId];
          final last = chat?.lastMessage;
          if (auth == TgAuth.ready &&
              selfUserId > 0 &&
              last != null &&
              last.chatId == message.chatId &&
              last.id == old &&
              last.outgoing &&
              last.sendState == TgSendState.sending &&
              message.outgoing &&
              message.sendState == TgSendState.sent) {
            // The final ID can be lower than the temporary ID. Compare it
            // against the remaining timeline, including intervening messages.
            chat!.lastMessage = list?.lastOrNull;
          }
          _addMessage(message);
          _relay(message);
        }
      case 'updateMessageSendFailed':
        _changeMessage(
          tdInt(update['chat_id']) ??
              (update['message'] is Map
                  ? tdInt((update['message'] as Map)['chat_id'])
                  : null),
          tdInt(update['old_message_id']),
          (message) => message.copyWith(sendState: TgSendState.failed),
          previewIf: (message) {
            if (bridgeLogin == null ||
                !message.outgoing ||
                message.sendState != TgSendState.sending) {
              return false;
            }
            final reported = update['message'];
            final parsed = TgMessage.parse(reported);
            return parsed != null &&
                parsed.chatId == message.chatId &&
                parsed.outgoing;
          },
        );
      case 'updateFile':
        _onFile(update['file']);
    }
  }

  Iterable<Object?> _list(Object? value) =>
      value is List ? value.take(256) : const [];

  void _onAuthState(Object? state) {
    _retryChats = null;
    _login = null;
    if (state is! Map) {
      _loggingOut = true;
      _resumingLogin = null;
      return;
    }
    // A temporary stop may resume directly into ready. Any challenge,
    // revocation or unknown transition breaks that continuity.
    final previous = _resumingLogin;
    final type = state['@type'];
    if (type != 'authorizationStateWaitTdlibParameters' &&
        type != 'authorizationStateWaitEncryptionKey') {
      _resumingLogin = null;
    }
    _fileLocations.clear();
    _ownName = null;
    _historyTurns.clear();
    _unreadAnchors.clear();
    final generation = ++_startupGeneration;
    switch (state['@type']) {
      case 'authorizationStateWaitTdlibParameters':
        _set(TgAuth.starting);
        unawaited(_sendParameters());
      case 'authorizationStateWaitEncryptionKey':
        unawaited(_sendEncryptionKey());
      case 'authorizationStateWaitPhoneNumber':
        qrLink = null;
        _set(TgAuth.waitPhone);
      case 'authorizationStateWaitOtherDeviceConfirmation':
        qrLink = tdText(state['link'], 512);
        _set(TgAuth.waitQr);
      case 'authorizationStateWaitCode':
        _set(TgAuth.waitCode);
      case 'authorizationStateWaitPassword':
        _set(TgAuth.waitPassword);
      case 'authorizationStateWaitRegistration':
        // Log in only: a number without an account is not signed up here.
        _set(TgAuth.noAccount);
      case 'authorizationStateReady':
        selfUserId = 0;
        selfName = '';
        _loggingOut = false;
        _set(TgAuth.ready);
        unawaited(_afterReady(generation, previous));
      case 'authorizationStateLoggingOut':
        _set(TgAuth.loggedOut);
      case 'authorizationStateClosing':
      case 'authorizationStateClosed':
        _clear();
        _set(_closed ? TgAuth.closed : TgAuth.loggedOut);
    }
  }

  void _clear() {
    chats.clear();
    _fileLocations.clear();
    _messages.clear();
    userNames.clear();
    botUsers.clear();
    _cachedActor = 0;
    files.clear();
    _fullyLoaded.clear();
    _historyTurns.clear();
    _unreadAnchors.clear();
    folders = const [];
    selfUserId = 0;
    selfName = '';
  }

  bool _startupCurrent(int generation) =>
      !_closed &&
      !_loggingOut &&
      generation == _startupGeneration &&
      auth == TgAuth.ready;

  void _offerChatRetry(int generation, Future<void> Function() action) {
    final actor = selfUserId;
    void retry() {
      if (!identical(_retryChats, retry) ||
          !_startupCurrent(generation) ||
          selfUserId != actor) {
        return;
      }
      _retryChats = null;
      notifyListeners();
      if (_startupCurrent(generation) && selfUserId == actor) {
        unawaited(action());
      }
    }

    _retryChats = retry;
    notifyListeners();
  }

  Future<void> _afterReady(int generation, TelegramBridgeLogin? previous) async {
    bool current() => _startupCurrent(generation);
    if (!current()) return;
    try {
      final me = await engine.send({'@type': 'getMe'});
      if (!current()) return;
      final actor = tdInt(me['id']) ?? 0;
      final confirmed = me['@type'] == 'user' &&
          actor > 0 &&
          tdDecimalInt(me['id']) == actor;
      if (_cachedActor != 0 && (!confirmed || _cachedActor != actor)) _clear();
      selfUserId = actor;
      _cachedActor = actor;
      if (!_loggingOut && confirmed) {
        _login = previous?._actor == selfUserId
            ? previous
            : TelegramBridgeLogin._(selfUserId);
      }
      selfName = '';
      _putUser(me, own: true);
      if (!current()) return;
    } catch (error) {
      if (!current()) return;
      log?.call('Telegram: loading chats failed: $error');
      _offerChatRetry(generation, () => _afterReady(generation, null));
      return;
    }
    await _loadChatLists(generation, const ['chatListMain', 'chatListArchive']);
  }

  Future<void> _loadChatLists(int generation, List<String> lists) async {
    final actor = selfUserId;
    final failed = <String>[];
    for (final list in lists) {
      try {
        await engine.send({
          '@type': 'loadChats',
          'chat_list': {'@type': list},
          'limit': 100,
        });
      } catch (error) {
        // TDLib answers 404 once everything in this list is loaded.
        if (error is! TdError || error.code != 404) failed.add(list);
      }
      if (!_startupCurrent(generation) || selfUserId != actor) return;
    }
    if (failed.isEmpty) {
      notifyListeners();
    } else {
      _offerChatRetry(generation, () => _loadChatLists(generation, failed));
    }
  }

  void _putUser(Object? user, {bool own = false}) {
    if (user is! Map) return;
    final id = tdInt(user['id']);
    if (id == null) return;
    final name = [
      tdText(user['first_name'], 100),
      tdText(user['last_name'], 100),
    ].where((part) => part.isNotEmpty).join(' ');
    if (id > 0 && id == selfUserId && (own || _ownName?.actor == id)) {
      selfName = name;
      final valid = user['@type'] == 'user' &&
          (user['id'] == id || user['id'] == id.toString());
      if (!valid) {
        _ownName = null;
      } else if (_ownName?.name != name) {
        _ownName = (actor: id, name: name, revision: Object());
      }
    }
    final type = user['type'];
    if (type is Map && type['@type'] == 'userTypeBot') {
      if (botUsers.length < 20000) botUsers.add(id);
    } else {
      botUsers.remove(id);
    }
    if (userNames.length < 20000 || userNames.containsKey(id)) {
      userNames[id] = name;
    }
    final chat = chats.values.where((c) => c.userId == id).firstOrNull;
    if (chat != null && chat.kind == TgChatKind.private && name.isNotEmpty) {
      chat.title = name;
    }
    notifyListeners();
  }

  void _putChat(Object? json) {
    if (json is! Map) return;
    final chat = TgChat.parse(
      json,
      selfUserId: selfUserId,
      previous: chats[tdInt(json['id'])],
    );
    if (chat == null) return;
    if (chats.length >= maxTelegramChats && !chats.containsKey(chat.id)) {
      // Keep the most recently active chats.
      final oldest = chats.values.toList()
        ..sort(
          (a, b) => (a.orders['main'] ?? 0).compareTo(b.orders['main'] ?? 0),
        );
      final removed = oldest.first.id;
      chats.remove(removed);
      if (_messages.remove(removed) != null) _fileLocations.clear();
      _fullyLoaded.remove(removed);
      _noteHistoryChange(removed);
    }
    if (chat.kind == TgChatKind.saved && chat.title.isEmpty) {
      chat.title = 'Saved Messages';
    }
    _noteHistoryChange(chat.id);
    chats[chat.id] = chat;
    if (_earlier?.current == false) _earlier?.close();
    notifyListeners();
  }

  void _relay(TgMessage message) {
    final chat = chats[message.chatId];
    if (chat != null) onLiveMessage?.call(message, chat);
  }

  void _addMessage(TgMessage message, {bool live = false}) {
    _noteHistoryChange(message.chatId);
    _fileLocations.clear();
    final list = _messages.putIfAbsent(message.chatId, () => []);
    final index = list.indexWhere((m) => m.id == message.id);
    if (index >= 0) {
      list[index] = message;
    } else {
      list.add(message);
      list.sort((a, b) => a.id.compareTo(b.id));
      // Pending outgoing messages are relayed once, when they are sent.
      if (live && message.sendState == TgSendState.sent) _relay(message);
      while (list.length > maxTelegramMessagesPerChat) {
        _fileLocations.clear();
        list.removeAt(0);
      }
    }
    final chat = chats[message.chatId];
    if (chat != null &&
        (chat.lastMessage == null || message.id >= chat.lastMessage!.id)) {
      chat.lastMessage = message;
    }
    notifyListeners();
  }

  void _changeMessage(
    int? chatId,
    int? messageId,
    TgMessage Function(TgMessage message) change, {
    bool previewContent = false,
    bool Function(TgMessage)? previewIf,
  }) {
    // A changed row may be on the pending page but outside the cache.
    if (chatId != null) _historyTurns.remove(chatId);
    final list = chatId == null ? null : _messages[chatId];
    final index = list?.indexWhere((m) => m.id == messageId) ?? -1;
    if (list == null || index < 0) {
      // Unopened chats have a preview independent of the history window.
      if ((!previewContent && previewIf == null) ||
          auth != TgAuth.ready ||
          selfUserId <= 0) {
        return;
      }
      final chat = chats[chatId];
      final last = chat?.lastMessage;
      if (last == null ||
          last.chatId != chatId ||
          last.id != messageId ||
          last.content.kind == TgContentKind.deleted ||
          (previewIf != null && !previewIf(last))) {
        return;
      }
      chat!.lastMessage = change(last);
      notifyListeners();
      return;
    }
    if (previewContent && list[index].content.kind == TgContentKind.deleted) {
      return;
    }
    if (chatId != null) _noteHistoryChange(chatId);
    _fileLocations.clear();
    list[index] = change(list[index]);
    final chat = chats[chatId];
    if (chat?.lastMessage?.id == messageId) chat!.lastMessage = list[index];
    notifyListeners();
  }

  void _onDeleted(Map<String, dynamic> update) {
    // Only deletions that really happened; a cache eviction is not one.
    if (update['is_permanent'] != true || update['from_cache'] == true) return;
    final chatId = tdInt(update['chat_id']);
    if (chatId != null) _noteHistoryChange(chatId);
    final list = chatId == null ? null : _messages[chatId];
    _fileLocations.clear();
    final ids = {for (final id in _list(update['message_ids'])) tdInt(id)};
    final chat = chats[chatId];
    final last = chat?.lastMessage;
    var cachedLast = false;
    for (var i = 0; list != null && i < list.length; i++) {
      if (!ids.contains(list[i].id)) continue;
      if (last?.id == list[i].id) cachedLast = true;
      if (mods.deletedNotice && !list[i].outgoing) {
        // A notice only: the content is dropped, not kept.
        list[i] = list[i].copyWith(content: TgContent.deleted);
      } else {
        list.removeAt(i--);
      }
    }
    if (cachedLast) {
      chat!.lastMessage = list!.lastOrNull;
    } else if (last != null &&
        last.chatId == chatId &&
        auth == TgAuth.ready &&
        selfUserId > 0 &&
        ids.contains(last.id) &&
        last.content.kind != TgContentKind.deleted) {
      // An incomplete cache cannot prove which older row is now latest.
      chat!.lastMessage = mods.deletedNotice && !last.outgoing
          ? last.copyWith(content: TgContent.deleted)
          : null;
    } else if (list == null) {
      return;
    }
    notifyListeners();
  }

  void _onFile(Object? json) {
    if (json is! Map) return;
    final id = tdInt(json['id']);
    if (id == null) return;
    final previous = files[id];
    final next = (previous ?? TgFile(id: id)).withProgress(
      Map<String, dynamic>.from(json),
    );
    if (files.length < 2000 || previous != null) files[id] = next;
    _refreshFileRows(id, next);
    notifyListeners();
  }

  @visibleForTesting
  int? cachedFileRowsForTesting(int id) => _fileLocations[id]?.length;

  void _refreshFileRows(int id, TgFile next) {
    void refresh(List<TgMessage> rows, int index) {
      final message = rows[index];
      _historyTurns.remove(message.chatId);
      rows[index] = message.copyWith(
        content: message.content.withFile(
          TgFile(
            id: id,
            name: message.content.file!.name,
            size: next.size,
            path: next.path,
            downloading: next.downloading,
            downloadedBytes: next.downloadedBytes,
          ),
        ),
      );
    }

    final cached = _fileLocations[id];
    if (cached != null) {
      final valid = cached.every((location) {
        final rows = _messages[location.chat];
        return rows != null &&
            location.index < rows.length &&
            rows[location.index].id == location.message &&
            rows[location.index].content.file?.id == id;
      });
      if (valid) {
        for (final location in cached) {
          refresh(_messages[location.chat]!, location.index);
        }
        return;
      }
      _fileLocations.remove(id);
    }

    final locations = <({int chat, int index, int message})>[];
    var overflow = false;
    for (final rows in _messages.values) {
      for (var i = 0; i < rows.length; i++) {
        final row = rows[i];
        if (row.content.file?.id != id) continue;
        refresh(rows, i);
        if (locations.length < _locationsPerFile) {
          locations.add((chat: row.chatId, index: i, message: row.id));
        } else {
          overflow = true;
        }
      }
    }
    // Never use a partial index. An eviction only costs a fresh scan.
    if (overflow) return;
    if (_fileLocations.length >= _trackedFiles) {
      _fileLocations.remove(_fileLocations.keys.first);
    }
    _fileLocations[id] = locations;
  }

  // Chats.

  /// False keeps automatic read-through disabled for this open turn. A
  /// partially valid page can still supply independently valid display rows.
  Future<bool> openChat(
    int chatId, {
    bool Function()? stillCurrent,
    bool captureUnread = false,
    bool refreshLatest = false,
    void Function()? onOpened,
  }) async {
    final generation = _startupGeneration;
    final actor = selfUserId;
    final chat = chats[chatId];
    bool current() =>
        (stillCurrent?.call() ?? true) &&
        !_closed &&
        generation == _startupGeneration &&
        selfUserId == actor &&
        identical(chat, chats[chatId]);

    await engine.send({'@type': 'openChat', 'chat_id': chatId});
    if (!current()) return false;
    onOpened?.call();
    return loadOpeningPage(
      chatId,
      stillCurrent: current,
      captureUnread: captureUnread,
      refreshLatest: refreshLatest,
    );
  }

  /// Retry a failed history fetch without reopening a chat TDLib already
  /// accepted. A live row during the outage does not fill the missing page.
  Future<bool> loadOpeningPage(
    int chatId, {
    required bool Function() stillCurrent,
    required bool captureUnread,
    bool refreshLatest = true,
  }) async {
    final actor = selfUserId;
    final chat = chats[chatId];
    if (!stillCurrent() || _closed || auth != TgAuth.ready || actor <= 0 ||
        chat == null) {
      return false;
    }
    final marker = chat.currentInboxMarker;
    if (captureUnread && chat.unread > 0 && marker != null && marker > 0) {
      return _captureUnread(chat, actor, marker, stillCurrent);
    } else if (_needsLatest(chatId) ||
        (refreshLatest && _messages[chatId]?.isNotEmpty == true)) {
      return _loadOlder(chatId, 50, stillCurrent, latest: true);
    } else if ((_messages[chatId] ?? const []).isEmpty) {
      return _loadOlder(chatId, 50, stillCurrent);
    }
    return true;
  }

  Future<bool> _captureUnread(
    TgChat chat,
    int actor,
    int marker,
    bool Function() stillCurrent,
  ) async {
    const limit = 50;
    final id = chat.id;
    final generation = _startupGeneration;
    final turn = Object();
    _historyTurns[id] = turn;
    _unreadAnchors.remove(id);

    bool current() =>
        stillCurrent() &&
        _startupCurrent(generation) &&
        identical(_historyTurns[id], turn) &&
        selfUserId == actor &&
        identical(chats[id], chat) &&
        chat.currentInboxMarker == marker &&
        chat.unread > 0;

    try {
      if (!current()) return false;
      final answer = await engine.send({
        '@type': 'getChatHistory',
        'chat_id': id,
        'from_message_id': 0,
        'offset': 0,
        'limit': limit,
        'only_local': false,
      });
      if (!current()) return false;
      final page = answer['messages'];
      if (answer['@type'] != 'messages' ||
          page is! List ||
          page.isEmpty ||
          page.length > limit) {
        return false;
      }
      final rows = <TgMessage>[];
      var orderedPage = true;
      for (final json in page) {
        final message = _historyRow(json, id);
        if (message == null) {
          orderedPage = false;
          continue;
        }
        if (rows.isNotEmpty && message.id >= rows.last.id) orderedPage = false;
        rows.add(message);
      }
      if (rows.isEmpty) return false;

      List<TgMessage>? olderRows;
      if (orderedPage && rows.last.id > marker) {
        // Show the latest history while TDLib looks for the unread boundary.
        // A failed or outdated continuation never takes this page away.
        _mergeHistoryPage(chat, rows, valid: true, latest: true);
        notifyListeners();
        if (!current() || _needsLatest(id)) return false;
        olderRows = await _olderUnreadRows(id, rows.last.id, limit, current);
        if (!current() ||
            olderRows == null ||
            !olderRows.any((message) => message.id == marker)) {
          return false;
        }
        rows.addAll(olderRows);
      }

      _mergeHistoryPage(
        chat,
        olderRows ?? rows,
        valid: orderedPage,
        latest: olderRows == null,
      );
      final markerIndex = orderedPage && !_needsLatest(id)
          ? rows.indexWhere((message) => message.id == marker)
          : -1;
      for (var i = markerIndex - 1; i >= 0; i--) {
        final candidate = rows[i];
        if (candidate.outgoing) continue;
        if (candidate.content.kind != TgContentKind.deleted &&
            visibleMessage(id, candidate.id) != null) {
          _unreadAnchors[id] = (
            chat: chat,
            actor: actor,
            marker: marker,
            id: candidate.id,
          );
        }
        break;
      }
      notifyListeners();
      return current() && firstUnreadAnchor(id) != null;
    } finally {
      if (identical(_historyTurns[id], turn)) {
        _historyTurns.remove(id);
      }
    }
  }

  Future<List<TgMessage>?> _olderUnreadRows(
    int chatId,
    int cursor,
    int limit,
    bool Function() current,
  ) async {
    final Map<String, dynamic> answer;
    try {
      answer = await engine.send({
        '@type': 'getChatHistory',
        'chat_id': chatId,
        'from_message_id': cursor,
        'offset': 0,
        // Leave room for TDLib to repeat the cursor at the start of the page.
        'limit': limit + 1,
        'only_local': false,
      });
    } catch (_) {
      return null;
    }
    if (!current()) return null;
    final page = answer['messages'];
    if (answer['@type'] != 'messages' ||
        page is! List ||
        page.length > limit + 1) {
      return null;
    }
    final rows = <TgMessage>[];
    var previous = cursor;
    for (var index = 0; index < page.length; index++) {
      final row = _historyRow(page[index], chatId);
      if (row == null) return null;
      if (index == 0 && row.id == cursor) continue;
      if (row.id >= previous) return null;
      if (rows.length < limit) rows.add(row);
      previous = row.id;
    }
    return rows;
  }

  Future<void> closeChat(int chatId) async {
    try {
      await engine.send({'@type': 'closeChat', 'chat_id': chatId});
    } on TdError {
      // Already gone.
    }
  }

  TgMessage? _historyRow(Object? json, int chatId) {
    if (json is! Map ||
        json['@type'] != 'message' ||
        json['is_outgoing'] is! bool ||
        json['content'] is! Map ||
        tdDecimalInt(json['chat_id']) != chatId ||
        (tdDecimalInt(json['id']) ?? 0) <= 0) {
      return null;
    }
    for (final field in const ['date', 'edit_date']) {
      if (field == 'edit_date' && json[field] == null) continue;
      final seconds = tdDecimalInt(json[field]);
      if (seconds == null ||
          seconds < -8640000000000 ||
          seconds > 8640000000000) {
        return null;
      }
    }
    return TgMessage.parse(json);
  }

  void _mergeHistoryPage(
    TgChat chat,
    List<TgMessage> rows, {
    required bool valid,
    required bool latest,
  }) {
    final id = chat.id;
    // Publish a single non-live history batch. Do not relay any rows or
    // let observers act on a partial page. Keep the same newest-first cap.
    final byId = <int, TgMessage>{
      for (final row in _messages[id] ?? const <TgMessage>[]) row.id: row,
      for (final row in rows) row.id: row,
    };
    final merged = byId.values.toList()..sort((a, b) => a.id.compareTo(b.id));
    if (merged.length > maxTelegramMessagesPerChat) {
      merged.removeRange(0, merged.length - maxTelegramMessagesPerChat);
    }
    _fileLocations.clear();
    // A live insert, trim or unrelated older page cannot validate the tail.
    if (!valid ||
        (_needsLatest(id) && !(latest && identical(merged.last, rows.first)))) {
      _partialHistory[merged] = true;
    }
    _messages[id] = merged;
    for (final row in rows) {
      if (row.id >= (chat.lastMessage?.id ?? 0)) chat.lastMessage = row;
    }
  }

  /// Loads a page of history before the oldest message shown.
  Future<void> loadOlder(
    int chatId, {
    int limit = 50,
    bool Function()? stillCurrent,
  }) async {
    await _loadOlder(chatId, limit, stillCurrent);
  }

  Future<bool> _loadOlder(
    int chatId,
    int limit,
    bool Function()? stillCurrent, {
    bool latest = false,
  }) async {
    final generation = _startupGeneration;
    final actor = selfUserId;
    final chat = chats[chatId];
    if (chat == null || actor <= 0) return false;
    bool current() =>
        (stillCurrent?.call() ?? true) &&
        !_closed &&
        auth == TgAuth.ready &&
        generation == _startupGeneration &&
        selfUserId == actor &&
        identical(chat, chats[chatId]);

    if (!current()) return false;
    if (!latest && _fullyLoaded.contains(chatId)) return !_needsLatest(chatId);
    final oldest = latest ? 0 : _messages[chatId]?.firstOrNull?.id ?? 0;
    final requested = limit.clamp(1, 100);
    final turn = Object();
    _historyTurns[chatId] = turn;
    try {
      final answer = await engine.send({
        '@type': 'getChatHistory',
        'chat_id': chatId,
        'from_message_id': oldest,
        'offset': 0,
        'limit': requested,
        'only_local': false,
      });
      if (!current() || !identical(_historyTurns[chatId], turn)) return false;
      final page = answer['messages'];
      if (answer['@type'] != 'messages' ||
          page is! List ||
          page.length > requested) {
        return false;
      }
      if (page.isEmpty) {
        if (latest) return false;
        _fullyLoaded.add(chatId);
        return !_needsLatest(chatId);
      }
      final rows = <TgMessage>[];
      var valid = true;
      for (final json in page) {
        final message = _historyRow(json, chatId);
        if (message == null) {
          valid = false;
          continue;
        }
        if (rows.isNotEmpty && message.id >= rows.last.id) valid = false;
        rows.add(message);
      }
      if (rows.isEmpty) return false;
      _unreadAnchors.remove(chatId);
      _mergeHistoryPage(chat, rows, valid: valid, latest: oldest == 0);
      notifyListeners();
      return current() &&
          identical(_historyTurns[chatId], turn) &&
          !_needsLatest(chatId);
    } finally {
      if (identical(_historyTurns[chatId], turn)) _historyTurns.remove(chatId);
    }
  }

  /// Look up one visible target without filtering the entire history per reply.
  TgMessage? visibleMessage(int chatId, int id) {
    final rows = _messages[chatId];
    if (rows == null) return null;
    // _addMessage maintains ascending unique IDs, including on send success.
    var start = 0;
    var end = rows.length;
    while (start < end) {
      final mid = (start + end) ~/ 2;
      final row = rows[mid];
      if (row.id == id) return mods.hidden(row) ? null : row;
      if (row.id < id) {
        start = mid + 1;
      } else {
        end = mid;
      }
    }
    return null;
  }

  /// Keep reactions and other metadata updates from invalidating a draft.
  /// Only a still-visible row with the original content can be targeted.
  bool hasCurrentTarget(TgMessage target) {
    final current = visibleMessage(target.chatId, target.id);
    return current != null &&
        current.senderId == target.senderId &&
        current.outgoing == target.outgoing &&
        current.editedAt == target.editedAt &&
        identical(current.content, target.content) &&
        current.content.kind != TgContentKind.deleted;
  }

  /// The exact target of markRead, before any presentation filters.
  TgMessage? readTarget(int chatId) =>
      _needsLatest(chatId) ? null : _messages[chatId]?.lastOrNull;

  /// Tells Telegram the user read [chatId] up to now. This sends a read
  /// receipt: Telegram offers no way to read without one.
  Future<void> markRead(int chatId) async {
    final newest = readTarget(chatId);
    if (newest == null) return;
    await engine.send({
      '@type': 'viewMessages',
      'chat_id': chatId,
      'message_ids': [newest.id],
      'source': {'@type': 'messageSourceChatHistory'},
      'force_read': true,
    });
  }

  // Sending.

  /// Sends [text]. [silent] sends without a notification sound; [sendAt]
  /// schedules it. Mod filters and commands apply first; a message a plugin
  /// blocks is not sent (returns false).
  Future<bool> sendText(
    int chatId,
    String text, {
    int? replyTo,
    bool silent = false,
    DateTime? sendAt,
  }) async {
    final peer = chats[chatId]?.userId ?? 0;
    final out = mods.outgoing(text, botChat: botUsers.contains(peer));
    if (out == null) return false;
    if (out.length > 4096) {
      throw ArgumentError('Telegram messages are at most 4096 characters.');
    }
    await engine.send({
      '@type': 'sendMessage',
      'chat_id': chatId,
      if (replyTo != null)
        'reply_to': {
          '@type': 'inputMessageReplyToMessage',
          'message_id': replyTo,
        },
      'options': _sendOptions(silent, sendAt),
      'input_message_content': {
        '@type': 'inputMessageText',
        'text': {'@type': 'formattedText', 'text': out},
      },
    });
    return true;
  }

  Map<String, Object?> _sendOptions(bool silent, DateTime? sendAt) => {
    '@type': 'messageSendOptions',
    'disable_notification': silent,
    if (sendAt != null)
      'scheduling_state': {
        '@type': 'messageSchedulingStateSendAtDate',
        'send_date': sendAt.toUtc().millisecondsSinceEpoch ~/ 1000,
      },
  };

  Future<void> sendFile(
    int chatId,
    String path, {
    String caption = '',
    int? replyTo,
    bool silent = false,
  }) async {
    await engine.send({
      '@type': 'sendMessage',
      'chat_id': chatId,
      if (replyTo != null)
        'reply_to': {
          '@type': 'inputMessageReplyToMessage',
          'message_id': replyTo,
        },
      'options': _sendOptions(silent, null),
      'input_message_content': {
        '@type': 'inputMessageDocument',
        'document': {'@type': 'inputFileLocal', 'path': path},
        'caption': {'@type': 'formattedText', 'text': caption},
      },
    });
  }

  Future<void> edit(int chatId, int messageId, String text) async {
    final message = _messages[chatId]
        ?.where((m) => m.id == messageId)
        .firstOrNull;
    if (message == null || !message.outgoing) {
      throw StateError('Only your own messages can be edited.');
    }
    await engine.send({
      '@type': 'editMessageText',
      'chat_id': chatId,
      'message_id': messageId,
      'input_message_content': {
        '@type': 'inputMessageText',
        'text': {'@type': 'formattedText', 'text': text},
      },
    });
  }

  Future<void> delete(int chatId, int messageId, {required bool forEveryone}) =>
      engine.send({
        '@type': 'deleteMessages',
        'chat_id': chatId,
        'message_ids': [messageId],
        'revoke': forEveryone,
      });

  Future<void> react(int chatId, int messageId, String emoji) async {
    final message = _messages[chatId]
        ?.where((m) => m.id == messageId)
        .firstOrNull;
    final mine = message?.myReactions.contains(emoji) ?? false;
    await engine.send({
      '@type': mine ? 'removeMessageReaction' : 'addMessageReaction',
      'chat_id': chatId,
      'message_id': messageId,
      'reaction_type': {'@type': 'reactionTypeEmoji', 'emoji': emoji},
      if (!mine) 'is_big': false,
      if (!mine) 'update_recent_reactions': false,
    });
  }

  // Files.

  Future<void> download(TgFile file) => engine.send({
    '@type': 'downloadFile',
    'file_id': file.id,
    'priority': 1,
    'offset': 0,
    'limit': 0,
    'synchronous': false,
  });

  Future<void> cancelDownload(TgFile file) => engine.send({
    '@type': 'cancelDownloadFile',
    'file_id': file.id,
    'only_if_pending': false,
  });

  /// Files being downloaded now (the download manager).
  List<TgFile> get activeDownloads => [
    for (final file in files.values)
      if (file.downloading) file,
  ];

  // Sponsored messages (required in channels) and tools.

  /// The sponsored messages Telegram serves for a channel; shown marked as
  /// sponsored.
  Future<List<TgSponsored>> sponsoredFor(int chatId) async {
    final chat = chats[chatId];
    if (chat == null || chat.kind != TgChatKind.channel) return const [];
    try {
      final answer = await engine.send({
        '@type': 'getChatSponsoredMessages',
        'chat_id': chatId,
      });
      return [
        for (final json in _list(answer['messages']).take(5))
          ?TgSponsored.parse(json),
      ];
    } on TdError {
      return const [];
    }
  }

  /// Tells Telegram a sponsored message was shown (its terms require it).
  Future<void> sponsoredShown(int chatId, TgSponsored sponsored) async {
    try {
      await engine.send({
        '@type': 'viewSponsoredMessage',
        'chat_id': chatId,
        'sponsored_message_id': sponsored.id,
      });
    } on TdError {
      // Counted when possible.
    }
  }

  /// Translates [text] with Telegram's own translation service.
  Future<String> translate(String text) async {
    final answer = await engine.send({
      '@type': 'translateText',
      'text': {'@type': 'formattedText', 'text': text},
      'to_language_code': mods.translateTo.isEmpty
          ? languageCode
          : mods.translateTo,
    });
    return tdText(answer['text'], maxTelegramTextChars);
  }

  /// The loaded history of [chatId] as JSON, for the user's own export.
  String exportChat(int chatId) {
    final chat = chats[chatId];
    return const JsonEncoder.withIndent('  ').convert({
      'chat': chat?.title ?? '$chatId',
      'exportedFrom': 'Conest (unofficial Telegram client)',
      'messages': [
        for (final message in _messages[chatId] ?? const <TgMessage>[])
          if (message.content.kind != TgContentKind.deleted)
            {
              'id': message.id,
              'date': message.date.toIso8601String(),
              'from': message.outgoing
                  ? selfName
                  : (nameOf(message.senderId).isEmpty
                        ? '${message.senderId}'
                        : nameOf(message.senderId)),
              'text': message.content.text,
              'type': message.content.kind.name,
            },
      ],
    });
  }

  @override
  void dispose() {
    _fileLocations.clear();
    _closed = true;
    _earlier?.close();
    _historyTurns.clear();
    _unreadAnchors.clear();
    _subscription?.cancel();
    super.dispose();
  }
}

/// One read-only history page. The live chat remains the sole owner of its
/// message window and read state. Never publish older rows into that window.
class TelegramEarlierHistory {
  TelegramEarlierHistory._(this.client, this.chat, this._boundary)
    : _actor = client.selfUserId,
      _before = _boundary;

  final TelegramClient client;
  final TgChat chat;
  final int _actor;
  final int _boundary;
  int _before;
  List<TgMessage> _page = const [];
  bool _busy = false;
  bool _stopped = false;
  VoidCallback? onRetired;

  bool get current =>
      identical(client._earlier, this) &&
      !client._closed &&
      client.auth == TgAuth.ready &&
      client.selfUserId == _actor &&
      identical(client.chats[chat.id], chat);

  bool get canContinue => current && !_busy && !_stopped;

  List<TgMessage> get visibleRows => [
    if (current)
      for (final row in _page)
        if (!client.mods.hidden(row)) row,
  ];

  void close() {
    if (!identical(client._earlier, this)) return;
    client._earlier = null;
    _page = const [];
    final notify = onRetired;
    onRetired = null;
    notify?.call();
  }

  // This includes edits and removals outside the latest-message cache.
  void _observe(Map<String, dynamic> update) {
    switch (update['@type']) {
      case 'updateAuthorizationState':
        close();
      case 'updateDeleteMessages':
      case 'updateMessageEdited':
      case 'updateMessageContent':
        if (tdInt(update['chat_id']) == chat.id) close();
      case 'updateChatLastMessage':
      case 'updateNewMessage':
      case 'updateMessageSendSucceeded':
        final message = update['message'] ?? update['last_message'];
        if (message is Map &&
            tdInt(message['chat_id']) == chat.id &&
            (tdInt(message['id']) ?? 0) < _boundary) {
          close();
        }
    }
  }

  /// A false result means no page was accepted. An empty successful reply
  /// stops this direction without claiming the server's history is exhausted.
  Future<bool> load({required bool Function() stillCurrent}) async {
    if (!canContinue || client._earlierPending) return false;
    _busy = true;
    client._earlierPending = true;
    try {
      if (!stillCurrent() || !current) return false;
      const limit = 50;
      final answer = await client.engine.send({
        '@type': 'getChatHistory',
        'chat_id': chat.id,
        'from_message_id': _before,
        'offset': 0,
        'limit': limit,
        'only_local': false,
      });
      if (!stillCurrent() || !current) return false;
      final raw = answer['messages'];
      if (answer['@type'] != 'messages' || raw is! List || raw.length > limit) {
        return false;
      }
      final rows = <TgMessage>[];
      var previous = _before;
      for (var i = 0; i < raw.length; i++) {
        final json = raw[i];
        if (json is! Map ||
            json['@type'] != 'message' ||
            json['is_outgoing'] is! bool ||
            tdDecimalInt(json['chat_id']) != chat.id ||
            json['content'] is! Map) {
          return false;
        }
        final id = tdDecimalInt(json['id']);
        if (id == null || id <= 0) return false;
        final row = TgMessage.parse(json);
        if (row == null || row.id != id || row.chatId != chat.id) return false;
        if (i == 0 && id == _before) continue;
        if (id >= previous) return false;
        previous = id;
        rows.add(row);
      }
      if (!stillCurrent() || !current) return false;
      if (rows.isEmpty) {
        _stopped = true;
      } else {
        _page = rows;
        _before = rows.last.id;
      }
      return true;
    } catch (_) {
      return false;
    } finally {
      client._earlierPending = false;
      _busy = false;
    }
  }
}

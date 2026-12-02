/// Delta Chat chats over the email account: the people (by OpenPGP key),
/// one-to-one and group chats, and pending invites. Kept on this device.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'email/delta_content.dart';
import 'email/delta_avatar.dart';
import 'models.dart' show AttachmentDescriptor;

part 'delta_avatar_store.dart';

final _deltaJson = Expando<Map<String, dynamic>>();

/// Someone on Delta Chat, known by their key.
class DeltaPeer {
  const DeltaPeer({
    required this.fingerprint,
    required this.addr,
    this.key,
    this.name,
    this.verified = false,
    Uint8List? avatar,
    DeltaStoredAvatar? storedAvatar,
    this.avatarAt,
  }) : _avatar = avatar,
       _storedAvatar = storedAvatar;

  /// Upper-case hex: who this is.
  final String fingerprint;

  /// Their current address (lower case).
  final String addr;

  /// Their public key, once it arrived.
  final Uint8List? key;
  final String? name;

  /// The key was checked against an invite (Securejoin).
  final bool verified;
  final Uint8List? _avatar;
  final DeltaStoredAvatar? _storedAvatar;
  Uint8List? get avatar => _avatar ?? _storedAvatar?.bytes;
  Object? get avatarSource => _storedAvatar ?? _avatar;
  Future<void> prepareAvatar() async { await _storedAvatar?.prepare(); }
  int get avatarEncodedSize =>
      _storedAvatar?.encodedSize ??
      (_avatar == null ? 0 : ((_avatar.length + 2) ~/ 3) * 4);
  bool get avatarLoaded => _storedAvatar == null || _storedAvatar.loaded;
  final DateTime? avatarAt;

  DeltaPeer copyWith({
    String? addr,
    Uint8List? key,
    String? name,
    bool? verified,
    Uint8List? avatar,
    DeltaStoredAvatar? storedAvatar,
    DateTime? avatarAt,
    bool clearAvatar = false,
  }) => DeltaPeer(
    fingerprint: fingerprint,
    addr: addr ?? this.addr,
    key: key ?? this.key,
    name: name ?? this.name,
    verified: verified ?? this.verified,
    avatar: clearAvatar ? null : avatar ?? _avatar,
    storedAvatar: clearAvatar || avatar != null
        ? null
        : storedAvatar ?? _storedAvatar,
    avatarAt: avatarAt ?? this.avatarAt,
  );

  Map<String, dynamic> toJson() => _deltaJson[this] ??= {
    'fingerprint': fingerprint,
    'addr': addr,
    if (key != null) 'key': base64.encode(key!),
    if (name != null) 'name': name,
    if (verified) 'verified': true,
    if (_storedAvatar != null)
      'avatar': _storedAvatar.encoded
    else if (_avatar != null)
      'avatar': base64.encode(_avatar),
    if (avatarAt != null) 'avatarAt': avatarAt!.toUtc().toIso8601String(),
  };

  static DeltaPeer? fromJson(Object? json, {bool loadAvatar = true}) {
    if (json is! Map<String, dynamic>) return null;
    final fingerprint = json['fingerprint'];
    final addr = json['addr'];
    if (fingerprint is! String || addr is! String) return null;
    Uint8List? key;
    if (json['key'] case final String encoded) {
      try {
        key = base64.decode(encoded);
      } on FormatException {
        key = null;
      }
    }
    return DeltaPeer(
      fingerprint: fingerprint,
      addr: addr,
      key: key,
      name: json['name'] as String?,
      verified: json['verified'] == true,
      avatarAt: DateTime.tryParse(json['avatarAt'] as String? ?? ''),
      storedAvatar:
          loadAvatar &&
              json['avatar'] is String &&
              (json['avatar'] as String).length <=
                  DeltaLimits.avatarEncodedBytes
          ? DeltaStoredAvatar(json['avatar'] as String, DeltaAvatarBudget(0))
          : null,
    );
  }
}

enum DeltaMessageState { sent, read, failed }

/// Bounded controls for a target whose original mail has not arrived yet.
class DeltaPendingControl {
  const DeltaPendingControl({
    required this.id,
    required this.author,
    required this.date,
    required this.expires,
    required this.kind,
    this.text = '',
    this.chatKey = '',
  });
  final String id;
  final String author;
  final DateTime date;
  final DateTime expires;
  final String kind;
  final String text;
  final String chatKey;
  Map<String, dynamic> toJson() => _deltaJson[this] ??= {
    'id': id,
    'author': author,
    'date': date.toUtc().toIso8601String(),
    'expires': expires.toUtc().toIso8601String(),
    'kind': kind,
    if (text.isNotEmpty) 'text': text,
    if (chatKey.isNotEmpty) 'chatKey': chatKey,
  };
  static DeltaPendingControl? fromJson(Object? value) {
    if (value is! Map<String, dynamic>) return null;
    final id = deltaMessageId(value['id'] is String ? value['id'] : null);
    final author = value['author'];
    final date = DateTime.tryParse(value['date'] as String? ?? '');
    final expires = DateTime.tryParse(value['expires'] as String? ?? '');
    final chatKey = value['chatKey'] ?? '';
    if (id == null ||
        author is! String ||
        !RegExp(r'^[0-9A-F]{40}$').hasMatch(author) ||
        date == null ||
        expires == null ||
        chatKey is! String ||
        chatKey.length > 130 ||
        !const {'delete', 'reaction'}.contains(value['kind'])) {
      return null;
    }
    return DeltaPendingControl(
      id: id,
      author: author,
      date: date,
      expires: expires,
      kind: value['kind'],
      text: deltaReaction(value['text'] as String? ?? ''),
      chatKey: chatKey,
    );
  }
}

class DeltaChatMessage {
  const DeltaChatMessage({
    required this.id,
    required this.author,
    required this.text,
    required this.at,
    this.outgoing = false,
    this.state = DeltaMessageState.sent,
    this.wantsReceipt = false,
    this.info = false,
    this.attachments = const [],
    this.pending,
    this.pendingUntil,
    this.preMessageId,
    this.editedAt,
    this.deleted = false,
    this.reactions = const {},
    this.reactionDates = const {},
    this.deferredUid,
  });

  /// The Message-ID.
  final String id;

  /// The author's fingerprint (this account's own for outgoing).
  final String author;
  final String text;
  final DateTime at;
  final bool outgoing;
  final DeltaMessageState state;

  /// The sender asked for a read receipt (not yet sent).
  final bool wantsReceipt;

  /// A note about the chat (someone joined, verified…), not a message.
  final bool info;
  final List<AttachmentDescriptor> attachments;
  final DeltaPendingFile? pending;
  final DateTime? pendingUntil;
  final String? preMessageId;
  final DateTime? editedAt;
  final bool deleted;

  /// Fingerprint to canonical reaction (including empty retractions).
  final Map<String, String> reactions;
  final Map<String, DateTime> reactionDates;

  /// IMAP-only placeholder; its outer sender hint is unverified.
  final int? deferredUid;

  bool pendingExpired(DateTime now) =>
      pending != null && pendingUntil != null && !now.isBefore(pendingUntil!);

  String preview(DateTime now) => deleted
      ? 'Message deleted'
      : text.isNotEmpty
      ? text
      : attachments.isNotEmpty
      ? attachments.first.voiceMetadata != null
            ? 'Voice message'
            : attachments.first.fileName
      : pending != null
      ? '${pending!.name}, ${pendingExpired(now) ? 'not received' : 'downloading…'}'
      : '';

  DeltaChatMessage copyWith({
    DeltaMessageState? state,
    bool? wantsReceipt,
    String? text,
    List<AttachmentDescriptor>? attachments,
    DeltaPendingFile? pending,
    DateTime? pendingUntil,
    String? preMessageId,
    DateTime? editedAt,
    bool? deleted,
    bool clearPending = false,
    Map<String, String>? reactions,
    Map<String, DateTime>? reactionDates,
  }) => DeltaChatMessage(
    id: id,
    author: author,
    text: text ?? this.text,
    at: at,
    outgoing: outgoing,
    state: state ?? this.state,
    wantsReceipt: wantsReceipt ?? this.wantsReceipt,
    info: info,
    attachments: attachments ?? this.attachments,
    pending: clearPending ? null : pending ?? this.pending,
    pendingUntil: clearPending ? null : pendingUntil ?? this.pendingUntil,
    preMessageId: preMessageId ?? this.preMessageId,
    editedAt: editedAt ?? this.editedAt,
    deleted: deleted ?? this.deleted,
    reactions: reactions ?? this.reactions,
    reactionDates: reactionDates ?? this.reactionDates,
    deferredUid: deferredUid,
  );

  Map<String, dynamic> toJson() => _deltaJson[this] ??= {
    'id': id,
    'author': author,
    'text': text,
    'at': at.toUtc().toIso8601String(),
    if (deferredUid != null) 'deferredUid': deferredUid,
    if (outgoing) 'outgoing': true,
    if (state != DeltaMessageState.sent) 'state': state.name,
    if (wantsReceipt) 'wantsReceipt': true,
    if (info) 'info': true,
    if (attachments.isNotEmpty)
      'attachments': [for (final a in attachments) a.toJson()],
    if (pending != null) 'pending': pending!.toJson(),
    if (pendingUntil != null)
      'pendingUntil': pendingUntil!.toUtc().toIso8601String(),
    if (preMessageId != null) 'preMessageId': preMessageId,
    if (editedAt != null) 'editedAt': editedAt!.toUtc().toIso8601String(),
    if (deleted) 'deleted': true,
    if (reactions.isNotEmpty) 'reactions': reactions,
    if (reactionDates.isNotEmpty)
      'reactionDates': {
        for (final e in reactionDates.entries)
          e.key: e.value.toUtc().toIso8601String(),
      },
  };

  static DeltaChatMessage? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final id = json['id'];
    final author = json['author'];
    final text = json['text'];
    final at = DateTime.tryParse(json['at'] as String? ?? '');
    if (id is! String || author is! String || text is! String || at == null) {
      return null;
    }
    return DeltaChatMessage(
      id: id,
      author: author,
      text: text,
      at: at.toUtc(),
      deferredUid: json['deferredUid'] is int
          ? json['deferredUid'] as int
          : null,
      outgoing: json['outgoing'] == true,
      state:
          DeltaMessageState.values.asNameMap()[json['state']] ??
          DeltaMessageState.sent,
      wantsReceipt: json['wantsReceipt'] == true,
      info: json['info'] == true,
      attachments: [
        for (final a in (json['attachments'] as List? ?? const []).take(
          DeltaLimits.attachments,
        ))
          if (a is Map<String, dynamic>) AttachmentDescriptor.fromJson(a),
      ],
      pending: DeltaPendingFile.fromJson(json['pending']),
      pendingUntil: DateTime.tryParse(json['pendingUntil'] as String? ?? ''),
      preMessageId: json['preMessageId'] as String?,
      editedAt: DateTime.tryParse(json['editedAt'] as String? ?? ''),
      deleted: json['deleted'] == true,
      reactions: {
        for (final e
            in (json['reactions'] as Map<String, dynamic>? ?? const {}).entries
                .take(DeltaLimits.members + 1))
          if (e.value is String) e.key: deltaReaction(e.value),
      },
      reactionDates: _dates(json['reactionDates']),
    );
  }
}

class DeltaChat {
  const DeltaChat({
    required this.key,
    required this.members,
    this.groupId,
    this.name,
    this.messages = const [],
    this.unread = 0,
    this.kept = false,
    this.left = false,
    this.membersAt,
    this.memberAdded = const {},
    this.memberRemoved = const {},
    this.pastAddresses = const {},
    Uint8List? avatar,
    DeltaStoredAvatar? storedAvatar,
    this.avatarAt,
    this.pendingControls = const [],
  }) : _avatar = avatar,
       _storedAvatar = storedAvatar;

  /// A peer's fingerprint for a one-to-one chat, `g:<id>` for a group.
  final String key;

  /// Everyone else in the chat, by fingerprint.
  final List<String> members;

  /// Delta Chat's Chat-Group-ID, for groups.
  final String? groupId;
  final String? name;

  /// Oldest first.
  final List<DeltaChatMessage> messages;
  final int unread;

  /// The user started, joined or wrote in it; until then a request.
  final bool kept;

  /// This account left the group (or was removed).
  final bool left;

  /// When the member list was last set: older messages do not change it.
  final DateTime? membersAt;

  /// Addition/removal clocks include this account's fingerprint.
  final Map<String, DateTime> memberAdded;
  final Map<String, DateTime> memberRemoved;
  final Map<String, String> pastAddresses;
  final Uint8List? _avatar;
  final DeltaStoredAvatar? _storedAvatar;
  Uint8List? get avatar => _avatar ?? _storedAvatar?.bytes;
  Object? get avatarSource => _storedAvatar ?? _avatar;
  Future<void> prepareAvatar() async { await _storedAvatar?.prepare(); }
  int get avatarEncodedSize =>
      _storedAvatar?.encodedSize ??
      (_avatar == null ? 0 : ((_avatar.length + 2) ~/ 3) * 4);
  bool get avatarLoaded => _storedAvatar == null || _storedAvatar.loaded;
  final DateTime? avatarAt;
  final List<DeltaPendingControl> pendingControls;

  Map<String, DateTime> get additionDates => {
    for (final m in members)
      m: membersAt ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    ...memberAdded,
  };

  bool get isGroup => groupId != null;

  static String groupKey(String groupId) => 'g:$groupId';

  DeltaChat copyWith({
    List<String>? members,
    String? name,
    List<DeltaChatMessage>? messages,
    int? unread,
    bool? kept,
    bool? left,
    DateTime? membersAt,
    Map<String, DateTime>? memberAdded,
    Map<String, DateTime>? memberRemoved,
    Map<String, String>? pastAddresses,
    Uint8List? avatar,
    DeltaStoredAvatar? storedAvatar,
    DateTime? avatarAt,
    bool clearAvatar = false,
    List<DeltaPendingControl>? pendingControls,
  }) => DeltaChat(
    key: key,
    members: members ?? this.members,
    groupId: groupId,
    name: name ?? this.name,
    messages: messages ?? this.messages,
    unread: unread ?? this.unread,
    kept: kept ?? this.kept,
    left: left ?? this.left,
    membersAt: membersAt ?? this.membersAt,
    memberAdded: memberAdded ?? this.memberAdded,
    memberRemoved: memberRemoved ?? this.memberRemoved,
    pastAddresses: pastAddresses ?? this.pastAddresses,
    avatar: clearAvatar ? null : avatar ?? _avatar,
    storedAvatar: clearAvatar || avatar != null
        ? null
        : storedAvatar ?? _storedAvatar,
    avatarAt: avatarAt ?? this.avatarAt,
    pendingControls: pendingControls ?? this.pendingControls,
  );

  Map<String, dynamic> toJson() => _deltaJson[this] ??= {
    'key': key,
    'members': members,
    if (groupId != null) 'groupId': groupId,
    if (name != null) 'name': name,
    'messages': [for (final message in messages) message.toJson()],
    if (unread > 0) 'unread': unread,
    if (kept) 'kept': true,
    if (left) 'left': true,
    if (membersAt != null) 'membersAt': membersAt!.toUtc().toIso8601String(),
    if (memberAdded.isNotEmpty)
      'memberAdded': {
        for (final e in memberAdded.entries)
          e.key: e.value.toUtc().toIso8601String(),
      },
    if (memberRemoved.isNotEmpty)
      'memberRemoved': {
        for (final e in memberRemoved.entries)
          e.key: e.value.toUtc().toIso8601String(),
      },
    if (pastAddresses.isNotEmpty) 'pastAddresses': pastAddresses,
    if (_storedAvatar != null)
      'avatar': _storedAvatar.encoded
    else if (_avatar != null)
      'avatar': base64.encode(_avatar),
    if (avatarAt != null) 'avatarAt': avatarAt!.toUtc().toIso8601String(),
    if (pendingControls.isNotEmpty)
      'pendingControls': [for (final c in pendingControls) c.toJson()],
  };

  static DeltaChat? fromJson(Object? json, {bool loadAvatar = true}) {
    if (json is! Map<String, dynamic>) return null;
    final key = json['key'];
    if (key is! String) return null;
    return DeltaChat(
      key: key,
      members: [
        for (final member in json['members'] as List? ?? const [])
          if (member is String) member,
      ],
      groupId: json['groupId'] as String?,
      name: json['name'] as String?,
      messages: [
        for (final message in json['messages'] as List? ?? const [])
          ?DeltaChatMessage.fromJson(message),
      ],
      unread: json['unread'] as int? ?? 0,
      kept: json['kept'] == true,
      left: json['left'] == true,
      membersAt: DateTime.tryParse(json['membersAt'] as String? ?? '')?.toUtc(),
      memberAdded: _dates(json['memberAdded']),
      memberRemoved: _dates(json['memberRemoved']),
      pastAddresses: {
        for (final e
            in (json['pastAddresses'] as Map<String, dynamic>? ?? const {})
                .entries
                .take(DeltaLimits.members))
          if (e.value is String) e.key: e.value,
      },
      pendingControls: [
        for (final c in (json['pendingControls'] as List? ?? const []).take(
          128,
        ))
          ?DeltaPendingControl.fromJson(c),
      ],
      avatarAt: DateTime.tryParse(json['avatarAt'] as String? ?? ''),
      storedAvatar:
          loadAvatar &&
              json['avatar'] is String &&
              (json['avatar'] as String).length <=
                  DeltaLimits.avatarEncodedBytes
          ? DeltaStoredAvatar(json['avatar'] as String, DeltaAvatarBudget(0))
          : null,
    );
  }
}

/// An invite this device scanned and is still answering (Bob's side of
/// Securejoin).
class DeltaJoin {
  const DeltaJoin({
    required this.fingerprint,
    required this.addr,
    required this.auth,
    required this.at,
    this.groupId,
    this.groupName,
  });

  final String fingerprint;
  final String addr;
  final String auth;
  final DateTime at;
  final String? groupId;
  final String? groupName;

  Map<String, dynamic> toJson() => _deltaJson[this] ??= {
    'fingerprint': fingerprint,
    'addr': addr,
    'auth': auth,
    'at': at.toUtc().toIso8601String(),
    if (groupId != null) 'groupId': groupId,
    if (groupName != null) 'groupName': groupName,
  };

  static DeltaJoin? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final fingerprint = json['fingerprint'];
    final addr = json['addr'];
    final auth = json['auth'];
    final at = DateTime.tryParse(json['at'] as String? ?? '');
    if (fingerprint is! String ||
        addr is! String ||
        auth is! String ||
        at == null) {
      return null;
    }
    return DeltaJoin(
      fingerprint: fingerprint,
      addr: addr,
      auth: auth,
      at: at.toUtc(),
      groupId: json['groupId'] as String?,
      groupName: json['groupName'] as String?,
    );
  }
}

/// Everything about Delta Chat chats. Replaced, never changed in place.
class DeltaChats {
  const DeltaChats({
    this.peers = const {},
    this.chats = const {},
    this.joins = const [],
    this.deleted = const {},
    this.detachedControls = const [],
  });

  static const int maxMessagesPerChat = 500;
  static const int maxRequests = 50;
  static const int maxMessagesPerRequest = 50;
  static const int maxPeers = 2000;
  static const int maxJoins = 20;
  static const int maxDeleted = 500;
  static const int maxChats = 500;

  /// Shared by peer and group avatars, including their base64 vault cost.
  static const int maxAvatarEncodedBytes = 8 * 1024 * 1024;
  static const int maxAvatars = 128;

  /// By fingerprint.
  final Map<String, DeltaPeer> peers;
  final Map<String, DeltaChat> chats;
  int get realChatCount =>
      chats.keys.where((key) => !key.startsWith('deferred:')).length;
  final List<DeltaJoin> joins;

  /// Authored deletions received before their chat's first original mail.
  final List<DeltaPendingControl> detachedControls;

  /// Deleted chats, by key, with when: older messages do not bring them
  /// back.
  final Map<String, DateTime> deleted;

  int get totalUnread => chats.values
      .where((chat) => chat.kept)
      .fold(0, (sum, chat) => sum + chat.unread);

  DeltaChats copyWith({
    Map<String, DeltaPeer>? peers,
    Map<String, DeltaChat>? chats,
    List<DeltaJoin>? joins,
    Map<String, DateTime>? deleted,
    List<DeltaPendingControl>? detachedControls,
  }) => _boundedDeltaAvatars(
    DeltaChats(
      peers: peers ?? this.peers,
      chats: chats ?? this.chats,
      joins: joins ?? this.joins,
      deleted: deleted ?? this.deleted,
      detachedControls: detachedControls ?? this.detachedControls,
    ),
  );

  /// [peer] remembered (merged with what was known).
  DeltaChats withPeer(DeltaPeer peer) {
    final known = peers[peer.fingerprint];
    final merged = known == null
        ? peer
        : known.copyWith(
            addr: peer.addr,
            key: peer.key,
            name: peer.name,
            verified: known.verified || peer.verified,
            avatar: peer._avatar,
            storedAvatar: peer._storedAvatar,
            avatarAt: peer.avatarAt,
          );
    final next = {...peers, peer.fingerprint: merged};
    if (next.length > maxPeers) {
      // People in no chat go first; verified ones never.
      final inChats = {for (final chat in chats.values) ...chat.members};
      for (final MapEntry(key: fingerprint, value: known)
          in next.entries.toList()) {
        if (next.length <= maxPeers) break;
        if (!inChats.contains(fingerprint) &&
            !known.verified &&
            fingerprint != peer.fingerprint) {
          next.remove(fingerprint);
        }
      }
    }
    if (next.length > maxPeers && known == null) next.remove(peer.fingerprint);
    return copyWith(peers: next);
  }

  /// [chat] in place of the chat with its key.
  DeltaChats withChat(DeltaChat chat) {
    if (!chats.containsKey(chat.key) && realChatCount >= maxChats) return this;
    final next = {...chats, chat.key: chat};
    final requests = next.values
        .where((c) => !c.kept && !c.key.startsWith('deferred:'))
        .toList();
    if (requests.length > maxRequests) {
      requests.sort(
        (a, b) => (a.messages.lastOrNull?.at ?? DateTime(0)).compareTo(
          b.messages.lastOrNull?.at ?? DateTime(0),
        ),
      );
      for (final old in requests.take(requests.length - maxRequests)) {
        next.remove(old.key);
      }
    }
    return copyWith(chats: next);
  }

  /// [message] added to the chat [key] (made from [create] when new),
  /// unless it is there already or older than the chat's deletion.
  DeltaChats add(
    String key,
    DeltaChatMessage message, {
    required DeltaChat Function() create,
  }) {
    if (!chats.containsKey(key) && realChatCount >= maxChats) return this;
    final chat = chats[key] ?? create();
    final deletedAt = deleted[key];
    if ((deletedAt != null && !message.at.isAfter(deletedAt)) ||
        chat.messages.any((existing) => existing.id == message.id)) {
      return this;
    }
    final kept = chat.kept || message.outgoing;
    final limit = kept ? maxMessagesPerChat : maxMessagesPerRequest;
    final messages = [...chat.messages, message]
      ..sort((a, b) => a.at.compareTo(b.at));
    final trimmed = messages.length > limit
        ? messages.sublist(messages.length - limit)
        : messages;
    final updated = chat.copyWith(
      messages: trimmed,
      unread: message.outgoing || message.info || !trimmed.contains(message)
          ? chat.unread
          : min(chat.unread + 1, trimmed.length),
      kept: kept,
    );
    final next = {...chats, key: updated};
    final requests = next.values
        .where((chat) => !chat.kept && !chat.key.startsWith('deferred:'))
        .toList();
    if (requests.length > maxRequests) {
      requests.sort(
        (a, b) => (a.messages.lastOrNull?.at ?? DateTime(0)).compareTo(
          b.messages.lastOrNull?.at ?? DateTime(0),
        ),
      );
      for (final old in requests.take(requests.length - maxRequests)) {
        next.remove(old.key);
      }
    }
    return copyWith(chats: next);
  }

  DeltaChats updateMessage(
    String chatKey,
    String id,
    DeltaChatMessage Function(DeltaChatMessage) change,
  ) {
    final chat = chats[chatKey];
    if (chat == null) return this;
    return withChat(
      chat.copyWith(
        messages: [
          for (final m in chat.messages)
            m.id == id || m.preMessageId == id ? change(m) : m,
        ],
      ),
    );
  }

  /// Our message [id] was read by someone in chat [key].
  DeltaChats markReadBy(String key, String id) {
    final chat = chats[key];
    if (chat == null) return this;
    var changed = false;
    final messages = [
      for (final message in chat.messages)
        if (message.outgoing &&
            (message.id == id || message.preMessageId == id) &&
            message.state != DeltaMessageState.read)
          (() {
            changed = true;
            return message.copyWith(state: DeltaMessageState.read);
          })()
        else
          message,
    ];
    return changed ? withChat(chat.copyWith(messages: messages)) : this;
  }

  /// Our message [id] in chat [key] could not be sent.
  DeltaChats markFailed(String key, String id) {
    final chat = chats[key];
    if (chat == null) return this;
    return withChat(
      chat.copyWith(
        messages: [
          for (final message in chat.messages)
            message.outgoing && message.id == id
                ? message.copyWith(state: DeltaMessageState.failed)
                : message,
        ],
      ),
    );
  }

  /// Chat [key] read: unread cleared, and receipts no longer owed.
  DeltaChats markRead(String key) {
    final chat = chats[key];
    if (chat == null) return this;
    return withChat(
      chat.copyWith(
        unread: 0,
        messages: [
          for (final message in chat.messages)
            message.wantsReceipt
                ? message.copyWith(wantsReceipt: false)
                : message,
        ],
      ),
    );
  }

  DeltaChats withoutChat(String key, DateTime now) {
    final next = {...deleted, key: now};
    if (next.length > maxDeleted) {
      final oldest = next.entries.reduce(
        (a, b) => a.value.isBefore(b.value) ? a : b,
      );
      next.remove(oldest.key);
    }
    return copyWith(chats: {...chats}..remove(key), deleted: next);
  }

  /// [join] remembered; the oldest go past [maxJoins].
  DeltaChats withJoin(DeltaJoin join) {
    final next = [
      for (final existing in joins)
        if (existing.fingerprint != join.fingerprint ||
            existing.groupId != join.groupId)
          existing,
      join,
    ];
    return copyWith(
      joins: next.length > maxJoins
          ? next.sublist(next.length - maxJoins)
          : next,
    );
  }

  DeltaChats withoutJoin(DeltaJoin join) => copyWith(
    joins: [
      for (final existing in joins)
        if (!identical(existing, join) &&
            (existing.fingerprint != join.fingerprint ||
                existing.groupId != join.groupId))
          existing,
    ],
  );

  Map<String, dynamic> toJson() => _deltaJson[this] ??= {
    if (peers.isNotEmpty)
      'peers': [for (final peer in peers.values) peer.toJson()],
    if (chats.isNotEmpty)
      'chats': [for (final chat in chats.values) chat.toJson()],
    if (joins.isNotEmpty) 'joins': [for (final join in joins) join.toJson()],
    if (detachedControls.isNotEmpty)
      'detachedControls': [
        for (final control in detachedControls) control.toJson(),
      ],
    if (deleted.isNotEmpty)
      'deleted': {
        for (final MapEntry(:key, :value) in deleted.entries)
          key: value.toUtc().toIso8601String(),
      },
  };

  static DeltaChats fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return const DeltaChats();
    final deleted = json['deleted'];
    final peerRows = {
      for (final row in (json['peers'] as List? ?? const []).take(maxPeers))
        if (row is Map<String, dynamic> && row['fingerprint'] is String)
          row['fingerprint'] as String: row,
    };
    final chatRows = {
      for (final row in (json['chats'] as List? ?? const []).take(
        maxChats + 128,
      ))
        if (row is Map<String, dynamic> && row['key'] is String)
          row['key'] as String: row,
    };
    return _boundedDeltaAvatars(
      DeltaChats(
        peers: {
          for (final peer in [
            for (final row in peerRows.values)
              ?DeltaPeer.fromJson(row, loadAvatar: false),
          ])
            peer.fingerprint: peer,
        },
        chats: {
          for (final chat in [
            for (final row in chatRows.values)
              ?DeltaChat.fromJson(row, loadAvatar: false),
          ])
            chat.key: chat,
        },
        joins: [
          for (final join in (json['joins'] as List? ?? const []).take(
            maxJoins,
          ))
            ?DeltaJoin.fromJson(join),
        ],
        detachedControls: [
          for (final c in (json['detachedControls'] as List? ?? const []).take(
            128,
          ))
            if (DeltaPendingControl.fromJson(c) case final control?)
              if (control.kind == 'delete' && control.chatKey.isNotEmpty)
                control,
        ],
        deleted: {
          if (deleted is Map<String, dynamic>)
            for (final MapEntry(:key, :value) in deleted.entries)
              if (DateTime.tryParse(value is String ? value : '')
                  case final at?)
                key: at.toUtc(),
        },
      ),
      peerRows: peerRows,
      chatRows: chatRows,
    );
  }
}

Map<String, DateTime> _dates(Object? value) => {
  if (value is Map<String, dynamic>)
    for (final e in value.entries.take(DeltaLimits.members * 2))
      if (DateTime.tryParse(e.value is String ? e.value : '') case final date?)
        e.key: date.toUtc(),
};

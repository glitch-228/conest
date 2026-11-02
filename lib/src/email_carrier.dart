import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' show SocketException;
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'carrier.dart';
import 'email/carrier_mail.dart';
import 'email/imap.dart';
import 'email/delta_download.dart';
import 'email/mail_socket.dart';
import 'email/smtp.dart';
import 'limits/network_budgets.dart';
import 'limits/network_limiter.dart';
import 'network_errors.dart';
import 'transport_models.dart';

/// Chatmail servers a new email carrier can create an account on. Any
/// chatmail server works; these are run by different operators (from
/// chatmail.at/relays, October 2026). Networks block or throttle some of
/// them and not others, and which ones changes, so a new account goes to
/// whichever answer fastest here (see [reachableChatmailServers]).
const List<String> defaultChatmailDomains = [
  'nine.testrun.org',
  'chat.adminforge.de',
  'mailchat.pl',
  'tarpit.fun',
  'chat.vim.wtf',
  'd.gaufr.es',
  'e2ee.im',
  'toque.im',
  'chatmail.email',
  'chtml.ca',
  'mehl.cloud',
  'delta.disobey.net',
  'chika.aangat.lahat.computer',
  'uninterest.ing',
  'e2ee.wang',
  'chatmail.culturanerd.it',
  'chat.nuvon.app',
  'sweetfern.net',
  'nibblehole.com',
  'chatmail.woodpeckersnest.space',
];

/// Of [domains], those whose IMAP greeting arrives within [timeout] on this
/// network, fastest first. Every probe's connection is closed (no login is
/// tried), late ones too. Stops waiting once [enough] have answered.
/// A mail server answers here, but this network stops its connections
/// once they carry real mail (see [ImapClient.checkTransfer]).
class MailServerStallsException implements Exception {
  const MailServerStallsException(this.host);
  final String host;
  @override
  String toString() =>
      'Mail from $host stops after a few kilobytes on this network.';
}

Future<List<String>> reachableChatmailServers(
  List<String> domains, {
  MailConnector? connector,
  Future<MailSocket> Function(String host, String alpn)? viaHttpsPort,
  Duration timeout = const Duration(seconds: 20),
  int enough = 3,
  int parallel = 4,
  Duration headStart = const Duration(seconds: 4),
  void Function(String line)? log,
}) async {
  // Port 993 and port 443 at once: on a censoring network the mail port's
  // TLS can stall for longer than this whole probe, so trying 443 only
  // after it found nothing (seen on the device lab).
  // A port that connects and never greets is given up after a few seconds,
  // not left open until its read timeout.
  final direct =
      connector ??
      chatmailFallback(
        viaHttpsPort: (_, _) => Future.error(StateError('probe: 993 only')),
        greetingWait: const Duration(seconds: 6),
      );
  final https =
      viaHttpsPort ?? (connector == null ? connectViaHttpsPort : null);
  final answered = <String>[];
  final done = Completer<void>();
  if (domains.isEmpty) return const [];
  var pending = domains.length;
  void settle() {
    if (!done.isCompleted && (answered.length >= enough || pending == 0)) {
      done.complete();
    }
  }

  // A few servers at a time, each given a head start before the next: a
  // burst of 40 connections at once was held back by the device lab's
  // network for about 27 s (like a port scan), while one after another
  // they answered within a second.
  // Head starts still running when the probe ends are cancelled.
  final timers = <Timer>[];
  final queue = Queue.of(domains);
  var slots = parallel;
  void launch() {
    while (slots > 0 && queue.isNotEmpty && !done.isCompleted) {
      slots--;
      final domain = queue.removeFirst();
      final freed = Completer<void>();
      void free() {
        if (!freed.isCompleted) {
          freed.complete();
          slots++;
          launch();
        }
      }

      timers.add(Timer(headStart, free));
      final attempts = [
        ImapClient.connect(domain, 993, connector: direct),
        if (https != null)
          ImapClient.connect(
            domain,
            993,
            connector: (host, _, {required bool tls}) => https(host, 'imap'),
          ),
      ];
      var failed = 0;
      var won = false;
      final watch = Stopwatch()..start();
      for (final (index, attempt) in attempts.indexed) {
        final port = index == 0 ? '993' : '443';
        attempt.then(
          (client) {
            log?.call(
              '$domain:$port answered in ${watch.elapsedMilliseconds} ms',
            );
            unawaited(client.close().catchError((Object _) {}));
            if (won) return;
            won = true;
            if (!done.isCompleted) {
              answered.add(domain);
              // 443 answered first: sign-up goes there first too, rather
              // than waiting out a mail port that may stall for half a
              // minute.
              if (index == 1) chatmailReachedViaHttps.add(domain);
            }
            pending--;
            // Settled first: no server is started once enough answered.
            settle();
            free();
          },
          onError: (Object error) {
            log?.call(
              '$domain:$port failed after ${watch.elapsedMilliseconds} ms: '
              '$error',
            );
            if (++failed == attempts.length && !won) {
              pending--;
              // Settled first: no server is started once enough answered.
              settle();
              free();
            }
          },
        );
      }
    }
  }

  launch();
  await done.future.timeout(timeout, onTimeout: () {});
  for (final timer in timers) {
    timer.cancel();
  }
  return List.unmodifiable(answered);
}

/// A device's address on the email carrier: its mail address and the
/// mailbox key senders encrypt its mail with.
class EmailAddress {
  const EmailAddress({required this.mail, required this.mailboxKey});

  /// Lower-case `local@domain`.
  final String mail;

  /// 32 random bytes; the OpenPGP password of mail to this address.
  final Uint8List mailboxKey;

  String encode() => '$mail|${base64Url.encode(mailboxKey)}';

  static EmailAddress? tryParse(String value) {
    final split = value.indexOf('|');
    if (split <= 0) return null;
    final mail = value.substring(0, split);
    if (!isPlausibleMailAddress(mail)) return null;
    try {
      final key = base64Url.decode(value.substring(split + 1));
      if (key.length != 32) return null;
      return EmailAddress(mail: mail, mailboxKey: key);
    } on FormatException {
      return null;
    }
  }
}

bool isValidEmailCarrierAddress(String address) =>
    EmailAddress.tryParse(address) != null;

/// The saved email carrier account.
class EmailCarrierConfig {
  const EmailCarrierConfig({
    required this.mail,
    required this.password,
    required this.imapHost,
    required this.imapPort,
    required this.smtpHost,
    required this.smtpPort,
    required this.mailboxKey,
    this.chatmail = false,
    this.smtpAuthSuspended = false,
    this.uidValidity,
    this.lastUid = 0,
    this.deferred = const [],
    this.deferredFloorUid,
    this.serverPicked = true,
    this.movedAt,
  });

  /// A new account on a chatmail server: a random name and password; the
  /// first login creates it.
  factory EmailCarrierConfig.chatmail(
    String domain, {
    Random? random,
    bool serverPicked = true,
    DateTime? movedAt,
  }) {
    final source = random ?? Random.secure();
    String token(String alphabet, int length) => List.generate(
      length,
      (_) => alphabet[source.nextInt(alphabet.length)],
    ).join();
    return EmailCarrierConfig(
      mail: '${token('abcdefghijklmnopqrstuvwxyz0123456789', 9)}@$domain',
      password: token(
        'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789',
        32,
      ),
      imapHost: domain,
      imapPort: 993,
      smtpHost: domain,
      smtpPort: 465,
      mailboxKey: newMailboxKey(source),
      chatmail: true,
      serverPicked: serverPicked,
      movedAt: movedAt,
    );
  }

  final String mail;
  final String password;
  final String imapHost;
  final int imapPort;
  final String smtpHost;
  final int smtpPort;
  final Uint8List mailboxKey;
  final bool chatmail;
  final bool smtpAuthSuspended;

  /// Cursor writes belong to this setup, even when an address is reused.
  bool sameMailboxAs(EmailCarrierConfig other) =>
      mail == other.mail &&
      imapHost == other.imapHost &&
      imapPort == other.imapPort &&
      base64.encode(mailboxKey) == base64.encode(other.mailboxKey);

  /// Where reading resumes: the folder's UIDVALIDITY and the last UID read.
  final int? uidValidity;
  final int lastUid;
  final List<DeferredDeltaMail> deferred;
  final int? deferredFloorUid;

  /// A chatmail server this app picked (one the user named is never left
  /// for another). True for accounts from before this was kept.
  final bool serverPicked;

  /// When the account was moved here from a server this network froze.
  final DateTime? movedAt;

  static Uint8List newMailboxKey([Random? random]) {
    final source = random ?? Random.secure();
    return Uint8List.fromList(List.generate(32, (_) => source.nextInt(256)));
  }

  EmailCarrierConfig copyWith({
    bool? smtpAuthSuspended,
    int? uidValidity,
    int? lastUid,
    List<DeferredDeltaMail>? deferred,
    int? deferredFloorUid,
    bool clearDeferredFloor = false,
  }) => EmailCarrierConfig(
    mail: mail,
    password: password,
    imapHost: imapHost,
    imapPort: imapPort,
    smtpHost: smtpHost,
    smtpPort: smtpPort,
    mailboxKey: mailboxKey,
    chatmail: chatmail,
    smtpAuthSuspended: smtpAuthSuspended ?? this.smtpAuthSuspended,
    uidValidity: uidValidity ?? this.uidValidity,
    lastUid: lastUid ?? this.lastUid,
    deferred: deferred ?? this.deferred,
    deferredFloorUid: clearDeferredFloor
        ? null
        : deferredFloorUid ?? this.deferredFloorUid,
    serverPicked: serverPicked,
    movedAt: movedAt,
  );

  Map<String, Object?> toJson() => {
    'mail': mail,
    'password': password,
    'imapHost': imapHost,
    'imapPort': imapPort,
    'smtpHost': smtpHost,
    'smtpPort': smtpPort,
    'mailboxKey': base64Url.encode(mailboxKey),
    if (chatmail) 'chatmail': true,
    if (smtpAuthSuspended) 'smtpAuthSuspended': true,
    if (uidValidity != null) 'uidValidity': uidValidity,
    if (lastUid > 0) 'lastUid': lastUid,
    if (deferred.isNotEmpty)
      'deferred': [for (final mail in deferred) mail.toJson()],
    if (deferredFloorUid != null) 'deferredFloorUid': deferredFloorUid,
    if (!serverPicked) 'serverPicked': false,
    if (movedAt case final at?) 'movedAt': at.toUtc().toIso8601String(),
  };

  static EmailCarrierConfig? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final mail = json['mail'];
    final password = json['password'];
    final imapHost = json['imapHost'];
    final imapPort = json['imapPort'];
    final smtpHost = json['smtpHost'];
    final smtpPort = json['smtpPort'];
    final key = json['mailboxKey'];
    if (mail is! String ||
        !isPlausibleMailAddress(mail) ||
        password is! String ||
        imapHost is! String ||
        imapPort is! int ||
        smtpHost is! String ||
        smtpPort is! int ||
        key is! String) {
      return null;
    }
    final Uint8List mailboxKey;
    try {
      mailboxKey = base64Url.decode(key);
    } on FormatException {
      return null;
    }
    if (mailboxKey.length != 32) return null;
    return EmailCarrierConfig(
      mail: mail,
      password: password,
      imapHost: imapHost,
      imapPort: imapPort,
      smtpHost: smtpHost,
      smtpPort: smtpPort,
      mailboxKey: mailboxKey,
      chatmail: json['chatmail'] == true,
      smtpAuthSuspended: json['smtpAuthSuspended'] == true,
      uidValidity: json['uidValidity'] as int?,
      lastUid: json['lastUid'] as int? ?? 0,
      deferred: [
        for (final item
            in (json['deferred'] is List ? json['deferred'] as List : const [])
                .take(DeferredDeltaMail.maxCount))
          ?DeferredDeltaMail.fromJson(item),
      ],
      deferredFloorUid:
          json['deferredFloorUid'] is int &&
              (json['deferredFloorUid'] as int) > 0
          ? json['deferredFloorUid'] as int
          : null,
      serverPicked: json['serverPicked'] != false,
      movedAt: DateTime.tryParse(json['movedAt'] as String? ?? '')?.toUtc(),
    );
  }

  @override
  String toString() => 'EmailCarrierConfig($mail via $imapHost/$smtpHost)';
}

/// Recognized external mail could not yet be durably saved. Keep its UID.
class OtherMailRetryException implements Exception {
  const OtherMailRetryException({this.uid, this.deferredUids = const []});
  final List<int> deferredUids;
  final int? uid;
}

enum EmailCarrierState { stopped, connecting, connected, failed }

/// The email side of the carrier: reads carrier mail from the account's
/// inbox (IMAP IDLE, or polling where IDLE is missing) and sends each frame
/// as one mail (SMTP). Mail that is not carrier mail for this mailbox key
/// is left untouched; carrier mail is deleted once read.
class EmailCarrierChannel
    implements ManagedCarrierChannel, LazyFrameCarrierChannel {
  EmailCarrierChannel({
    required EmailCarrierConfig config,
    required this.onFrame,
    this.onCursor,
    this.onStalls,
    this.onStatusChanged,
    this.onSmtpAuthFailure,
    this.onOtherMail,
    this.onOtherMailBatch,
    this.deferOtherMail,
    this.onOtherMailGaveUp,
    this.otherMailMaxBytes,
    MailConnector? connector,
    this.tls = true,
    this.idleTimeout = const Duration(minutes: 25),
    this.pollInterval = const Duration(minutes: 1),
    this.connectionLimitWait = const Duration(minutes: 10),
    this.readTimeout = const Duration(seconds: 60),
    this.sendSpacing = defaultSendSpacing,
    NetworkLimiter? limiter,
    DateTime Function()? now,
    void Function(String line)? log,
  }) : _config = config,
       _smtpAuthSuspended = config.smtpAuthSuspended,
       _log = log,
       _limiter =
           limiter ??
           NetworkLimiter(
             NetworkBudgets.email(
               chatmail: config.chatmail,
             ).copyWith(gap: sendSpacing, burst: 1).withoutQuota(),
           ),
       // Chatmail servers also listen on 443, for networks that block the
       // mail ports.
       _connector =
           connector ??
           (config.chatmail
               ? chatmailFallback(log: log, viaHttps: chatmailReachedViaHttps)
               : null),
       _now = now ?? DateTime.now;

  EmailCarrierConfig _config;
  bool _smtpAuthSuspended;
  bool get smtpAuthSuspended => _smtpAuthSuspended;
  final void Function()? onSmtpAuthFailure;
  void resumeSmtpAuthentication() {
    _smtpAuthSuspended = false;
    _config = _config.copyWith(smtpAuthSuspended: false);
  }
  final MailConnector? _connector;
  final DateTime Function() _now;
  final void Function(String line)? _log;

  /// TLS from the first byte; off only for servers on this machine.
  final bool tls;
  final Duration idleTimeout;
  final Duration pollInterval;

  /// How long to wait after the server refused another connection.
  final Duration connectionLimitWait;

  /// How long a command's answer may take before the connection counts as
  /// stalled.
  final Duration readTimeout;

  /// Smallest gap between two mails sent from this account. Mail servers
  /// limit what one account sends (chatmail relays answer "450 Too much
  /// mail" and later cut the connection of an account that keeps pushing:
  /// device lab, a phone whose every send then failed); the gap doubles
  /// when a server pushes back and eases after each mail it takes. The
  /// account's [NetworkLimiter] (see [NetworkBudgets.email]) keeps it.
  static const Duration defaultSendSpacing = Duration(milliseconds: 1200);

  // How long a mail waits for its turn is the budget's: a longer queue is
  // refused at once and the caller tries again later.
  final Duration sendSpacing;
  final NetworkLimiter _limiter;

  /// The gap now in force between two mails.
  @visibleForTesting
  Duration get currentSendSpacing => _limiter.currentGap;

  Future<void> _waitForSendSlot() async {
    // A LimiterRefused: this account is busy, not the route broken.
    // The adapter took this frame's turn already, to seal after it.
    if (TurnToken.take()) return;
    await _limiter.acquire();
  }

  /// A refusal that says the account sends too fast, or a connection the
  /// server cut; not a full mailbox or a bad address (one contact's), and
  /// not a network that is away.
  static bool _serverPushedBack(Object error) {
    if (error is SmtpException) {
      return error.temporary &&
          RegExp(
            r'too (much|many)|rate|limit|slow down|throttl|quota',
            caseSensitive: false,
          ).hasMatch(error.message);
    }
    return error is SocketException &&
        RegExp(
          r'closed|reset|broken pipe',
          caseSensitive: false,
        ).hasMatch(error.message);
  }

  Future<void> _paced(
    Future<void> Function() send, {
    bool Function()? stillWanted,
  }) async {
    final generation = _generation;
    _checkSmtpAuthentication();
    await _waitForSendSlot();
    _checkSmtpAuthentication();
    if (!_started ||
        generation != _generation ||
        (stillWanted != null && !stillWanted())) {
      throw StateError('The email send was stopped.');
    }
    try {
      await send();
    } catch (error) {
      if (error is SmtpException && error.authenticationFailure) {
        _smtpAuthSuspended = true;
        _config = _config.copyWith(smtpAuthSuspended: true);
        onSmtpAuthFailure?.call();
        onStatusChanged?.call();
      }
      if (_serverPushedBack(error)) _limiter.pushedBack();
      rethrow;
    }
    _limiter.succeeded();
  }

  void _checkSmtpAuthentication() {
    if (_smtpAuthSuspended) {
      throw const SmtpException(535, 'Email sign-in needs attention.',
          stage: SmtpStage.authentication);
    }
  }

  void _authorizeSmtp(int generation, [bool Function()? stillWanted]) {
    _checkSmtpAuthentication();
    if (!_started || generation != _generation ||
        (stillWanted != null && !stillWanted())) {
      throw StateError('The email send was stopped.');
    }
  }

  /// A frame from the mail address [sender].
  final void Function(String sender, Uint8List frame) onFrame;

  /// Reading mail froze [stallsBeforeMove] times in a row after a good
  /// login: this network lets the server's connections through and then
  /// stops them (told once per start).
  final void Function()? onStalls;

  static const stallsBeforeMove = 3;
  var _stalls = 0;
  var _stallsReported = false;

  /// The folder position after mail was read, to resume after a restart.
  final void Function(int uidValidity, int lastUid)? onCursor;
  final void Function()? onStatusChanged;

  /// Mail that is not carrier mail (Delta Chat's, say): true when it was
  /// handled and may be deleted. Without it such mail is left alone.
  final Future<bool> Function(Uint8List raw)? onOtherMail;

  /// Saves bodies and the cursor together before any server deletion.
  final Future<List<bool>> Function(
    List<FetchedDeltaMail> mails,
    EmailCarrierConfig cursor,
  )?
  onOtherMailBatch;
  final bool Function(int size)? deferOtherMail;
  final Map<int, Completer<void>> _requestedDownloads = {};

  Future<void> downloadDeferred(int validity, int uid) {
    if (!_started ||
        validity != _config.uidValidity ||
        !_config.deferred.any((m) => m.uid == uid)) {
      return Future.error(StateError('This mail is no longer available.'));
    }
    final old = _requestedDownloads[uid];
    if (old != null) return old.future;
    final done = Completer<void>();
    _requestedDownloads[uid] = done;
    _wake?.complete();
    _wake = null;
    return done.future;
  }

  /// A message [onOtherMail] could not save after [maxOtherMailAttempts]
  /// tries: left on the server, and skipped.
  final void Function(int uid)? onOtherMailGaveUp;

  static const maxOtherMailAttempts = 3;
  final Map<int, int> _otherMailAttempts = {};
  final Set<int> _parkedOtherMail = {};

  /// Explicit larger budget for enabled external chats; carrier cap is unchanged.
  final int Function()? otherMailMaxBytes;

  EmailCarrierState _state = EmailCarrierState.stopped;
  String? _lastError;
  bool _started = false;
  int _generation = 0;
  Completer<void>? _wake;

  EmailCarrierConfig get config => _config.copyWith(smtpAuthSuspended: _smtpAuthSuspended);

  /// Storage capacity became available while a receive batch was waiting.
  void retryPendingMail() {
    _wake?.complete();
    _wake = null;
  }
  EmailCarrierState get state => _state;
  String? get lastError => _lastError;

  @override
  String? get localAddress =>
      EmailAddress(mail: _config.mail, mailboxKey: _config.mailboxKey).encode();

  @override
  String get routeLabel =>
      _config.mail.substring(_config.mail.indexOf('@') + 1);

  /// Logs in once; a chatmail server creates the account on first login.
  static Future<void> checkLogin(
    EmailCarrierConfig config, {
    MailConnector? connector,
    bool tls = true,
    void Function(String line)? log,
    Duration transferTimeout = transferCheckTimeout,
  }) async {
    final watch = Stopwatch()..start();
    String took() =>
        '${(watch.elapsedMilliseconds / 1000).toStringAsFixed(1)} s';
    final client = await ImapClient.connect(
      config.imapHost,
      config.imapPort,
      tls: tls,
      connector:
          connector ??
          (config.chatmail
              ? chatmailFallback(log: log, viaHttps: chatmailReachedViaHttps)
              : null),
      // No data for this long is a stall; a slow link that keeps moving is
      // not.
      lineTimeout: transferTimeout,
    );
    log?.call('IMAP ${config.imapHost} answered in ${took()}');
    var frozen = false;
    try {
      await client.login(config.mail, config.password);
      log?.call('IMAP login at ${config.imapHost} done in ${took()}');
      if (config.chatmail) {
        // A greeting and a login are a few hundred bytes; carrier mail is
        // more. Some networks freeze connections to some servers after
        // 16 KB (the lab phone's, to chat.adminforge.de): such a server
        // is no use here, however fast it answered.
        try {
          await client.checkTransfer().timeout(transferCheckLimit);
          log?.call(
            'IMAP transfer check at ${config.imapHost} passed in ${took()}',
          );
        } on TimeoutException {
          frozen = true;
          throw MailServerStallsException(config.imapHost);
        } on ImapException catch (error) {
          // A server that does not take APPEND cannot be checked this way.
          log?.call(
            'IMAP transfer check at ${config.imapHost} not possible: $error',
          );
        }
      }
    } finally {
      if (frozen) {
        // A LOGOUT would wait on the frozen connection too.
        await client
            .close()
            .timeout(const Duration(seconds: 2))
            .catchError((Object _) {});
      } else {
        await client.logout();
      }
    }
  }

  /// How long a sign-up's transfer check may go without data before the
  /// server counts as frozen here, and how long it may take in all.
  static const transferCheckTimeout = Duration(seconds: 30);
  static const transferCheckLimit = Duration(minutes: 2);

  @override
  void start() {
    if (_started) return;
    _started = true;
    _stalls = 0;
    _stallsReported = false;
    unawaited(_readLoop(++_generation));
  }

  @override
  Future<void> stop() async {
    _started = false;
    _generation++;
    _wake?.complete();
    _wake = null;
    for (final done in _requestedDownloads.values) {
      if (!done.isCompleted) {
        done.completeError(StateError('Email is stopped.'));
      }
    }
    _requestedDownloads.clear();
    _setState(EmailCarrierState.stopped);
  }

  @override
  Future<void> sendFrame(String address, Uint8List frame) async {
    final generation = _generation;
    if (!_started) throw StateError('The email carrier is stopped.');
    final to = EmailAddress.tryParse(address);
    if (to == null) throw ArgumentError('Not an email carrier address.');
    await _paced(
      () => SmtpSender.send(
        host: _config.smtpHost,
        port: _config.smtpPort,
        user: _config.mail,
        password: _config.password,
        from: _config.mail,
        to: to.mail,
        tls: tls,
        connector: _connector,
        beforeAuthenticate: () => _authorizeSmtp(generation),
        beforeSend: () => _authorizeSmtp(generation),
        message: CarrierMail.build(
          from: _config.mail,
          to: to.mail,
          mailboxKey: to.mailboxKey,
          frame: frame,
          date: _now(),
        ),
      ),
    );
  }

  @override
  Future<void> sendFrameLazy(
    String address,
    Future<Uint8List> Function() makeFrame,
  ) async {
    final generation = _generation;
    if (!_started) throw StateError('The email carrier is stopped.');
    final to = EmailAddress.tryParse(address);
    if (to == null) throw ArgumentError('Not an email carrier address.');
    await _paced(
      () => SmtpSender.send(
        host: _config.smtpHost,
        port: _config.smtpPort,
        user: _config.mail,
        password: _config.password,
        from: _config.mail,
        to: to.mail,
        tls: tls,
        connector: _connector,
        buildMessage: () async => CarrierMail.build(
          from: _config.mail,
          to: to.mail,
          mailboxKey: to.mailboxKey,
          frame: await makeFrame(),
          date: _now(),
        ),
        beforeAuthenticate: () => _authorizeSmtp(generation),
        beforeSend: () => _authorizeSmtp(generation),
      ),
    );
  }

  /// Sends [message] (RFC 5322 text) from this account to [to].
  Future<void> sendMail(
    List<String> to,
    String message, {
    bool Function()? stillWanted,
  }) async {
    final generation = _generation;
    if (!_started) throw StateError('The email carrier is stopped.');
    if (to.isEmpty) return;
    await _paced(
      () => SmtpSender.send(
        host: _config.smtpHost,
        port: _config.smtpPort,
        user: _config.mail,
        password: _config.password,
        from: _config.mail,
        to: to.first,
        moreRecipients: to.skip(1).toList(),
        tls: tls,
        connector: _connector,
        message: message,
        beforeAuthenticate: () => _authorizeSmtp(generation, stillWanted),
        beforeSend: () => _authorizeSmtp(generation, stillWanted),
      ),
      stillWanted: stillWanted,
    );
  }

  Future<void> _readLoop(int generation) async {
    bool current() => _started && generation == _generation;
    var backoff = const Duration(seconds: 2);
    while (current()) {
      ImapClient? client;
      // What it was doing, for the log when it fails.
      var step = 'connecting';
      try {
        _setState(EmailCarrierState.connecting);
        client = await ImapClient.connect(
          _config.imapHost,
          _config.imapPort,
          tls: tls,
          connector: _connector,
          lineTimeout: readTimeout,
        );
        step = 'logging in';
        await client.login(_config.mail, _config.password);
        step = 'opening the inbox';
        final (validity, next) = await client.select('INBOX');
        if (!current()) break;
        if (validity != _config.uidValidity) {
          // A new account, or UIDs restarted: start after the newest mail.
          // Nothing older can be carrier mail for this mailbox key, and a
          // large inbox of the user's own mail is never downloaded.
          final start = _config.uidValidity == null
              ? (next == null ? 0 : next - 1)
              : 0;
          final reset = _config.copyWith(
            uidValidity: validity,
            lastUid: start,
            deferred: const [],
            clearDeferredFloor: true,
          );
          for (final done in _requestedDownloads.values) {
            if (!done.isCompleted) {
              done.completeError(StateError('The mailbox changed.'));
            }
          }
          _requestedDownloads.clear();
          _parkedOtherMail.clear();
          _otherMailAttempts.clear();
          if (onOtherMailBatch != null) {
            await onOtherMailBatch!(const [], reset);
          } else {
            onCursor?.call(validity, start);
          }
          _config = reset;
        }
        _lastError = null;
        _setState(EmailCarrierState.connected);
        var storageBackoff = const Duration(seconds: 2);
        while (current()) {
          step = 'reading new mail';
          final storageFull = await _readNew(client, generation);
          // Only mail actually read counts as working again: after a mere
          // login, a connection that freezes would otherwise be retried
          // every minute, each leaving one more open at the server.
          backoff = const Duration(seconds: 2);
          _stalls = 0;
          if (storageFull) {
            final wake = Completer<void>();
            _wake = wake;
            await Future.any([
              wake.future,
              Future<void>.delayed(storageBackoff),
            ]);
            storageBackoff = storageBackoff * 2 > const Duration(minutes: 5)
                ? const Duration(minutes: 5)
                : storageBackoff * 2;
            continue;
          }
          storageBackoff = const Duration(seconds: 2);
          if (!current()) break;
          // Mail announced while reading: read again before waiting.
          if (_requestedDownloads.isNotEmpty ||
              (_config.deferredFloorUid != null &&
                  _config.deferred.length < DeferredDeltaMail.maxCount) ||
              client.takeNewMail()) {
            continue;
          }
          final wake = Completer<void>();
          _wake = wake;
          step = 'waiting for mail';
          if (client.supportsIdle) {
            await client.idle(idleTimeout, stop: wake.future);
          } else {
            await Future.any([wake.future, Future<void>.delayed(pollInterval)]);
          }
        }
      } catch (error) {
        // Closed now, not after the wait (nor with a LOGOUT a stalled link
        // would hold up): the server counts open connections per account
        // and refused new ones once failed ones piled up (device lab).
        await client
            ?.close()
            .timeout(const Duration(seconds: 2))
            .catchError((Object _) {});
        client = null;
        if (!current()) break;
        // Stopped mid-read: frozen (no data), or cut (a reset some networks
        // send instead).
        if (step == 'reading new mail' &&
            (error is TimeoutException || error is SocketException)) {
          _stalls++;
          if (_stalls >= stallsBeforeMove && !_stallsReported) {
            _stallsReported = true;
            _log?.call(
              'reading mail froze $_stalls times in a row at '
              '${_config.imapHost}: this network stops its connections',
            );
            onStalls?.call();
          }
        }
        _lastError = describeNetworkError(error);
        // The server refuses more connections from this account: it still
        // holds ones the network dropped, until its own timeout, and every
        // earlier try only added to them (the lab phone's account).
        if ('$error'.contains('Maximum number of connections') &&
            backoff < connectionLimitWait) {
          backoff = connectionLimitWait;
        }
        _log?.call(
          'reading mail failed while $step: $error; '
          'next try in ${backoff.inSeconds} s',
        );
        _setState(EmailCarrierState.failed);
        final wake = Completer<void>();
        _wake = wake;
        await Future.any([wake.future, Future<void>.delayed(backoff)]);
        backoff = backoff * 2 > const Duration(minutes: 5)
            ? (backoff > const Duration(minutes: 5)
                  ? backoff
                  : const Duration(minutes: 5))
            : backoff * 2;
      } finally {
        await client?.logout().catchError((Object _) {});
      }
    }
  }

  Future<bool> _readNew(ImapClient client, int generation) async {
    bool current() => _started && generation == _generation;
    if (onOtherMailBatch != null) return _readNewBatch(client, generation);
    final uids = await client.uidsAfter(_config.lastUid);
    for (final uid in uids) {
      if (!current()) return false;
      final size = await client.size(uid);
      final maxBytes = onOtherMail == null
          ? maxCarrierMailBytes
          : (otherMailMaxBytes?.call() ?? maxCarrierMailBytes).clamp(
              maxCarrierMailBytes,
              42 * 1024 * 1024,
            );
      if (size != null && size >= 0 && size <= maxBytes) {
        final raw = await client.fetch(uid, maxBytes: maxBytes);
        if (!current()) return false;
        final mail = raw == null
            ? null
            : CarrierMail.read(raw, _config.mailboxKey);
        var handled = false;
        if (mail != null) {
          // Delivered before deleting: a duplicate after a crash is dropped
          // by the receiver, a lost frame would not come back.
          onFrame(mail.from, mail.frame);
          handled = true;
        } else if (raw != null && onOtherMail != null) {
          try {
            handled = await onOtherMail!(raw);
            _otherMailAttempts.remove(uid);
          } on OtherMailRetryException {
            // Do not advance the durable watermark past an unsaved message,
            // a few times: a message that can never be saved (no room, too
            // many chats) would otherwise be downloaded again and again and
            // hold back every mail after it, carrier frames included. Then
            // it stays on the server, unread.
            final attempts = (_otherMailAttempts[uid] ?? 0) + 1;
            if (attempts < maxOtherMailAttempts) {
              if (_otherMailAttempts.length >= 64) _otherMailAttempts.clear();
              _otherMailAttempts[uid] = attempts;
              return true;
            }
            _otherMailAttempts.remove(uid);
            onOtherMailGaveUp?.call(uid);
          } catch (_) {
            // Not read: left on the server.
          }
          if (!current()) return false;
        }
        if (handled) {
          try {
            await client.delete(uid);
          } on ImapException {
            // A read-only or full mailbox keeps it; the cursor moves on.
          }
        }
      }
      if (!current()) return false;
      _config = _config.copyWith(lastUid: uid);
      onCursor?.call(_config.uidValidity!, uid);
    }
    return false;
  }

  // Bounded bodies, at most twenty mails / 48 MiB per durable batch.
  Future<bool> _readNewBatch(ImapClient client, int generation) async {
    bool current() => _started && generation == _generation;
    final requested = _requestedDownloads.keys.toSet();
    final initialLast = _config.lastUid;
    final floor = _config.deferredFloorUid;
    final revisit =
        floor != null &&
        (_config.deferred.length < DeferredDeltaMail.maxCount ||
            requested.isNotEmpty);
    final known = _config.deferred.map((m) => m.uid).toSet();
    final backlog = SplayTreeSet<int>();
    if (revisit) {
      backlog.addAll(
        (await client.uidsAfter(
          floor - 1,
        )).where((uid) => uid <= initialLast && !known.contains(uid)),
      );
    }
    final initialBacklog = backlog.toSet();
    final uids = {
      ...requested,
      ...backlog,
      ...await client.uidsAfter(initialLast),
    }.toList()..sort();
    if (uids.isEmpty && revisit) {
      final cursor = _config.copyWith(clearDeferredFloor: true);
      await onOtherMailBatch!(const [], cursor);
      _config = cursor;
      return false;
    }
    int? overflow = revisit ? null : floor;
    int? oldest(int? a, int? b) => a == null
        ? b
        : b == null
        ? a
        : min(a, b);
    var storageBackoff = const Duration(seconds: 2);
    for (var offset = 0; offset < uids.length;) {
      final batchStart = offset;
      final previousOverflow = overflow;
      var cursor = _config;
      final external = <FetchedDeltaMail>[];
      final handled = <int>[];
      final completed = <int>[];
      final batchUids = <int>[];
      var bytes = 0;
      var count = 0;
      while (offset < uids.length && count < 20) {
        if (!current()) return false;
        final uid = uids[offset];
        final manual = requested.contains(uid);
        final size = await client.size(uid);
        final maxBytes = (otherMailMaxBytes?.call() ?? maxCarrierMailBytes)
            .clamp(maxCarrierMailBytes, 42 * 1024 * 1024);
        if (size != null && size >= 0 && size <= maxBytes) {
          if (bytes > 0 && bytes + size > 48 * 1024 * 1024) break;
          var defer =
              !manual &&
              (_parkedOtherMail.contains(uid) ||
                  (deferOtherMail?.call(size) ?? false));
          if (defer &&
              !_parkedOtherMail.contains(uid) &&
              size <= maxCarrierMailBytes) {
            final prefix = await client.prefix(uid);
            if (prefix != null && hasCarrierPacketPrefix(prefix)) defer = false;
          }
          if (defer) {
            if (cursor.deferred.length >= DeferredDeltaMail.maxCount) {
              // The server is the overflow queue. Keep one durable floor;
              // later small/carrier mail must still get through a full list.
              overflow = oldest(overflow, uid);
            } else {
              var entry = DeferredDeltaMail(uid: uid, size: size);
              try {
                final header = await client.headers(uid);
                if (header != null) {
                  entry = DeferredDeltaMail.fromHeaders(uid, size, header);
                }
              } on FormatException {
                /* Optional, untrusted hints. UID survives. */
              }
              cursor = cursor.copyWith(deferred: [...cursor.deferred, entry]);
            }
          } else {
            final raw = await client.fetch(
              uid,
              maxBytes: min(maxBytes, 48 * 1024 * 1024 - bytes),
            );
            if (!current()) return false;
            if (raw != null) {
              bytes += raw.length;
              final mail = CarrierMail.read(raw, _config.mailboxKey);
              if (mail != null) {
                onFrame(mail.from, mail.frame);
                handled.add(uid);
              } else {
                external.add(FetchedDeltaMail(uid, raw, userRequested: manual));
              }
            }
            cursor = cursor.copyWith(
              deferred: [
                for (final m in cursor.deferred)
                  if (m.uid != uid) m,
              ],
            );
          }
        } else if (manual) {
          cursor = cursor.copyWith(
            deferred: [
              for (final m in cursor.deferred)
                if (m.uid != uid) m,
            ],
          );
        }
        if (uid > cursor.lastUid) cursor = cursor.copyWith(lastUid: uid);
        if (manual) completed.add(uid);
        backlog.remove(uid);
        batchUids.add(uid);
        offset++;
        count++;
      }
      final nextFloor = oldest(
        overflow,
        backlog.isEmpty ? null : backlog.first,
      );
      cursor = cursor.copyWith(
        deferredFloorUid: nextFloor,
        clearDeferredFloor: nextFloor == null,
      );
      try {
        final consumed = await onOtherMailBatch!(external, cursor);
        if (consumed.length != external.length) {
          throw const OtherMailRetryException();
        }
        for (var i = 0; i < consumed.length; i++) {
          if (consumed[i]) handled.add(external[i].uid);
        }
      } on OtherMailRetryException catch (error) {
        if (error.deferredUids.isNotEmpty) {
          _parkedOtherMail.addAll(error.deferredUids.take(20));
          offset = batchStart;
          overflow = previousOverflow;
          backlog.addAll(batchUids.where(initialBacklog.contains));
          continue;
        }
        final uid = error.uid;
        if (uid != null && !requested.contains(uid)) {
          if (_otherMailAttempts.length >= 64 &&
              !_otherMailAttempts.containsKey(uid)) {
            _otherMailAttempts.remove(_otherMailAttempts.keys.first);
          }
          final attempts = (_otherMailAttempts[uid] ?? 0) + 1;
          _otherMailAttempts[uid] = attempts;
          if (attempts >= maxOtherMailAttempts) {
            if (_parkedOtherMail.length >= 64) {
              _parkedOtherMail.remove(_parkedOtherMail.first);
            }
            _parkedOtherMail.add(uid);
            onOtherMailGaveUp?.call(uid);
          }
        }
        for (final uid in completed) {
          _requestedDownloads
              .remove(uid)
              ?.completeError(
                StateError('Could not save this mail. Try again.'),
              );
        }
        if (completed.isNotEmpty || !current()) return true;
        offset = batchStart;
        overflow = previousOverflow;
        backlog.addAll(batchUids.where(initialBacklog.contains));
        if (uid == null || !_parkedOtherMail.contains(uid)) {
          final wake = Completer<void>();
          _wake = wake;
          await Future.any([wake.future, Future<void>.delayed(storageBackoff)]);
          storageBackoff = Duration(
            seconds: min(storageBackoff.inSeconds * 2, 300),
          );
        }
        continue;
      }
      if (!current()) return false;
      _config = cursor;
      storageBackoff = const Duration(seconds: 2);
      for (final uid in batchUids) {
        _parkedOtherMail.remove(uid);
        _otherMailAttempts.remove(uid);
      }
      for (final uid in handled) {
        try {
          await client.delete(uid);
        } on ImapException {
          /* read-only mailbox */
        }
      }
      for (final uid in completed) {
        _requestedDownloads.remove(uid)?.complete();
      }
    }
    return false;
  }

  void _setState(EmailCarrierState state) {
    if (_state == state) return;
    _state = state;
    onStatusChanged?.call();
  }
}

/// An email carrier adapter: one mail per envelope.
CarrierTransportAdapter createEmailCarrierAdapter({
  required CarrierSealer sealer,
  DateTime Function()? now,
}) => CarrierTransportAdapter(
  kind: TransportKind.deltaChat,
  sealer: sealer,
  framing: CarrierFraming.email,
  sendAttemptTimeout: const Duration(seconds: 90),
  isValidAddress: isValidEmailCarrierAddress,
  now: now,
);

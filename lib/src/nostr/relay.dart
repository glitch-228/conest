import 'dart:async';
import '../circumvention/circumvention.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../limits/network_budgets.dart';
import '../limits/network_limiter.dart';
import '../network_errors.dart';
import 'event.dart';
import 'route_diagnostics.dart';

/// A text WebSocket to a relay; tests substitute an in-memory one.
abstract interface class NostrSocket {
  Stream<String> get messages;
  void send(String message);
  Future<void> close();
}

typedef NostrSocketConnector = Future<NostrSocket> Function(Uri url);

/// Opens a real WebSocket.
Future<NostrSocket> connectNostrSocket(Uri url) async {
  final circumvention = Circumvention.instance;
  HttpClient? client;
  if (circumvention.anyActive) {
    client = HttpClient();
    await circumvention.configure(client);
  }
  final connecting = WebSocket.connect(url.toString(), customClient: client);
  try {
    return _IoNostrSocket(
      await connecting.timeout(const Duration(seconds: 15)),
    );
  } on TimeoutException {
    // A connection that opens after all is closed, not left open.
    unawaited(connecting.then((late) => late.close(), onError: (_) {}));
    rethrow;
  }
}

class _IoNostrSocket implements NostrSocket {
  _IoNostrSocket(this._socket) {
    _socket.pingInterval = const Duration(seconds: 30);
  }

  final WebSocket _socket;

  @override
  Stream<String> get messages =>
      _socket.where((message) => message is String).cast<String>();

  @override
  void send(String message) => _socket.add(message);

  @override
  Future<void> close() => _socket.close();
}

enum NostrRelayState { disconnected, connecting, connected }

/// A relay refused an event; [rateLimited] when it asked to slow down.
class NostrRelayException implements Exception {
  const NostrRelayException(this.relay, this.message, {this.localRefusal});

  final String relay;
  final String message;

  /// Positive proof that this call never reached relay publication.
  final LimiterRefused? localRefusal;

  bool get rateLimited => message.startsWith('rate-limited');

  @override
  String toString() => '$relay: $message';
}

/// Whether a relay's OK or CLOSED [message] asks to sign in first. Some
/// relays (strfry-based, such as relay.damus.io) put "ERROR: " in front.
bool isAuthRequired(String message) => RegExp(
  r'^(?:error:\s*)?auth-required',
  caseSensitive: false,
).hasMatch(message);

/// One relay connection: reconnects with backoff, answers NIP-42
/// authentication, keeps an optional subscription and publishes events.
class NostrRelay {
  NostrRelay({
    required this.url,
    required Uint8List Function() authKey,
    NostrSocketConnector? connector,
    this.filter,
    this.onEvent,
    this.onStateChanged,
    Duration publishTimeout = const Duration(seconds: 15),
    Duration publishSpacing = defaultPublishSpacing,
    NetworkLimiter? limiter,
  }) : _authKey = authKey,
       _connector = connector ?? connectNostrSocket,
       _publishTimeout = publishTimeout,
       _limiter =
           limiter ??
           NetworkLimiter(
             NetworkBudgets.nostrRelay.copyWith(gap: publishSpacing),
           );

  /// Smallest gap between two events sent to one relay. Public relays drop
  /// the connection of a client that sends a burst (device lab: a burst of
  /// messages and receipts left every publish timed out or disconnected),
  /// so events leave one by one; the gap doubles when a relay pushes back.
  static const Duration defaultPublishSpacing = Duration(milliseconds: 200);

  /// Left after an event's turn for the relay to answer it.
  Duration get _answerAllowance {
    final third = _publishTimeout ~/ 3;
    return third < const Duration(seconds: 3)
        ? third
        : const Duration(seconds: 3);
  }

  NostrRouteRelay? routeDiagnostics;
  int _connectionGeneration = 0;
  int _socketGeneration = 0;
  int get connectionGeneration => _connectionGeneration;
  int get socketGeneration => _socketGeneration;

  final Uri url;
  final Uint8List Function() _authKey;
  final NostrSocketConnector _connector;
  final Duration _publishTimeout;

  /// This relay's turn-taking (see [NetworkBudgets.nostrRelay]).
  final NetworkLimiter _limiter;

  /// The gap now in force between two events.
  @visibleForTesting
  Duration get currentPublishSpacing => _limiter.currentGap;

  /// A relay that answers "rate-limited" or hangs up on a publisher rests:
  /// no event goes to it for 5 s, then 10, doubling to 5 minutes, and the
  /// steps start again after ten quiet minutes. A timestamp checked when an
  /// event is published; no timer.
  static const Duration _restFirst = Duration(seconds: 5);
  static const Duration _restMax = Duration(minutes: 5);
  static const Duration _restForget = Duration(minutes: 10);
  DateTime? _restUntil;
  DateTime? _lastRefusalAt;
  Duration _restStep = _restFirst;
  int _restRevision = 0;
  int _acceptedPublicationProgress = 0;
  DateTime Function() clock = DateTime.now;

  /// How long this relay is to be left alone.
  Duration get restRemaining {
    final until = _restUntil;
    if (until == null) return Duration.zero;
    final left = until.difference(clock());
    return left.isNegative ? Duration.zero : left;
  }

  void _rest(NostrRouteRelay? diagnostic) {
    _restRevision++;
    final now = clock();
    final last = _lastRefusalAt;
    if (last != null && now.difference(last) > _restForget) {
      _restStep = _restFirst;
    }
    final observation = routeDiagnostics;
    observation?.record(
      NostrRouteStage.rest,
      generation: _connectionGeneration,
      value: _restStep.inMicroseconds,
      outcome: identical(observation, diagnostic)
          ? NostrRouteOutcome.done
          : NostrRouteOutcome.observed,
    );
    _restUntil = now.add(_restStep);
    _lastRefusalAt = now;
    final doubled = _restStep * 2;
    _restStep = doubled > _restMax ? _restMax : doubled;
  }

  /// The subscription filter, read on every (re)connect so its `since`
  /// moves forward; null for a publish-only connection.
  final Map<String, Object?> Function()? filter;
  final void Function(NostrEvent event)? onEvent;
  final void Function()? onStateChanged;

  /// Largest message accepted from a relay.
  static const int maxMessageChars = 512 * 1024;

  final String _subscriptionId = _randomId();
  final Map<String, Completer<(bool, String)>> _pendingOk = {};
  final List<Completer<void>> _connectionWaiters = [];
  NostrSocket? _socket;
  StreamSubscription<String>? _subscription;
  NostrRelayState _state = NostrRelayState.disconnected;
  bool _running = false;
  bool _authenticated = false;
  bool _reading = false;
  String? _lastError;
  Duration _backoff = const Duration(seconds: 2);
  Timer? _retryTimer;
  Duration? _scheduledRetryDelay;

  Duration? get reconnectDelayForDiagnostics =>
      _retryTimer?.isActive == true ? _scheduledRetryDelay : null;
  DateTime _lastUsed = DateTime.now();

  NostrRelayState get state => _state;
  String? get lastError => _lastError;
  bool get authenticated => _authenticated;

  /// Whether the subscription is being served: connected and, for a
  /// reading connection, the relay has sent its stored events.
  bool get reading =>
      _state == NostrRelayState.connected && (filter == null || _reading);

  DateTime get lastUsed => _lastUsed;

  void start() {
    if (_running) return;
    _running = true;
    unawaited(_connect());
  }

  Future<void> stop() async {
    routeDiagnostics?.record(
      NostrRouteStage.disconnected,
      generation: _connectionGeneration,
      outcome: NostrRouteOutcome.stopped,
    );
    _running = false;
    _retryTimer?.cancel();
    _retryTimer = null;
    await _closeSocket();
    for (final waiter in _connectionWaiters) {
      if (!waiter.isCompleted) {
        waiter.completeError(StateError('Relay connection stopped.'));
      }
    }
    _connectionWaiters.clear();
    _setState(NostrRelayState.disconnected);
  }

  /// Sends [event] and waits for the relay to accept it. A relay that
  /// requires authentication gets it first and the event once more. The
  /// connection must have been started; a stopped one refuses.
  Future<void> publish(NostrEvent event) => publishLazy(() async => event);

  /// Like [publish], for an event made at the last moment: [make] is called
  /// once the connection is up and this event's turn has come, so what it
  /// seals does not wait for either.
  Future<void> publishLazy(
    Future<NostrEvent> Function() make, {
    NostrRouteAttempt? diagnosticAttempt,
  }) async {
    final diagnostic = routeDiagnostics;
    var stage = NostrRouteStage.send;
    var began = diagnostic?.trace.now;
    try {
      if (!_running) throw StateError('Relay connection is stopped.');
      if (restRemaining > Duration.zero) {
        // Resting after a refusal: the caller uses another relay.
        throw NostrRelayException(
          url.host,
          'rate-limited: resting ${restRemaining.inSeconds} s',
        );
      }
      // Work already waiting for a connection, turn or frame belongs to the
      // same failure episode even if it writes after another send's timeout.
      final admissionRestRevision = _restRevision;
      _lastUsed = DateTime.now();
      final deadline = DateTime.now().add(_publishTimeout);
      // Connected first: a turn is not spent while the connection opens.
      stage = NostrRouteStage.connectionWait;
      diagnostic?.record(
        stage,
        attempt: diagnosticAttempt,
        generation: _connectionGeneration,
        outcome: NostrRouteOutcome.begin,
      );
      await _waitConnected(deadline);
      diagnostic?.record(
        stage,
        attempt: diagnosticAttempt,
        generation: _connectionGeneration,
        elapsed: began == null ? null : diagnostic.trace.now - began,
        outcome: NostrRouteOutcome.done,
      );
      stage = NostrRouteStage.limiterWait;
      began = diagnostic?.trace.now;
      diagnostic?.record(
        stage,
        attempt: diagnosticAttempt,
        generation: _connectionGeneration,
        outcome: NostrRouteOutcome.begin,
      );
      await _waitForSlot(deadline);
      diagnostic?.record(
        stage,
        attempt: diagnosticAttempt,
        generation: _connectionGeneration,
        elapsed: began == null ? null : diagnostic.trace.now - began,
        outcome: NostrRouteOutcome.done,
      );
      stage = NostrRouteStage.frame;
      began = diagnostic?.trace.now;
      final event = await make();
      stage = NostrRouteStage.eventWrite;
      began = diagnostic?.trace.now;
      var (accepted, message) = await _send(
        event,
        deadline,
        diagnostic,
        diagnosticAttempt,
        admissionRestRevision,
      );
      if (!accepted && isAuthRequired(message)) {
        stage = NostrRouteStage.authWait;
        began = diagnostic?.trace.now;
        diagnostic?.record(
          stage,
          attempt: diagnosticAttempt,
          generation: _connectionGeneration,
          outcome: NostrRouteOutcome.begin,
        );
        await _waitForAuth(deadline);
        diagnostic?.record(
          stage,
          attempt: diagnosticAttempt,
          generation: _connectionGeneration,
          outcome: NostrRouteOutcome.done,
          elapsed: began == null ? null : diagnostic.trace.now - began,
        );
        stage = NostrRouteStage.eventWrite;
        began = diagnostic?.trace.now;
        (accepted, message) = await _send(
          event,
          deadline,
          diagnostic,
          diagnosticAttempt,
          admissionRestRevision,
        );
      }
      if (accepted) {
        _limiter.succeeded();
      } else {
        if (_pushesBack(message)) {
          _limiter.pushedBack();
          _rest(diagnostic);
        }
        throw NostrRelayException(url.host, message);
      }
    } catch (error) {
      diagnostic?.record(
        NostrRouteStage.publishFailed,
        attempt: diagnosticAttempt,
        generation: _connectionGeneration,
        value:
            error is TimeoutException &&
                error.message == 'Nostr publish: waiting for connection'
            ? NostrRouteStage.connectionWait.index
            : stage.index,
        outcome: !_running
            ? NostrRouteOutcome.stopped
            : error is NostrRelayException && error.localRefusal != null
            ? NostrRouteOutcome.refused
            : error is NostrRelayException && error.rateLimited
            ? NostrRouteOutcome.rateLimited
            : nostrRouteFailure(error),
      );
      rethrow;
    }
  }

  /// Waits for this event's turn; events leave a gap apart. A turn that
  /// would come after [deadline] is refused at once: the sender tries
  /// again later instead of piling up.
  Future<void> _waitForSlot(DateTime deadline) async {
    // Time must remain after the turn for the relay's answer.
    final wait = deadline.difference(DateTime.now()) - _answerAllowance;
    if (wait.isNegative) {
      throw NostrRelayException(
        url.host,
        'rate-limited: too many events',
        localRefusal: const LimiterRefused(LimiterRefusal.expired),
      );
    }
    try {
      await _limiter.acquire(maxWait: wait);
    } on LimiterRefused catch (error) {
      throw NostrRelayException(
        url.host,
        'rate-limited: too many events',
        localRefusal: error,
      );
    }
  }

  bool _pushesBack(String message) =>
      message.startsWith('rate-limited') ||
      message.contains('slow down') ||
      message.contains('too fast') ||
      message.contains('disconnected');

  Future<(bool, String)> _send(
    NostrEvent event,
    DateTime deadline,
    NostrRouteRelay? diagnostic,
    NostrRouteAttempt? attempt,
    int admissionRestRevision,
  ) async {
    final began = diagnostic?.trace.now;
    diagnostic?.record(
      NostrRouteStage.connectionWait,
      attempt: attempt,
      generation: _connectionGeneration,
      outcome: NostrRouteOutcome.begin,
    );
    await _waitConnected(deadline);
    diagnostic?.record(
      NostrRouteStage.connectionWait,
      attempt: attempt,
      generation: _connectionGeneration,
      outcome: NostrRouteOutcome.done,
      elapsed: began == null ? null : diagnostic.trace.now - began,
    );
    final completer = _pendingOk[event.id] = Completer<(bool, String)>();
    if (diagnostic != null && attempt != null) {
      diagnostic.trace.expectOk(
        diagnostic.instance,
        _socketGeneration,
        event.id,
        attempt,
      );
    }
    diagnostic?.record(
      NostrRouteStage.eventWrite,
      attempt: attempt,
      generation: _socketGeneration,
      outcome: NostrRouteOutcome.begin,
    );
    final writtenGeneration = _socketGeneration;
    final progressAtWrite = _acceptedPublicationProgress;
    _socket!.send(jsonEncode(['EVENT', event.toJson()]));
    try {
      final result = await completer.future.timeout(_remaining(deadline));
      if (result.$1 && _socketGeneration == writtenGeneration) {
        _acceptedPublicationProgress++;
      }
      return result;
    } on TimeoutException catch (error) {
      // One unresponsive episode gets one local penalty. Other in-flight
      // timeouts, an explicit server refusal, or a newer accepted publication
      // must not multiply it. A fresh admission after rest can escalate again.
      if (_running &&
          _socketGeneration == writtenGeneration &&
          _restRevision == admissionRestRevision &&
          _acceptedPublicationProgress == progressAtWrite) {
        _limiter.pushedBack();
        _rest(diagnostic);
      }
      throw TimeoutException(
        'Nostr publish: waiting for relay OK',
        error.duration,
      );
    } finally {
      _pendingOk.remove(event.id);
    }
  }

  Future<void> _waitConnected(DateTime deadline) async {
    if (_state == NostrRelayState.connected) return;
    final waiter = Completer<void>();
    _connectionWaiters.add(waiter);
    try {
      await waiter.future.timeout(_remaining(deadline));
    } on TimeoutException catch (error) {
      throw TimeoutException(
        'Nostr publish: waiting for connection',
        error.duration,
      );
    } finally {
      _connectionWaiters.remove(waiter);
    }
  }

  Future<void> _waitForAuth(DateTime deadline) async {
    while (!_authenticated) {
      if (DateTime.now().isAfter(deadline)) {
        throw NostrRelayException(url.host, 'auth-required: timed out');
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  Duration _remaining(DateTime deadline) {
    final left = deadline.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  Future<void> _connect() async {
    if (!_running || _state != NostrRelayState.disconnected) return;
    final generation = ++_connectionGeneration;
    final diagnostic = routeDiagnostics;
    diagnostic?.record(NostrRouteStage.connect, generation: generation);
    _setState(NostrRelayState.connecting);
    try {
      final socket = await _connector(url);
      if (!_running) {
        diagnostic?.record(
          NostrRouteStage.connected,
          generation: generation,
          outcome: NostrRouteOutcome.stopped,
        );
        await socket.close();
        return;
      }
      _socket = socket;
      _socketGeneration = generation;
      _authenticated = false;
      _closedForAuth = false;
      _authResubscribes = 0;
      _subscription = socket.messages.listen(
        (raw) => _handle(raw, generation),
        onDone: () => _lost(generation),
        onError: (Object error) {
          _lastError = describeNetworkError(error);
          _lost(generation);
        },
        cancelOnError: true,
      );
      _lastError = null;
      _backoff = const Duration(seconds: 2);
      routeDiagnostics?.record(
        NostrRouteStage.connected,
        generation: generation,
        outcome: generation == _connectionGeneration
            ? NostrRouteOutcome.done
            : NostrRouteOutcome.stale,
      );
      _setState(NostrRelayState.connected);
      _subscribe();
      for (final waiter in List.of(_connectionWaiters)) {
        if (!waiter.isCompleted) waiter.complete();
      }
    } catch (error) {
      final observation = _running ? routeDiagnostics : diagnostic;
      observation?.record(
        NostrRouteStage.connectFailed,
        generation: generation,
        outcome: generation == _connectionGeneration
            ? nostrRouteFailure(error)
            : NostrRouteOutcome.stale,
      );
      _lastError = describeNetworkError(error);
      _setState(NostrRelayState.disconnected);
      _scheduleRetry();
    }
  }

  void _subscribe() {
    final current = filter?.call();
    if (current == null) return;
    _reading = false;
    _socket?.send(jsonEncode(['REQ', _subscriptionId, current]));
  }

  void _lost(int generation) {
    routeDiagnostics?.record(
      NostrRouteStage.disconnected,
      generation: generation,
      socket: _socketGeneration,
      outcome: generation == _socketGeneration
          ? NostrRouteOutcome.done
          : NostrRouteOutcome.stale,
    );
    _reading = false;
    unawaited(_closeSocket());
    for (final pending in _pendingOk.values) {
      if (!pending.isCompleted) {
        pending.complete((false, 'error: disconnected'));
      }
    }
    _setState(NostrRelayState.disconnected);
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (!_running) return;
    _retryTimer?.cancel();
    routeDiagnostics?.record(
      NostrRouteStage.backoff,
      generation: _connectionGeneration,
      value: _backoff.inMicroseconds,
    );
    _scheduledRetryDelay = _backoff;
    _retryTimer = Timer(_backoff, () => unawaited(_connect()));
    final doubled = _backoff * 2;
    _backoff = doubled > const Duration(minutes: 2)
        ? const Duration(minutes: 2)
        : doubled;
  }

  Future<void> _closeSocket() async {
    final subscription = _subscription;
    final socket = _socket;
    _subscription = null;
    _socket = null;
    _socketGeneration = 0;
    await subscription?.cancel();
    await socket?.close().catchError((Object _) {});
  }

  void _handle(String raw, int generation) {
    if (raw.length > maxMessageChars) return;
    final Object? message;
    try {
      message = jsonDecode(raw);
    } on FormatException {
      return;
    }
    if (message is! List || message.isEmpty) return;
    switch (message) {
      case ['EVENT', final String id, final Object? json]
          when id == _subscriptionId:
        final event = NostrEvent.fromJson(json);
        if (event != null) onEvent?.call(event);
      case ['OK', final String id, final bool accepted, ...]:
        final text = message.length > 3 && message[3] is String
            ? message[3] as String
            : '';
        if (id == _authEventId) {
          _authenticated = accepted;
          _authEventId = null;
          if (!accepted) {
            _lastError =
                'Cannot read from this relay: it refused to sign in '
                '($text). Replace it with another relay.';
          } else if (_closedForAuth) {
            _closedForAuth = false;
            _subscribe();
          }
          onStateChanged?.call();
        }
        final pending = _pendingOk[id];
        final diagnostic = routeDiagnostics;
        diagnostic?.trace.ok(
          diagnostic.ordinal,
          diagnostic.instance,
          id,
          generation,
          accepted
              ? NostrRouteOutcome.accepted
              : isAuthRequired(text)
              ? NostrRouteOutcome.authRequired
              : text.startsWith('rate-limited')
              ? NostrRouteOutcome.rateLimited
              : NostrRouteOutcome.rejected,
          late: pending == null || pending.isCompleted,
        );
        if (pending != null && !pending.isCompleted) {
          pending.complete((accepted, text));
        }
      case ['EOSE', final String id] when id == _subscriptionId:
        _reading = true;
        _lastError = null;
        onStateChanged?.call();
      case ['CLOSED', final String id, ...] when id == _subscriptionId:
        final text = message.length > 2 && message[2] is String
            ? message[2] as String
            : '';
        _reading = false;
        if (!isAuthRequired(text)) {
          _lastError = text.isEmpty
              ? 'The relay closed the subscription.'
              : text;
        } else if (_authenticated && _authResubscribes < 2) {
          // Signed in before the refusal arrived: ask once more.
          _authResubscribes++;
          _subscribe();
        } else {
          _closedForAuth = true;
          _lastError = _authenticated
              ? 'The relay refuses to serve messages to this key: $text'
              : 'Signing in to the relay…';
        }
        onStateChanged?.call();
      case ['AUTH', final String challenge]:
        _authenticate(challenge);
      case ['NOTICE', final String text]:
        _lastError = text;
        onStateChanged?.call();
      default:
        break;
    }
  }

  String? _authEventId;
  bool _closedForAuth = false;
  int _authResubscribes = 0;

  void _authenticate(String challenge) {
    if (challenge.length > 512) return;
    final event = NostrEvent.sign(
      secretKey: _authKey(),
      kind: NostrKind.clientAuth,
      tags: [
        ['relay', url.toString()],
        ['challenge', challenge],
      ],
      content: '',
      createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
    _authEventId = event.id;
    _socket?.send(jsonEncode(['AUTH', event.toJson()]));
  }

  void _setState(NostrRelayState state) {
    if (_state == state) return;
    _state = state;
    // A snapshot observes current state, including a connection inherited
    // when tracing began; it is distinct from a recorded connector result.
    routeDiagnostics?.record(
      NostrRouteStage.snapshot,
      generation: _connectionGeneration,
      value: state.index,
      socket: _socketGeneration,
    );
    onStateChanged?.call();
  }

  static String _randomId() {
    final random = Random.secure();
    return List<int>.generate(
      8,
      (_) => random.nextInt(256),
    ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  }
}

import 'dart:async';

import 'sync_planner.dart';

/// Starts closed and closes again on errors or stream termination. Each pair
/// can consult the same state using its effective policy.
class NetworkGate {
  NetworkGate(Stream<NetworkKind> states) {
    _subscription = states.listen(
      _setCurrent,
      onError: (_) => _setCurrent(NetworkKind.unknown),
      onDone: () => _setCurrent(NetworkKind.unknown),
    );
  }
  NetworkKind _current = NetworkKind.unknown;
  final _ready = Completer<void>();
  final _changes = StreamController<NetworkKind>.broadcast(sync: true);
  late final StreamSubscription<NetworkKind> _subscription;
  NetworkKind get current => _current;

  /// Completes after the first classification, including unknown or failure.
  Future<void> get ready => _ready.future;

  /// Android initially reports unknown while capabilities are being resolved.
  Future<void> waitUntilClassified() async {
    await ready;
    if (_current == NetworkKind.unknown) {
      await changes.firstWhere((state) => state != NetworkKind.unknown);
    }
  }

  /// Emits synchronously after the state changes, including loss of monitoring.
  Stream<NetworkKind> get changes => _changes.stream;

  void _setCurrent(NetworkKind state) {
    if (!_ready.isCompleted) _ready.complete();
    if (state == _current) return;
    _current = state;
    _changes.add(state);
  }

  bool allows(NetworkPolicy global, NetworkPolicy? pair) =>
      networkAllowed(effectivePolicy(global, pair), _current);
  Future<void> dispose() async {
    _setCurrent(NetworkKind.unknown);
    await _subscription.cancel();
    await _changes.close();
  }
}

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
  final _changes = StreamController<NetworkKind>.broadcast(sync: true);
  late final StreamSubscription<NetworkKind> _subscription;
  NetworkKind get current => _current;

  /// Emits synchronously after the state changes, including loss of monitoring.
  Stream<NetworkKind> get changes => _changes.stream;

  void _setCurrent(NetworkKind state) {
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

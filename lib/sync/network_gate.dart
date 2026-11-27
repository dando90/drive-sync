import 'dart:async';

import 'sync_planner.dart';

/// Starts closed and closes again on errors or stream termination. Each pair
/// can consult the same state using its effective policy.
class NetworkGate {
  NetworkGate(Stream<NetworkKind> states) {
    _subscription = states.listen(
      (state) => _current = state,
      onError: (_) => _current = NetworkKind.unknown,
      onDone: () => _current = NetworkKind.unknown,
    );
  }
  NetworkKind _current = NetworkKind.unknown;
  late final StreamSubscription<NetworkKind> _subscription;
  NetworkKind get current => _current;
  bool allows(NetworkPolicy global, NetworkPolicy? pair) =>
      networkAllowed(effectivePolicy(global, pair), _current);
  Future<void> dispose() async {
    _current = NetworkKind.unknown;
    await _subscription.cancel();
  }
}

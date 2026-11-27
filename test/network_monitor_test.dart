import 'dart:async';

import 'package:drivesync/sync/network_gate.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('gate defaults closed and applies global and per-pair rules', () async {
    final events = StreamController<NetworkKind>(sync: true);
    final gate = NetworkGate(events.stream);
    expect(gate.allows(NetworkPolicy.roaming, null), isFalse);
    events.add(NetworkKind.mobile);
    expect(gate.allows(NetworkPolicy.wifiOnly, null), isFalse);
    expect(gate.allows(NetworkPolicy.wifiOnly, NetworkPolicy.mobile), isTrue);
    events.add(NetworkKind.roaming);
    expect(gate.allows(NetworkPolicy.mobile, null), isFalse);
    expect(gate.allows(NetworkPolicy.mobile, NetworkPolicy.roaming), isTrue);
    events.add(NetworkKind.unknown);
    expect(gate.allows(NetworkPolicy.roaming, null), isFalse);
    await events.close();
    await gate.dispose();
  });
  test('gate closes when network stream errors', () async {
    final events = StreamController<NetworkKind>(sync: true);
    final gate = NetworkGate(events.stream);
    events.add(NetworkKind.wifi);
    expect(gate.allows(NetworkPolicy.wifiOnly, null), isTrue);
    events.addError(StateError('lost'));
    expect(gate.allows(NetworkPolicy.roaming, null), isFalse);
    await events.close();
    await gate.dispose();
  });
  test('observers see changes and monitoring failure synchronously', () async {
    final events = StreamController<NetworkKind>(sync: true);
    final gate = NetworkGate(events.stream);
    final observed = <NetworkKind>[];
    final subscription = gate.changes.listen((state) {
      expect(gate.current, state);
      observed.add(state);
    });
    events.add(NetworkKind.wifi);
    events.add(NetworkKind.wifi);
    events.add(NetworkKind.mobile);
    events.addError(StateError('monitor lost'));
    expect(observed, [
      NetworkKind.wifi,
      NetworkKind.mobile,
      NetworkKind.unknown,
    ]);
    await events.close();
    await gate.dispose();
    await subscription.cancel();
  });
}

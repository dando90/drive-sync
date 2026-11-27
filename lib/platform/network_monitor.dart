import 'dart:async';

import 'package:flutter/services.dart';

import '../sync/sync_planner.dart';
import '../ports/network_events.dart';

/// Android emits conservative classifications; errors close the gate.
class AndroidNetworkMonitor implements NetworkEvents {
  AndroidNetworkMonitor({EventChannel? channel})
    : _channel = channel ?? const EventChannel('it.drivesync/network');
  final EventChannel _channel;

  @override
  Stream<NetworkKind> watch() async* {
    try {
      await for (final value in _channel.receiveBroadcastStream()) {
        yield NetworkKind.values
                .where((kind) => kind.name == value)
                .firstOrNull ??
            NetworkKind.unknown;
      }
    } catch (_) {
      yield NetworkKind.unknown;
    }
  }
}

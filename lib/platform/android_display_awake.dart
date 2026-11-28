import 'package:flutter/services.dart';
import '../ports/display_awake.dart';

class AndroidDisplayAwake implements DisplayAwake {
  AndroidDisplayAwake({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('it.drivesync/display');
  final MethodChannel _channel;

  @override
  Future<void> setEnabled(bool enabled) =>
      _channel.invokeMethod<void>('setAwake', {'enabled': enabled});
}

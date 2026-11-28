import 'package:drivesync/platform/android_display_awake.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('enables and releases the foreground display flag', () async {
    const channel = MethodChannel('test/display');
    final calls = <bool>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'setAwake');
      calls.add(call.arguments['enabled'] as bool);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final display = AndroidDisplayAwake(channel: channel);
    await display.setEnabled(true);
    await display.setEnabled(false);
    expect(calls, [true, false]);
  });
}

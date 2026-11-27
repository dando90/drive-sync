import 'package:drivesync/platform/android_foreground_guard.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('only one foreground operation holds the process guard', () async {
    const channel = MethodChannel('test/guard');
    String? owner;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'acquire') {
            if (owner != null) return null;
            return owner = 'token';
          }
          if (call.method == 'release' && call.arguments['token'] == owner) {
            owner = null;
            return true;
          }
          return false;
        });
    final guard = AndroidForegroundGuard(channel: channel);
    final lease = await guard.tryAcquire('a');
    expect(lease, isNotNull);
    expect(await guard.tryAcquire('b'), isNull);
    await lease!.release();
    await lease.release();
    expect(await guard.tryAcquire('b'), isNotNull);
  });
}

import 'package:drivesync/platform/android_debug_job_scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('it.drivesync/test_debug_job');
  final calls = <MethodCall>[];
  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return call.method == 'schedule' ? true : null;
        });
  });
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );

  test('schedules the selected pair and cancels the diagnostic', () async {
    final scheduler = AndroidDebugJobScheduler(channel: channel);
    expect(await scheduler.schedule('pair'), isTrue);
    await scheduler.cancel();
    expect(calls.map((call) => call.method), ['schedule', 'cancel']);
    expect(calls.first.arguments, 'pair');
  });
  test('invalid pair is rejected before contacting Android', () async {
    await expectLater(
      AndroidDebugJobScheduler(channel: channel).schedule(''),
      throwsFormatException,
    );
    expect(calls, isEmpty);
  });
}

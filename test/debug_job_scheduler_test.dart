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
  test(
    'checks whether the selected pair has a diagnostic in Android',
    () async {
      final scheduler = AndroidDebugJobScheduler(channel: channel);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return true;
          });
      expect(await scheduler.pending('pair'), isTrue);
      expect(calls.single.method, 'pending');
      expect(calls.single.arguments, 'pair');
      await expectLater(scheduler.pending(''), throwsFormatException);
      expect(calls, hasLength(1));
    },
  );
  test('download diagnostic sends an explicit opt-in flag', () async {
    final scheduler = AndroidDebugJobScheduler(channel: channel);
    expect(
      await scheduler.schedule('pair', experimentalDownload: true),
      isTrue,
    );
    expect(calls.single.arguments, {
      'pairId': 'pair',
      'experimentalDownload': true,
    });
  });
  test('directory diagnostic sends its own explicit opt-in flag', () async {
    final scheduler = AndroidDebugJobScheduler(channel: channel);
    expect(
      await scheduler.schedule(
        'pair',
        experimentalDownload: true,
        experimentalEmptyDirectories: true,
      ),
      isTrue,
    );
    expect(calls.single.arguments, {
      'pairId': 'pair',
      'experimentalDownload': true,
      'experimentalEmptyDirectories': true,
    });
  });
}

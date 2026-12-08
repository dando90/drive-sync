import 'package:drivesync/platform/android_experimental_journal_append.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/journal-append');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  test('validates arguments and bounds the returned progress', () async {
    final bridge = AndroidExperimentalJournalAppend(channel: channel);
    final operation = 'a' * 32;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'experimentalJournalAppend');
      expect(call.arguments['path'], 'nested/file');
      expect(call.arguments['operationId'], operation);
      return 12;
    });
    Future<int> run({
      String path = 'nested/file',
      String token = 'test',
      int offset = 10,
    }) => bridge.append(
      token: token,
      pairId: 'pair',
      path: path,
      operationId: operation,
      offset: offset,
      expectedSize: 20,
    );
    expect(await run(), 12);
    await expectLater(run(path: '../file'), throwsFormatException);
    await expectLater(run(token: ''), throwsFormatException);
    messenger.setMockMethodCallHandler(channel, (_) async => 300000);
    await expectLater(run(), throwsStateError);
    messenger.setMockMethodCallHandler(channel, (_) async => 10);
    await expectLater(run(), throwsStateError);
    messenger.setMockMethodCallHandler(channel, (_) async => 20);
    expect(await run(offset: 20), 20);
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    await expectLater(run(), throwsStateError);
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw PlatformException(code: 'append_unavailable'),
    );
    await expectLater(run(), throwsA(isA<PlatformException>()));
  });
}

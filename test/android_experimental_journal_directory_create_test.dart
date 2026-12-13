import 'package:drivesync/platform/android_experimental_journal_directory_create.dart';
import 'package:drivesync/platform/android_foreground_guard.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const guard = MethodChannel('test/directory-guard');
  const channel = MethodChannel('test/directory-create');
  const root =
      'content://com.android.externalstorage.documents/tree/primary%3Atest';
  const uri =
      'content://com.android.externalstorage.documents/document/primary%3Atest%2Ffolder';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() {
    messenger.setMockMethodCallHandler(guard, null);
    messenger.setMockMethodCallHandler(channel, null);
  });
  test('binds creation to the held lease and validates the reply', () async {
    messenger.setMockMethodCallHandler(
      guard,
      (call) async => call.method == 'acquire' ? 'token' : true,
    );
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'experimentalJournalDirectoryCreate');
      expect(call.arguments['pairId'], 'pair');
      return {'rootUri': root, 'path': 'folder', 'uri': uri};
    });
    final lease = (await AndroidForegroundGuard(
      channel: guard,
      experimentalDirectoryCreate: AndroidExperimentalJournalDirectoryCreate(
        channel: channel,
      ),
    ).tryAcquire('pair'))!;
    expect(
      await lease.createDirectoryExperimental(
        path: 'folder',
        operationId: 'a' * 32,
        expectedRoot: root,
      ),
      uri,
    );
    await expectLater(
      lease.createDirectoryExperimental(
        path: '../folder',
        operationId: 'a' * 32,
        expectedRoot: root,
      ),
      throwsFormatException,
    );
    expect(calls, 1);
    messenger.setMockMethodCallHandler(channel, (_) async {
      calls++;
      throw PlatformException(code: 'uncertain');
    });
    await expectLater(
      lease.createDirectoryExperimental(
        path: 'folder',
        operationId: 'a' * 32,
        expectedRoot: root,
      ),
      throwsA(isA<PlatformException>()),
    );
    expect(calls, 2);
    await lease.release();
    expect(
      () => lease.createDirectoryExperimental(
        path: 'folder',
        operationId: 'a' * 32,
        expectedRoot: root,
      ),
      throwsStateError,
    );
  });
}

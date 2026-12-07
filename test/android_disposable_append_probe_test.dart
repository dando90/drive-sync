import 'package:drivesync/platform/android_local_folders.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('it.drivesync/folders');
  const tree =
      'content://com.android.externalstorage.documents/tree/primary%3Atest';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'passes the chosen test tree and validates the disposable result',
    () async {
      final name = 'drivesync-prova-${'a' * 32}.bin';
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'probeDisposableAppend');
        expect(call.arguments['treeUri'], tree);
        return {'name': name, 'passed': true};
      });
      final result = await AndroidLocalFolders().probeDisposableAppend(tree);
      expect(result.name, name);
      expect(result.passed, isTrue);
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {
          'name': name,
          'passed': false,
          'issue': 'folder_not_empty',
        },
      );
      expect(
        (await AndroidLocalFolders().probeDisposableAppend(tree)).issue,
        'folder_not_empty',
      );
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {
          'name': name,
          'passed': false,
          'issue': 'untrusted raw message',
        },
      );
      await expectLater(
        AndroidLocalFolders().probeDisposableAppend(tree),
        throwsStateError,
      );
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {'name': '../existing', 'passed': true},
      );
      await expectLater(
        AndroidLocalFolders().probeDisposableAppend(tree),
        throwsStateError,
      );
      await expectLater(
        AndroidLocalFolders().probeDisposableAppend('content://unknown/tree'),
        throwsFormatException,
      );
    },
  );
}

import 'package:crypto/crypto.dart';
import 'package:drivesync/platform/android_experimental_file_creator.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/experimental-create');
  const tree =
      'content://com.android.externalstorage.documents/tree/primary%3Atest';
  const document =
      'content://com.android.externalstorage.documents/tree/primary%3Atest/document/primary%3Atest%2Ffile.txt';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'accepts only the exact empty file returned by the native probe',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'createExperimentalDownloadFile');
        expect(call.arguments['path'], 'file.txt');
        return {
          'type': 'file',
          'path': 'file.txt',
          'uri': document,
          'size': 0,
          'sha256': sha256.convert([]).toString(),
          'modifiedMillis': 1735689600000,
        };
      });
      final file = await AndroidExperimentalFileCreator(
        channel: channel,
      ).create(tree, 'file.txt');
      expect(file.uri, document);
      expect(file.size, 0);
    },
  );

  test(
    'never retries errors or accepts a renamed or populated result',
    () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        throw PlatformException(code: 'local_creation_uncertain');
      });
      final creator = AndroidExperimentalFileCreator(channel: channel);
      await expectLater(
        creator.create(tree, 'file.txt'),
        throwsA(isA<PlatformException>()),
      );
      expect(calls, 1);
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => {
          'type': 'file',
          'path': 'other.txt',
          'uri': document,
          'size': 1,
          'sha256': sha256.convert([]).toString(),
          'modifiedMillis': 1735689600000,
        },
      );
      await expectLater(creator.create(tree, 'file.txt'), throwsStateError);
      await expectLater(creator.create(tree, '../file'), throwsFormatException);
      await expectLater(
        creator.create('content://untrusted/tree/root', 'file.txt'),
        throwsFormatException,
      );
    },
  );
}

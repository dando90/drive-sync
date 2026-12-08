import 'package:drivesync/platform/android_experimental_journal_create.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/journal-create');
  const root =
      'content://com.android.externalstorage.documents/tree/primary%3Atest';
  const uri =
      'content://com.android.externalstorage.documents/document/primary%3Atest%2Ffile';
  const emptyHash =
      'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  test(
    'validates created identity and never retries an uncertain response',
    () async {
      final bridge = AndroidExperimentalJournalCreate(channel: channel);
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        expect(call.method, 'experimentalJournalCreate');
        expect(call.arguments['pairId'], 'pair');
        return {
          'rootUri': root,
          'path': 'file',
          'type': 'file',
          'uri': uri,
          'size': 0,
          'sha256': emptyHash,
          'modifiedMillis': 123,
        };
      });
      Future<({String uri, int modifiedMillis})> run({String path = 'file'}) =>
          bridge.create(
            token: 'test',
            pairId: 'pair',
            path: path,
            operationId: 'a' * 32,
            expectedRoot: root,
            expectedSize: 3,
          );
      expect((await run()).uri, uri);
      await expectLater(run(path: '../file'), throwsFormatException);
      expect(calls, 1);
      messenger.setMockMethodCallHandler(channel, (_) async {
        calls++;
        throw PlatformException(code: 'creation_uncertain');
      });
      await expectLater(run(), throwsA(isA<PlatformException>()));
      expect(calls, 2);
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {
          'rootUri': root,
          'path': 'file',
          'type': 'file',
          'uri': uri,
          'size': 1,
          'sha256': emptyHash,
          'modifiedMillis': 123,
        },
      );
      await expectLater(run(), throwsStateError);
    },
  );
}

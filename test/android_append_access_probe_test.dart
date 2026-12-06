import 'package:drivesync/platform/android_append_access_probe.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/append-probe');
  const tree =
      'content://com.android.externalstorage.documents/tree/primary%3Atest';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('returns the result of the read-only diagnostic', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'probeExperimentalAppendAccess');
      expect(call.arguments['path'], 'file.txt');
      return true;
    });
    expect(
      await AndroidAppendAccessProbe(channel: channel).probe(tree, 'file.txt'),
      isTrue,
    );
    messenger.setMockMethodCallHandler(channel, (call) async => false);
    expect(
      await AndroidAppendAccessProbe(channel: channel).probe(tree, 'file.txt'),
      isFalse,
    );
  });

  test(
    'rejects invalid paths, providers, missing results and permission errors',
    () async {
      final probe = AndroidAppendAccessProbe(channel: channel);
      await expectLater(probe.probe(tree, '../file'), throwsFormatException);
      await expectLater(
        probe.probe('content://unknown/tree/root', 'file'),
        throwsFormatException,
      );
      messenger.setMockMethodCallHandler(channel, (call) async => null);
      await expectLater(probe.probe(tree, 'file'), throwsStateError);
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => throw PlatformException(code: 'local_access_lost'),
      );
      await expectLater(
        probe.probe(tree, 'file'),
        throwsA(isA<PlatformException>()),
      );
    },
  );
}

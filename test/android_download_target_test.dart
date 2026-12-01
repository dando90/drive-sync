import 'package:drivesync/platform/android_download_target.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/download-target');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('returns the checked parent and reports existing target', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'inspectDownloadTarget');
      expect(call.arguments['path'], 'folder/file.txt');
      return {
        'parentUri': 'content://provider/document/folder',
        'name': 'file.txt',
        'exists': true,
      };
    });
    final target = await AndroidDownloadTargetInspector(
      channel: channel,
    ).inspect('content://provider/tree/root', 'folder/file.txt');
    expect(target.exists, isTrue);
    expect(target.parentUri, 'content://provider/document/folder');
  });

  test(
    'fails closed on errors, malformed replies, and invalid paths',
    () async {
      final inspector = AndroidDownloadTargetInspector(channel: channel);
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => throw PlatformException(code: 'local_access_lost'),
      );
      await expectLater(
        inspector.inspect('content://tree/root', 'file'),
        throwsA(isA<PlatformException>()),
      );
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => {
          'parentUri': 'file:///local',
          'name': 'file',
          'exists': false,
        },
      );
      await expectLater(
        inspector.inspect('content://tree/root', 'file'),
        throwsFormatException,
      );
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => {
          'parentUri': 'content://other/document/folder',
          'name': 'file',
          'exists': false,
        },
      );
      await expectLater(
        inspector.inspect('content://tree/root', 'file'),
        throwsFormatException,
      );
      await expectLater(
        inspector.inspect('content://tree/root', '../file'),
        throwsFormatException,
      );
    },
  );
}

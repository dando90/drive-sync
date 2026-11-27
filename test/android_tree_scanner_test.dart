import 'package:drivesync/platform/android_tree_scanner.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/tree');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('decodes native metadata and digest', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => [
        {
          'path': 'folder/a',
          'uri': 'content://test/document/a',
          'size': 3,
          'sha256': 'a' * 64,
          'modifiedMillis': 1700000000000,
        },
      ],
    );
    final result = await AndroidTreeScanner(
      channel: channel,
    ).scan('content://tree/id');
    expect(result.single.path, 'folder/a');
    expect(result.single.version.fingerprint, 'a' * 64);
  });

  test('returns empty directories separately from files', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => [
        {'type': 'directory', 'path': 'empty'},
      ],
    );
    final snapshot = await AndroidTreeScanner(
      channel: channel,
    ).scanSnapshot('content://tree/id');
    expect(snapshot.files, isEmpty);
    expect(snapshot.directories, ['empty']);
  });
  test('reads bounded bytes with the original file metadata', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'readChunk');
      expect(call.arguments['offset'], 1);
      expect(call.arguments['size'], 3);
      return Uint8List.fromList([2, 3]);
    });
    final file = AndroidScannedFile(
      path: 'a',
      uri: 'content://test/document/a',
      size: 3,
      version: FileVersion(
        fingerprint: 'a' * 64,
        modifiedAt: DateTime.fromMillisecondsSinceEpoch(
          1700000000000,
          isUtc: true,
        ),
      ),
    );
    final source = AndroidUploadSource(file, channel: channel);
    expect(await source.read(1, 2), [2, 3]);
    await expectLater(source.read(2, 2), throwsRangeError);
  });
  test('does not accept missing or duplicate metadata', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => [
        {
          'path': 'a',
          'uri': 'content://test/document/a',
          'size': 3,
          'sha256': 'bad',
          'modifiedMillis': 0,
        },
      ],
    );
    await expectLater(
      AndroidTreeScanner(channel: channel).scan('content://tree/id'),
      throwsFormatException,
    );
  });
}

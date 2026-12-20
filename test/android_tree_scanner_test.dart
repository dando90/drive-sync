import 'package:drivesync/platform/android_tree_scanner.dart';
import 'package:drivesync/platform/android_local_folders.dart';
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

  test('opening a source rejects a file changed since preview', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => [
        {
          'path': 'a',
          'uri': 'content://test/document/a',
          'size': 3,
          'sha256': 'b' * 64,
          'modifiedMillis': 1700000000000,
        },
      ],
    );
    final folders = AndroidLocalFolders(
      scanner: AndroidTreeScanner(channel: channel),
    );
    final expected = FileVersion(
      fingerprint: 'a' * 64,
      modifiedAt: DateTime.utc(2025),
    );
    await expectLater(
      folders.openSource('content://tree/id', 'a', expected),
      throwsStateError,
    );
  });

  test(
    'background source scans and reads using the headless channel',
    () async {
      const background = MethodChannel('it.drivesync/background_folders');
      final methods = <String>[];
      messenger.setMockMethodCallHandler(background, (call) async {
        methods.add(call.method);
        if (call.method == 'scanRootFile') {
          return [
            {
              'path': 'a',
              'uri': 'content://test/document/a',
              'size': 3,
              'sha256': 'a' * 64,
              'modifiedMillis': 1700000000000,
            },
          ];
        }
        if (call.method == 'readChunk') return Uint8List.fromList([1, 2, 3]);
        throw StateError('unexpected method');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(background, null));
      final folders = AndroidLocalFolders.background();
      final source = await folders.openSource(
        'content://tree/id',
        'a',
        FileVersion(fingerprint: 'a' * 64, modifiedAt: DateTime.utc(2025)),
      );
      expect(await source.read(0, 3), [1, 2, 3]);
      expect(methods, ['scanRootFile', 'readChunk']);
    },
  );

  test(
    'inspects only the requested root file through the native adapter',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'scanRootFile');
        expect(call.arguments['name'], 'a');
        return [
          {
            'path': 'a',
            'uri': 'content://test/document/a',
            'size': 3,
            'sha256': 'a' * 64,
            'modifiedMillis': 1700000000000,
          },
        ];
      });
      final folders = AndroidLocalFolders(
        scanner: AndroidTreeScanner(channel: channel),
      );
      expect(
        (await folders.inspectRootFile('content://tree/id', 'a')).fingerprint,
        'a' * 64,
      );
    },
  );
  test('rejects an unexpected file from targeted scanning', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => [
        {
          'path': 'other',
          'uri': 'content://test/document/a',
          'size': 3,
          'sha256': 'a' * 64,
          'modifiedMillis': 1700000000000,
        },
      ],
    );
    await expectLater(
      AndroidTreeScanner(
        channel: channel,
      ).scanRootFile('content://tree/id', 'a'),
      throwsFormatException,
    );
  });
  test('propagates revoked access during targeted scanning', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => throw PlatformException(code: 'scan_failed'),
    );
    await expectLater(
      AndroidTreeScanner(
        channel: channel,
      ).scanRootFile('content://tree/id', 'a'),
      throwsA(isA<PlatformException>()),
    );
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
  test('incomplete native read never returns bytes for upload', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => throw PlatformException(
        code: 'read_failed',
        message: 'metadati incompleti',
      ),
    );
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
    await expectLater(
      AndroidUploadSource(file, channel: channel).read(0, 3),
      throwsA(isA<PlatformException>()),
    );
  });
  test('requests and verifies an exact nested path', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'scanRelativeFile');
      expect(call.arguments['name'], 'a/b.txt');
      return [
        {
          'path': 'a/b.txt',
          'uri': 'content://test/document/b',
          'size': 1,
          'sha256': 'a' * 64,
          'modifiedMillis': 1700000000000,
        },
      ];
    });
    final file = await AndroidTreeScanner(
      channel: channel,
    ).scanRelativeFile('content://tree/id', 'a/b.txt');
    expect(file.path, 'a/b.txt');
  });
  test('rejects traversal and mismatched nested paths', () async {
    final scanner = AndroidTreeScanner(channel: channel);
    await expectLater(
      scanner.scanRelativeFile('content://tree/id', '../bad'),
      throwsFormatException,
    );
    await expectLater(
      scanner.scanRootFile('content://tree/id', 'a/b'),
      throwsFormatException,
    );
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => [
        {
          'path': 'a/other',
          'uri': 'content://test/document/b',
          'size': 1,
          'sha256': 'a' * 64,
          'modifiedMillis': 1700000000000,
        },
      ],
    );
    await expectLater(
      scanner.scanRelativeFile('content://tree/id', 'a/b'),
      throwsFormatException,
    );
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
  test('distinguishes confirmed absence from failed targeted scans', () async {
    final scanner = AndroidTreeScanner(channel: channel);
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'inspectRelativeFile');
      expect(call.arguments['name'], 'folder/file.txt');
      return [];
    });
    expect(
      await scanner.inspectRelativeFileIfPresent(
        'content://tree/id',
        'folder/file.txt',
      ),
      isNull,
    );
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => throw PlatformException(code: 'local_access_lost'),
    );
    await expectLater(
      scanner.inspectRelativeFileIfPresent(
        'content://tree/id',
        'folder/file.txt',
      ),
      throwsA(isA<PlatformException>()),
    );
    await expectLater(
      scanner.inspectRelativeFileIfPresent('content://tree/id', '../file'),
      throwsFormatException,
    );
  });

  test('rejects unexpected results during absence inspection', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => [
        {'type': 'directory', 'path': 'folder/file.txt'},
      ],
    );
    await expectLater(
      AndroidTreeScanner(
        channel: channel,
      ).inspectRelativeFileIfPresent('content://tree/id', 'folder/file.txt'),
      throwsFormatException,
    );
  });
}

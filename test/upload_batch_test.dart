import 'package:drivesync/sync/sync_planner.dart';
import 'package:drivesync/sync/sync_preview.dart';
import 'package:drivesync/sync/upload_batch.dart';
import 'package:flutter_test/flutter_test.dart';

PreviewItem item(String path, {bool eligible = true}) =>
    PreviewItem(path: path, action: SyncAction.upload, newRemoteFile: eligible);

void main() {
  test('uploads eligible files including nested paths in order', () async {
    final calls = <String>[];
    final progress = <String>[];
    final result = await const UploadBatch().run(
      items: [
        item('a'),
        item('folder/b'),
        item('c', eligible: false),
        item('d'),
      ],
      permitted: () => true,
      upload: (entry) async {
        calls.add(entry.path);
        return entry.path == 'a';
      },
      onProgress: (done, total, path) => progress.add('$done/$total:$path'),
    );
    expect(calls, ['a', 'folder/b', 'd']);
    expect(progress, ['0/3:a', '1/3:folder/b', '2/3:d']);
    expect(result.completed, 3);
    expect(result.cleanupPending, isTrue);
    expect(result.error, isNull);
  });
  test('stops on first failure without starting following files', () async {
    final calls = <String>[];
    final result = await const UploadBatch().run(
      items: [item('a'), item('b'), item('c')],
      permitted: () => true,
      upload: (entry) async {
        calls.add(entry.path);
        if (entry.path == 'b') throw StateError('failure');
        return false;
      },
    );
    expect(calls, ['a', 'b']);
    expect(result.completed, 1);
    expect(result.failedPath, 'b');
    expect(result.error, isA<StateError>());
  });
  test('records each verified upload before starting the next one', () async {
    final events = <String>[];
    final result = await const UploadBatch().run(
      items: [item('a'), item('b')],
      permitted: () => true,
      upload: (entry) async {
        events.add('upload:${entry.path}');
        return entry.path == 'a';
      },
      onCompleted: (done, total, pending) async {
        events.add('saved:$done/$total:$pending');
        if (done == 1) throw StateError('informational status unavailable');
      },
    );
    expect(events, [
      'upload:a',
      'saved:1/2:true',
      'upload:b',
      'saved:2/2:true',
    ]);
    expect(result.completed, 2);
    expect(result.error, isNull);
  });
  test('stops before next file when network or foreground is lost', () async {
    var allowed = true;
    final calls = <String>[];
    final result = await const UploadBatch().run(
      items: [item('a'), item('b')],
      permitted: () => allowed,
      upload: (entry) async {
        calls.add(entry.path);
        allowed = false;
        return false;
      },
    );
    expect(calls, ['a']);
    expect(result.completed, 1);
    expect(result.failedPath, 'b');
  });
  test('rejects duplicate or invalid paths before transferring', () async {
    var calls = 0;
    await expectLater(
      const UploadBatch().run(
        items: [item('a'), item('a')],
        permitted: () => true,
        upload: (_) async {
          calls++;
          return false;
        },
      ),
      throwsFormatException,
    );
    expect(calls, 0);
  });
}

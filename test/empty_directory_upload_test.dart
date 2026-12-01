import 'package:drivesync/sync/empty_directory_upload.dart';
import 'package:drivesync/sync/storage.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'creates an empty directory after rechecking the local snapshot',
    () async {
      final created = <String>[];
      await const EmptyDirectoryUpload().run(
        path: 'a/b',
        scan: () async =>
            const LocalSnapshot(files: [], directories: ['a', 'a/b']),
        permitted: () => true,
        create: (path) async => created.add(path),
      );
      expect(created, ['a/b']);
    },
  );
  test('does not create when a new file appears inside', () async {
    var created = false;
    await expectLater(
      const EmptyDirectoryUpload().run(
        path: 'a',
        scan: () async => LocalSnapshot(
          files: [
            StoredFile(
              path: 'a/file',
              version: FileVersion(
                fingerprint: 'a',
                modifiedAt: DateTime.utc(2025),
              ),
            ),
          ],
          directories: const ['a'],
        ),
        permitted: () => true,
        create: (_) async {
          created = true;
        },
      ),
      throwsStateError,
    );
    expect(created, isFalse);
  });
  test(
    'does not create when missing, inaccessible or network becomes forbidden',
    () async {
      var calls = 0;
      await expectLater(
        const EmptyDirectoryUpload().run(
          path: 'a',
          scan: () async => const LocalSnapshot(files: []),
          permitted: () => true,
          create: (_) async {
            calls++;
          },
        ),
        throwsStateError,
      );
      await expectLater(
        const EmptyDirectoryUpload().run(
          path: 'a',
          scan: () async => throw StateError('permission'),
          permitted: () => true,
          create: (_) async {
            calls++;
          },
        ),
        throwsStateError,
      );
      var allowed = true;
      await expectLater(
        const EmptyDirectoryUpload().run(
          path: 'a',
          scan: () async {
            allowed = false;
            return const LocalSnapshot(files: [], directories: ['a']);
          },
          permitted: () => allowed,
          create: (_) async {
            calls++;
          },
        ),
        throwsStateError,
      );
      expect(calls, 0);
    },
  );
  test('rejects invalid paths before scanning', () async {
    var scanned = false;
    await expectLater(
      const EmptyDirectoryUpload().run(
        path: '../a',
        scan: () async {
          scanned = true;
          return const LocalSnapshot(files: []);
        },
        permitted: () => true,
        create: (_) async {},
      ),
      throwsFormatException,
    );
    expect(scanned, isFalse);
  });
}

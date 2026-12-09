import 'package:drivesync/drive/drive_inventory.dart';
import 'package:drivesync/drive/drive_snapshot_source.dart';
import 'package:drivesync/platform/local_folder_snapshot_source.dart';
import 'package:drivesync/ports/local_folders.dart';
import 'package:drivesync/sync/storage.dart';
import 'package:drivesync/sync/initial_baseline.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';

import 'initial_baseline_test.dart' show Guard, History;

class TestFolders extends Fake implements LocalFolders {
  @override
  Future<LocalSnapshot> scan(String treeUri) async {
    expect(treeUri, 'selected-tree');
    return LocalSnapshot(
      files: [
        StoredFile(
          path: 'a',
          version: FileVersion(
            fingerprint: 'a' * 64,
            modifiedAt: DateTime.utc(2025),
          ),
        ),
      ],
      directories: const ['empty'],
    );
  }
}

void main() {
  test(
    'local source forwards the selected tree and empty directories',
    () async {
      final snapshot = await LocalFolderSnapshotSource(
        folders: TestFolders(),
        treeUri: 'selected-tree',
      ).scanSnapshot();
      expect(snapshot.files.single.path, 'a');
      expect(snapshot.directories, ['empty']);
    },
  );
  test('Drive source includes verified files and empty directories', () async {
    final remote = DriveBinaryFile(
      id: 'id',
      path: 'a',
      modifiedAt: DateTime.utc(2025),
      size: 3,
      sha256: null,
    );
    final source = DriveSnapshotSource(
      scan: () async => DriveInventoryResult(
        files: [remote],
        unsupported: [],
        directories: ['empty'],
      ),
      checksum: (file, permitted) async => 'b' * 64,
      permitted: () => true,
      expectedAccountId: 'account',
      currentAccountId: () => 'account',
    );
    final snapshot = await source.scanSnapshot();
    expect(snapshot.files.single.version.fingerprint, 'b' * 64);
    expect(snapshot.directories, ['empty']);
  });
  test(
    'read-only adapters can establish history for a verified match',
    () async {
      final remote = DriveBinaryFile(
        id: 'id',
        path: 'a',
        modifiedAt: DateTime.utc(2025),
        size: 3,
        sha256: null,
      );
      final history = History();
      final baseline = InitialBaseline(
        local: LocalFolderSnapshotSource(
          folders: TestFolders(),
          treeUri: 'selected-tree',
        ),
        cloud: DriveSnapshotSource(
          scan: () async =>
              DriveInventoryResult(files: [remote], unsupported: []),
          checksum: (_, __) async => 'a' * 64,
          permitted: () => true,
          expectedAccountId: 'account',
          currentAccountId: () => 'account',
        ),
        history: history,
        guard: Guard(),
      );
      expect(
        await baseline.recordMatches(
          pairId: 'pair',
          networkPermitted: () => true,
        ),
        ['a'],
      );
      expect(history.entries['a']!.cloud!.fingerprint, 'a' * 64);
    },
  );
  test('unsupported Drive items abort the whole snapshot', () async {
    var checksumCalls = 0;
    final source = DriveSnapshotSource(
      scan: () async =>
          const DriveInventoryResult(files: [], unsupported: ['document']),
      checksum: (_, __) async {
        checksumCalls++;
        return 'a' * 64;
      },
      permitted: () => true,
      expectedAccountId: 'account',
      currentAccountId: () => 'account',
    );
    await expectLater(source.scanSnapshot(), throwsStateError);
    expect(checksumCalls, 0);
  });
  test(
    'loss of permission while resolving a checksum aborts the snapshot',
    () async {
      var permitted = true;
      final remote = DriveBinaryFile(
        id: 'id',
        path: 'a',
        modifiedAt: DateTime.utc(2025),
        size: 3,
        sha256: null,
      );
      final source = DriveSnapshotSource(
        scan: () async =>
            DriveInventoryResult(files: [remote], unsupported: []),
        checksum: (_, __) async {
          permitted = false;
          return 'a' * 64;
        },
        permitted: () => permitted,
        expectedAccountId: 'account',
        currentAccountId: () => 'account',
      );
      await expectLater(source.scanSnapshot(), throwsStateError);
    },
  );
  test('account change during checksum prevents initial history', () async {
    var account = 'account';
    final remote = DriveBinaryFile(
      id: 'id',
      path: 'a',
      modifiedAt: DateTime.utc(2025),
      size: 3,
      sha256: null,
    );
    final history = History();
    final baseline = InitialBaseline(
      local: LocalFolderSnapshotSource(
        folders: TestFolders(),
        treeUri: 'selected-tree',
      ),
      cloud: DriveSnapshotSource(
        scan: () async =>
            DriveInventoryResult(files: [remote], unsupported: []),
        checksum: (_, allowed) async {
          account = 'other';
          expect(allowed(), isFalse);
          return 'a' * 64;
        },
        permitted: () => true,
        expectedAccountId: 'account',
        currentAccountId: () => account,
      ),
      history: history,
      guard: Guard(),
    );
    await expectLater(
      baseline.recordMatches(pairId: 'pair', networkPermitted: () => true),
      throwsStateError,
    );
    expect(history.entries, isEmpty);
    expect(history.saves, 0);
  });
}

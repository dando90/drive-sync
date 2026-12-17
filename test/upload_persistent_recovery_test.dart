import 'dart:io';

import 'package:drivesync/drive/drive_checksum_resolver.dart';
import 'package:drivesync/drive/drive_id_reservations.dart';
import 'package:drivesync/drive/drive_lookup.dart';
import 'package:drivesync/drive/new_file_upload.dart';
import 'package:drivesync/drive/resumable_upload.dart';
import 'package:drivesync/drive/secure_upload_sessions.dart';
import 'package:drivesync/platform/sqlite_sync_history.dart';
import 'package:drivesync/platform/sqlite_upload_intents.dart';
import 'package:drivesync/sync/storage.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'new_file_upload_test.dart'
    show MemoryGuard, MemoryVault, Remote, Source, version;

class FailingHistory implements SyncHistory {
  FailingHistory(this.delegate);
  final SyncHistory delegate;
  @override
  Future<Map<String, PreviousVersions>> load(String pairId) =>
      delegate.load(pairId);
  @override
  Future<void> save(
    String pairId,
    Map<String, PreviousVersions> versions,
  ) async {
    throw StateError('injected history failure');
  }
}

void main() {
  sqfliteFfiInit();
  test(
    'recovers uploaded file after reopening SQLite without creating a duplicate',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'upload-recovery-',
      );
      final dbPath = '${directory.path}/history.sqlite';
      Database? db;
      try {
        db = await databaseFactoryFfi.openDatabase(dbPath);
        await SqliteSyncHistory.createSchema(db);
        final remote = Remote();
        final vault = MemoryVault();
        Future<Map<String, String>> headers() async => {};
        NewFileUpload operation(SyncHistory history) => NewFileUpload(
          guard: MemoryGuard(),
          history: history,
          intents: SqliteUploadIntents(db!),
          lookup: DriveLookup(
            client: remote.client,
            headers: headers,
            networkPermitted: () => true,
          ),
          ids: DriveIdReservations(
            client: remote.client,
            headers: headers,
            vault: vault,
          ),
          uploader: ResumableDriveUpload(
            client: remote.client,
            headers: headers,
            sessions: SecureUploadSessions(vault: vault),
          ),
          checksum: DriveChecksumResolver(
            client: remote.client,
            headers: headers,
          ),
        );
        Future<NewUploadResult> run(NewFileUpload upload) => upload.run(
          pairId: 'pair',
          expectedAccountId: 'account',
          currentAccountId: () => 'account',
          parentId: 'parent',
          relativePath: 'file.txt',
          expectedLocal: version,
          source: Source(),
          verifyLocal: () async => version,
          networkPermitted: () => true,
        );
        await expectLater(
          run(operation(FailingHistory(SqliteSyncHistory(db)))),
          throwsStateError,
        );
        expect(remote.uploaded, isTrue);
        expect(remote.createRequests, 1);
        expect(await SqliteSyncHistory(db).load('pair'), isEmpty);
        expect(vault.values, isNotEmpty);
        await db.close();
        db = await databaseFactoryFfi.openDatabase(dbPath);
        final result = await run(operation(SqliteSyncHistory(db)));
        expect(result.recovered, isTrue);
        expect(remote.createRequests, 1);
        expect(
          (await SqliteSyncHistory(
            db,
          ).load('pair'))['file.txt']!.cloud!.fingerprint,
          version.fingerprint,
        );
        expect(vault.values, isEmpty);
      } finally {
        await db?.close();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'recovers the original baseline after reopening and a local edit',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'upload-old-version-',
      );
      final dbPath = '${directory.path}/history.sqlite';
      Database? db;
      try {
        db = await databaseFactoryFfi.openDatabase(dbPath);
        await SqliteSyncHistory.createSchema(db);
        final remote = Remote()..dropUploadResponse = true;
        final vault = MemoryVault();
        Future<Map<String, String>> headers() async => {};
        NewFileUpload operation() => NewFileUpload(
          guard: MemoryGuard(),
          history: SqliteSyncHistory(db!),
          intents: SqliteUploadIntents(db),
          lookup: DriveLookup(
            client: remote.client,
            headers: headers,
            networkPermitted: () => true,
          ),
          ids: DriveIdReservations(
            client: remote.client,
            headers: headers,
            vault: vault,
          ),
          uploader: ResumableDriveUpload(
            client: remote.client,
            headers: headers,
            sessions: SecureUploadSessions(vault: vault),
          ),
          checksum: DriveChecksumResolver(
            client: remote.client,
            headers: headers,
          ),
        );
        await expectLater(
          operation().run(
            pairId: 'pair',
            expectedAccountId: 'account',
            currentAccountId: () => 'account',
            parentId: 'parent',
            relativePath: 'file.txt',
            expectedLocal: version,
            source: Source(),
            verifyLocal: () async => version,
            networkPermitted: () => true,
          ),
          throwsA(anything),
        );
        await db.close();
        db = await databaseFactoryFfi.openDatabase(dbPath);
        final changed = FileVersion(
          fingerprint: 'c' * 64,
          modifiedAt: DateTime.utc(2026),
        );
        final result = await operation().recoverUploadedVersion(
          pairId: 'pair',
          expectedAccountId: 'account',
          currentAccountId: () => 'account',
          parentId: 'parent',
          relativePath: 'file.txt',
          networkPermitted: () => true,
          verifyParent: () async => true,
          verifyLocal: () async => changed,
        );
        expect(result.cleanupPending, isFalse);
        final saved = (await SqliteSyncHistory(db).load('pair'))['file.txt']!;
        expect(saved.local!.modifiedAt, version.modifiedAt);
        expect(saved.local!.fingerprint, version.fingerprint);
        expect(remote.createRequests, 1);
        expect(vault.values, isEmpty);
      } finally {
        await db?.close();
        await directory.delete(recursive: true);
      }
    },
  );
}

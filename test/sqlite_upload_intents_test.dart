import 'dart:io';

import 'package:drivesync/platform/sqlite_sync_history.dart';
import 'package:drivesync/platform/sqlite_upload_intents.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  test(
    'version 8 migration preserves history and adds the upload index',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'upload-index-migration-',
      );
      final path = '${dir.path}/history.db';
      Database? db;
      try {
        db = await databaseFactoryFfi.openDatabase(
          path,
          options: OpenDatabaseOptions(
            version: 8,
            onCreate: (db, _) async {
              await SqliteSyncHistory.createHistorySchema(db);
              await SqliteSyncHistory.createRunLeaseSchema(db);
              await SqliteSyncHistory.createDownloadJournalSchema(db);
              await SqliteSyncHistory.createDownloadSourceSchema(db);
              await SqliteSyncHistory.createDownloadCreationAttemptSchema(db);
              await SqliteSyncHistory.addDownloadCreationIdentity(db);
              await SqliteSyncHistory.createLocalDirectoryCreationSchema(db);
              await SqliteSyncHistory.createLocalDirectoryAttemptSchema(db);
            },
          ),
        );
        await db.insert('sync_history', {
          'pair_id': 'pair',
          'path': 'a',
          'local_hash': 'a',
          'local_modified': 1,
          'cloud_hash': 'a',
          'cloud_modified': 1,
        });
        await db.insert('download_publications', {
          'pair_id': 'pair',
          'path': 'pending.txt',
          'operation_id': 'download-op',
          'stage_key': 'a' * 64,
          'root_id': 'local-root',
          'phase': 'prepared',
        });
        await db.insert('local_directory_creations', {
          'pair_id': 'pair',
          'path': 'pending-dir',
          'operation_id': 'dir-op',
          'root_id': 'local-root',
          'phase': 'creating',
        });
        await db.close();
        db = await databaseFactoryFfi.openDatabase(
          path,
          options: OpenDatabaseOptions(
            version: 10,
            onUpgrade: (db, from, to) =>
                SqliteSyncHistory.upgradeSchema(db, from, to),
          ),
        );
        expect((await db.query('sync_history')).single['path'], 'a');
        expect(
          (await db.query('download_publications')).single['path'],
          'pending.txt',
        );
        expect(
          (await db.query('local_directory_creations')).single['path'],
          'pending-dir',
        );
        expect(
          await SqliteUploadIntents(db).hasPendingUpload('pair', 'a'),
          isFalse,
        );
      } finally {
        await db?.close();
        await dir.delete(recursive: true);
      }
    },
  );

  test(
    'version 9 intents keep unknown source timestamps after migration',
    () async {
      final dir = await Directory.systemTemp.createTemp('upload-v9-');
      final path = '${dir.path}/history.db';
      Database? db;
      try {
        db = await databaseFactoryFfi.openDatabase(
          path,
          options: OpenDatabaseOptions(
            version: 9,
            onCreate: (db, _) => SqliteSyncHistory.createUploadIntentSchema(db),
          ),
        );
        await db.insert('upload_intents', {
          'pair_id': 'pair',
          'path': 'old',
          'identity_hash': 'a' * 64,
          'source_hash': 'b' * 64,
        });
        await db.close();
        db = await databaseFactoryFfi.openDatabase(
          path,
          options: OpenDatabaseOptions(
            version: 10,
            onUpgrade: (db, from, to) =>
                SqliteSyncHistory.upgradeSchema(db, from, to),
          ),
        );
        final index = SqliteUploadIntents(db);
        expect(
          (await index.pendingUploadVersion('pair', 'old'))!.sourceModifiedAt,
          isNull,
        );
        final original = DateTime.utc(2025, 3, 5, 12, 34, 56, 789, 123);
        await index.prepareUpload(
          pairId: 'pair',
          path: 'new',
          identityHash: 'c' * 64,
          sourceHash: 'd' * 64,
          sourceModifiedAt: original,
        );
        await index.prepareUpload(
          pairId: 'pair',
          path: 'new',
          identityHash: 'c' * 64,
          sourceHash: 'd' * 64,
          sourceModifiedAt: DateTime.utc(2026),
        );
        expect(
          (await index.pendingUploadVersion('pair', 'new'))!.sourceModifiedAt,
          original,
        );
        await index.prepareUpload(
          pairId: 'pair',
          path: 'old',
          identityHash: 'a' * 64,
          sourceHash: 'b' * 64,
          sourceModifiedAt: original,
        );
        expect(
          (await index.pendingUploadVersion('pair', 'old'))!.sourceModifiedAt,
          isNull,
        );
      } finally {
        await db?.close();
        await dir.delete(recursive: true);
      }
    },
  );

  test(
    'intent survives reopening and rejects another source version',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'upload-index-recovery-',
      );
      final path = '${dir.path}/history.db';
      Database? db;
      try {
        db = await databaseFactoryFfi.openDatabase(path);
        await SqliteSyncHistory.createSchema(db);
        var index = SqliteUploadIntents(db);
        Future<void> prepare(String identity, String source) =>
            index.prepareUpload(
              pairId: 'pair',
              path: 'folder/a',
              identityHash: identity,
              sourceHash: source,
            );
        await prepare('a' * 64, 'b' * 64);
        await db.close();
        db = await databaseFactoryFfi.openDatabase(path);
        index = SqliteUploadIntents(db);
        expect(await index.hasPendingUpload('pair', 'folder/a'), isTrue);
        expect(await index.pendingUploadPaths('pair'), ['folder/a']);
        expect(await index.pendingUploadPaths('another-pair'), isEmpty);
        await prepare('a' * 64, 'b' * 64);
        await expectLater(prepare('c' * 64, 'd' * 64), throwsStateError);
        await expectLater(
          index.finishUpload(
            pairId: 'pair',
            path: 'folder/a',
            identityHash: 'c' * 64,
            sourceHash: 'd' * 64,
          ),
          throwsStateError,
        );
        expect(await index.hasPendingUpload('pair', 'folder/a'), isTrue);
        await index.finishUpload(
          pairId: 'pair',
          path: 'folder/a',
          identityHash: 'a' * 64,
          sourceHash: 'b' * 64,
        );
        expect(await index.hasPendingUpload('pair', 'folder/a'), isFalse);
        expect(await index.pendingUploadPaths('pair'), isEmpty);
      } finally {
        await db?.close();
        await dir.delete(recursive: true);
      }
    },
  );
}

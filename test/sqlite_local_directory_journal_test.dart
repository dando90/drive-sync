import 'dart:io';

import 'package:drivesync/platform/sqlite_local_directory_journal.dart';
import 'package:drivesync/platform/sqlite_sync_history.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  test(
    'migration treats existing directory attempts as already dispatched',
    () async {
      final dir = await Directory.systemTemp.createTemp('directory-v7-');
      final path = '${dir.path}/history.sqlite';
      var db = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 7,
          onCreate: (db, _) =>
              SqliteSyncHistory.createLocalDirectoryCreationSchema(db),
        ),
      );
      final intent = LocalDirectoryCreation(
        pairId: 'pair',
        path: 'a',
        rootId: 'root',
        operationId: 'd' * 32,
        phase: 'creating',
      );
      await SqliteLocalDirectoryJournal(db).begin(intent);
      await db.close();
      db = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 8,
          onUpgrade: (db, from, to) =>
              SqliteSyncHistory.upgradeSchema(db, from, to),
        ),
      );
      try {
        await expectLater(
          SqliteLocalDirectoryJournal(db).claim(intent),
          throwsA(isA<DatabaseException>()),
        );
        expect(
          (await SqliteLocalDirectoryJournal(
            db,
          ).listPending('pair')).single.phase,
          'creating',
        );
      } finally {
        await db.close();
        await dir.delete(recursive: true);
      }
    },
  );
  test(
    'uncertain creation survives restart, rejects retry and completes only by exact identity',
    () async {
      final dir = await Directory.systemTemp.createTemp('directory-journal-');
      final path = '${dir.path}/history.sqlite';
      var db = await databaseFactoryFfi.openDatabase(path);
      addTearDown(() async {
        await db.close();
        await dir.delete(recursive: true);
      });
      await SqliteSyncHistory.createSchema(db);
      var journal = SqliteLocalDirectoryJournal(db);
      final intent = LocalDirectoryCreation(
        pairId: 'pair',
        path: 'a/b',
        rootId: 'root',
        operationId: 'a' * 32,
        phase: 'creating',
      );
      await journal.begin(intent);
      await db.close();
      db = await databaseFactoryFfi.openDatabase(path);
      journal = SqliteLocalDirectoryJournal(db);
      final pending = (await journal.listPending('pair')).single;
      expect(pending.phase, 'creating');
      await expectLater(
        journal.begin(intent),
        throwsA(isA<DatabaseException>()),
      );
      await expectLater(journal.complete(pending), throwsStateError);
      await expectLater(
        journal.markCreated(pending, 'content://provider/document/folder'),
        throwsStateError,
      );
      await journal.claim(pending);
      await expectLater(
        journal.cancelBeforeDispatch(pending),
        throwsStateError,
      );
      await expectLater(
        journal.claim(pending),
        throwsA(isA<DatabaseException>()),
      );
      await journal.markCreated(pending, 'content://provider/document/folder');
      final created = (await journal.listPending('pair')).single;
      final stale = LocalDirectoryCreation(
        pairId: created.pairId,
        path: created.path,
        rootId: created.rootId,
        operationId: created.operationId,
        phase: 'created',
        documentId: 'different',
      );
      await expectLater(journal.complete(stale), throwsStateError);
      expect(
        (await journal.listPending('pair')).single.documentId,
        created.documentId,
      );
      await journal.complete(created);
      expect(await journal.listPending('pair'), isEmpty);
      expect(await db.query('local_directory_attempts'), isEmpty);
    },
  );

  test(
    'migration from version 6 preserves history and download intents',
    () async {
      final dir = await Directory.systemTemp.createTemp('directory-migration-');
      final path = '${dir.path}/history.sqlite';
      var db = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 6,
          onCreate: (db, _) async {
            await SqliteSyncHistory.createHistorySchema(db);
            await SqliteSyncHistory.createRunLeaseSchema(db);
            await SqliteSyncHistory.createDownloadJournalSchema(db);
            await SqliteSyncHistory.createDownloadSourceSchema(db);
            await SqliteSyncHistory.createDownloadCreationAttemptSchema(db);
            await SqliteSyncHistory.addDownloadCreationIdentity(db);
          },
        ),
      );
      await SqliteSyncHistory(db).save('pair', {
        'existing': PreviousVersions(
          local: FileVersion(
            fingerprint: 'hash',
            modifiedAt: DateTime.utc(2025),
          ),
        ),
      });
      await db.insert('download_publications', {
        'pair_id': 'pair',
        'path': 'file',
        'root_id': 'root',
        'operation_id': 'b' * 32,
        'stage_key': 'c' * 64,
        'phase': 'creating',
      });
      await db.close();
      db = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 8,
          onUpgrade: (db, oldVersion, newVersion) =>
              SqliteSyncHistory.upgradeSchema(db, oldVersion, newVersion),
        ),
      );
      try {
        expect(
          (await SqliteSyncHistory(
            db,
          ).load('pair'))['existing']!.local!.fingerprint,
          'hash',
        );
        expect(
          (await db.query('download_publications')).single['phase'],
          'creating',
        );
        expect(
          await SqliteLocalDirectoryJournal(db).listPending('pair'),
          isEmpty,
        );
      } finally {
        await db.close();
        await dir.delete(recursive: true);
      }
    },
  );
}

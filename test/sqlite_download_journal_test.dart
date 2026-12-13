import 'dart:io';

import 'package:drivesync/platform/sqlite_download_journal.dart';
import 'package:drivesync/platform/sqlite_sync_history.dart';
import 'package:drivesync/platform/private_download_stage.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'new_file_upload_test.dart' show MemoryGuard;

void main() {
  sqfliteFfiInit();
  late Directory dir;
  late String dbPath;
  late Database db;
  DownloadPublicationSource source() => DownloadPublicationSource(
    accountId: 'account',
    sourceId: 'remote',
    sourceRoot: 'drive-root',
    sourceParent: 'drive-parent',
    fingerprint: 'b' * 64,
    size: 3,
    modifiedAt: DateTime.utc(2025),
  );
  DownloadPublication prepared() => DownloadPublication(
    pairId: 'pair',
    path: 'folder/file.txt',
    operationId: 'a' * 32,
    stageKey: DownloadStageIdentity(
      pairId: 'pair',
      accountId: 'account',
      remoteId: 'remote',
      fingerprint: 'b' * 64,
      size: 3,
      destinationRoot: 'root',
      destinationPath: 'folder/file.txt',
    ).key,
    rootId: 'root',
    phase: 'prepared',
  );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('download-journal-');
    dbPath = path.join(dir.path, 'history.sqlite');
    db = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    await SqliteSyncHistory.createSchema(db);
  });
  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });

  test(
    'uncertain creation is forgotten only after a locked absence check',
    () async {
      final journal = SqliteDownloadJournal(db);
      await journal.prepareRecoverable(prepared(), source());
      await journal.advance(current: prepared(), nextPhase: 'creating');
      final creating = (await journal.load('pair', 'folder/file.txt'))!;
      await journal.claimCreation(creating);
      final guard = MemoryGuard();
      final store = SqliteSyncHistory(db);
      Future<void> forget(
        Future<bool> Function(String, String) absent, {
        String root = 'root',
      }) => store.forgetUncertainDownload(
        pairId: 'pair',
        path: 'folder/file.txt',
        localRoot: root,
        guard: guard,
        isAbsent: absent,
      );
      await expectLater(forget((_, __) async => false), throwsStateError);
      await expectLater(
        forget((_, __) async => throw StateError('permission')),
        throwsStateError,
      );
      await expectLater(
        forget((_, __) async => true, root: 'other'),
        throwsStateError,
      );
      expect(await journal.load('pair', 'folder/file.txt'), isNotNull);
      expect(guard.held, isFalse);
      await forget((root, path) async {
        expect(guard.held, isTrue);
        expect(root, 'root');
        expect(path, 'folder/file.txt');
        return true;
      });
      expect(await journal.load('pair', 'folder/file.txt'), isNull);
      expect(await journal.loadSource(creating), isNull);
      expect(await db.query('download_creation_attempts'), isEmpty);
      expect(await store.load('pair'), isEmpty);
      expect(guard.held, isFalse);
    },
  );

  test(
    'forget rejects an operation changed during the absence check',
    () async {
      final journal = SqliteDownloadJournal(db);
      await journal.prepareRecoverable(prepared(), source());
      await journal.advance(current: prepared(), nextPhase: 'creating');
      final creating = (await journal.load('pair', 'folder/file.txt'))!;
      await expectLater(
        SqliteSyncHistory(db).forgetUncertainDownload(
          pairId: 'pair',
          path: creating.path,
          localRoot: creating.rootId,
          guard: MemoryGuard(),
          isAbsent: (_, __) async {
            await journal.advance(
              current: creating,
              nextPhase: 'created',
              documentId: 'uri',
            );
            return true;
          },
        ),
        throwsStateError,
      );
      expect((await journal.load('pair', creating.path))!.phase, 'created');
      expect(await journal.loadSource(creating), isNotNull);
    },
  );

  test('intent and uncertain creation survive reopening', () async {
    var journal = SqliteDownloadJournal(db);
    await journal.prepareRecoverable(prepared(), source());
    await journal.advance(current: prepared(), nextPhase: 'creating');
    await db.close();
    db = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    journal = SqliteDownloadJournal(db);
    final pending = (await journal.load('pair', 'folder/file.txt'))!;
    expect(pending.phase, 'creating');
    expect(pending.documentId, isNull);
    await journal.advance(
      current: pending,
      nextPhase: 'created',
      documentId: 'uri',
    );
    final created = (await journal.load('pair', 'folder/file.txt'))!;
    await journal.advance(current: created, nextPhase: 'publishing');
    final publishing = (await journal.load('pair', 'folder/file.txt'))!;
    await journal.advance(
      current: publishing,
      nextPhase: 'published',
      documentId: 'renamed-uri',
    );
    expect(
      (await journal.load('pair', 'folder/file.txt'))!.documentId,
      'renamed-uri',
    );
  });

  test(
    'cancels only the exact prepared intent and keeps later phases',
    () async {
      final journal = SqliteDownloadJournal(db);
      await journal.prepareRecoverable(prepared(), source());
      final stale = DownloadPublication(
        pairId: 'pair',
        path: 'folder/file.txt',
        operationId: 'c' * 32,
        stageKey: prepared().stageKey,
        rootId: 'root',
        phase: 'prepared',
      );
      await expectLater(journal.cancelPrepared(stale), throwsStateError);
      expect(await journal.loadSource(prepared()), isNotNull);
      await journal.advance(current: prepared(), nextPhase: 'creating');
      await expectLater(journal.cancelPrepared(prepared()), throwsStateError);
      expect(
        (await journal.load('pair', 'folder/file.txt'))!.phase,
        'creating',
      );
      await journal.cancelBeforeCreationDispatch(
        (await journal.load('pair', 'folder/file.txt'))!,
      );
      await journal.cancelPrepared(prepared());
      expect(await journal.load('pair', 'folder/file.txt'), isNull);
      expect(await journal.loadSource(prepared()), isNull);
      expect(await SqliteSyncHistory(db).load('pair'), isEmpty);
    },
  );

  test(
    'cannot cancel a prepared row with a recorded creation attempt',
    () async {
      final journal = SqliteDownloadJournal(db);
      await journal.prepareRecoverable(prepared(), source());
      await db.insert('download_creation_attempts', {
        'operation_id': prepared().operationId,
      });
      await expectLater(journal.cancelPrepared(prepared()), throwsStateError);
      expect(await journal.load('pair', 'folder/file.txt'), isNotNull);
    },
  );

  test('creation can be claimed only once even after reopening', () async {
    var journal = SqliteDownloadJournal(db);
    await journal.prepareRecoverable(prepared(), source());
    await journal.advance(current: prepared(), nextPhase: 'creating');
    final creating = (await journal.load('pair', 'folder/file.txt'))!;
    await journal.claimCreation(creating);
    await expectLater(
      journal.cancelBeforeCreationDispatch(creating),
      throwsStateError,
    );
    await db.close();
    db = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    journal = SqliteDownloadJournal(db);
    await expectLater(
      journal.claimCreation(creating),
      throwsA(isA<DatabaseException>()),
    );
    expect((await journal.load('pair', 'folder/file.txt'))!.phase, 'creating');
  });

  test(
    'cannot replace the created document when starting publication',
    () async {
      final journal = SqliteDownloadJournal(db);
      await journal.prepareRecoverable(prepared(), source());
      await journal.advance(current: prepared(), nextPhase: 'creating');
      final creating = (await journal.load('pair', 'folder/file.txt'))!;
      await journal.advance(
        current: creating,
        nextPhase: 'created',
        documentId: 'original',
      );
      final created = (await journal.load('pair', 'folder/file.txt'))!;

      await expectLater(
        journal.advance(
          current: created,
          nextPhase: 'publishing',
          documentId: 'different',
        ),
        throwsFormatException,
      );
      final unchanged = (await journal.load('pair', 'folder/file.txt'))!;
      expect(unchanged.phase, 'created');
      expect(unchanged.documentId, 'original');
      await journal.advance(current: unchanged, nextPhase: 'publishing');
      expect(
        (await journal.load('pair', 'folder/file.txt'))!.documentId,
        'original',
      );
    },
  );

  test('concurrent connections cannot both claim creation', () async {
    final journal = SqliteDownloadJournal(db);
    await journal.prepareRecoverable(prepared(), source());
    await journal.advance(current: prepared(), nextPhase: 'creating');
    final creating = (await journal.load('pair', 'folder/file.txt'))!;
    final otherDb = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    addTearDown(otherDb.close);
    Future<bool> claim(SqliteDownloadJournal candidate) async {
      try {
        await candidate.claimCreation(creating);
        return true;
      } on DatabaseException {
        return false;
      }
    }

    final outcomes = await Future.wait([
      claim(journal),
      claim(SqliteDownloadJournal(otherDb)),
    ]);
    expect(outcomes.where((success) => success), hasLength(1));
    expect((await journal.load('pair', 'folder/file.txt'))!.phase, 'creating');
  });

  test(
    'version four upgrade conservatively marks existing creating intent as attempted',
    () async {
      final oldPath = path.join(dir.path, 'v4.sqlite');
      var old = await databaseFactoryFfi.openDatabase(
        oldPath,
        options: OpenDatabaseOptions(
          version: 4,
          singleInstance: false,
          onCreate: (db, _) async {
            await SqliteSyncHistory.createHistorySchema(db);
            await SqliteSyncHistory.createRunLeaseSchema(db);
            await SqliteSyncHistory.createDownloadJournalSchema(db);
            await SqliteSyncHistory.createDownloadSourceSchema(db);
          },
        ),
      );
      await SqliteSyncHistory(old).save('pair', {
        'preserved': PreviousVersions(
          local: FileVersion(
            fingerprint: 'existing',
            modifiedAt: DateTime.utc(2025),
          ),
        ),
      });
      final oldJournal = SqliteDownloadJournal(old);
      await oldJournal.prepareRecoverable(prepared(), source());
      await oldJournal.advance(current: prepared(), nextPhase: 'creating');
      await old.close();
      old = await databaseFactoryFfi.openDatabase(
        oldPath,
        options: OpenDatabaseOptions(
          version: 5,
          singleInstance: false,
          onUpgrade: (db, from, to) =>
              SqliteSyncHistory.upgradeSchema(db, from, to),
        ),
      );
      final journal = SqliteDownloadJournal(old);
      final creating = (await journal.load('pair', 'folder/file.txt'))!;
      await expectLater(
        journal.claimCreation(creating),
        throwsA(isA<DatabaseException>()),
      );
      expect(
        (await journal.loadSource(creating))!.fingerprint,
        source().fingerprint,
      );
      expect(
        (await SqliteSyncHistory(
          old,
        ).load('pair'))['preserved']!.local!.fingerprint,
        'existing',
      );
      await old.close();
      old = await databaseFactoryFfi.openDatabase(
        oldPath,
        options: OpenDatabaseOptions(
          version: 6,
          singleInstance: false,
          onUpgrade: (db, from, to) =>
              SqliteSyncHistory.upgradeSchema(db, from, to),
        ),
      );
      final attempt = (await old.query('download_creation_attempts')).single;
      expect(attempt['operation_id'], creating.operationId);
      expect(attempt.keys, containsAll(['document_uri', 'device', 'inode']));
      expect(attempt.values.whereType<int>(), isEmpty);
      expect(attempt['document_uri'], isNull);
      await expectLater(
        SqliteDownloadJournal(old).claimCreation(creating),
        throwsA(isA<DatabaseException>()),
      );
      await old.close();
    },
  );

  test(
    'refuses duplicate intent, stale transitions and unsafe paths',
    () async {
      final journal = SqliteDownloadJournal(db);
      await journal.prepareRecoverable(prepared(), source());
      await expectLater(
        journal.prepare(prepared()),
        throwsA(isA<DatabaseException>()),
      );
      await journal.advance(current: prepared(), nextPhase: 'creating');
      await expectLater(
        journal.advance(current: prepared(), nextPhase: 'creating'),
        throwsStateError,
      );
      await expectLater(
        journal.advance(
          current: (await journal.load('pair', 'folder/file.txt'))!,
          nextPhase: 'published',
          documentId: 'uri',
        ),
        throwsFormatException,
      );
      await expectLater(
        journal.prepare(
          DownloadPublication(
            pairId: 'pair',
            path: '../file',
            operationId: 'c' * 32,
            stageKey: 'b' * 64,
            rootId: 'root',
            phase: 'prepared',
          ),
        ),
        throwsFormatException,
      );
    },
  );

  test('only one connection can create the same publication intent', () async {
    final other = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    try {
      final outcomes = await Future.wait([
        SqliteDownloadJournal(
          db,
        ).prepare(prepared()).then((_) => true, onError: (Object _) => false),
        SqliteDownloadJournal(
          other,
        ).prepare(prepared()).then((_) => true, onError: (Object _) => false),
      ]);
      expect(outcomes.where((success) => success), hasLength(1));
      expect(
        (await SqliteDownloadJournal(
          db,
        ).load('pair', 'folder/file.txt'))!.phase,
        'prepared',
      );
    } finally {
      await other.close();
    }
  });

  test(
    'pending operations remain discoverable by pair after reopening',
    () async {
      var journal = SqliteDownloadJournal(db);
      await journal.prepare(prepared());
      await journal.prepare(
        DownloadPublication(
          pairId: 'other',
          path: 'file.txt',
          operationId: 'c' * 32,
          stageKey: 'd' * 64,
          rootId: 'root',
          phase: 'prepared',
        ),
      );
      await db.close();
      db = await databaseFactoryFfi.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      journal = SqliteDownloadJournal(db);
      expect(
        (await journal.listPending('pair')).single.path,
        'folder/file.txt',
      );
      expect((await journal.listPending('other')).single.path, 'file.txt');
      expect(await journal.listPending('missing'), isEmpty);
      await expectLater(journal.listPending(''), throwsFormatException);
    },
  );

  test('history and publication intent are committed atomically', () async {
    final journal = SqliteDownloadJournal(db);
    await journal.prepareRecoverable(prepared(), source());
    await journal.advance(current: prepared(), nextPhase: 'creating');
    var current = (await journal.load('pair', 'folder/file.txt'))!;
    await journal.claimCreation(current);
    await journal.advance(
      current: current,
      nextPhase: 'created',
      documentId: 'temp',
    );
    current = (await journal.load('pair', 'folder/file.txt'))!;
    await journal.advance(current: current, nextPhase: 'publishing');
    current = (await journal.load('pair', 'folder/file.txt'))!;
    await journal.advance(
      current: current,
      nextPhase: 'published',
      documentId: 'final',
    );
    current = (await journal.load('pair', 'folder/file.txt'))!;
    final version = FileVersion(
      fingerprint: 'b' * 64,
      modifiedAt: DateTime.utc(2025),
    );
    await SqliteSyncHistory(
      db,
    ).save('pair', {'folder/file.txt': PreviousVersions(local: version)});
    await expectLater(
      journal.complete(current: current, local: version, remote: version),
      throwsA(isA<DatabaseException>()),
    );
    expect((await journal.load('pair', 'folder/file.txt'))!.phase, 'published');
    expect(
      await db.query(
        'download_creation_attempts',
        where: 'operation_id = ?',
        whereArgs: [current.operationId],
      ),
      hasLength(1),
    );
    expect(await journal.loadSource(current), isNotNull);
    expect(
      (await SqliteSyncHistory(db).load('pair'))['folder/file.txt']!.cloud,
      isNull,
    );
    await SqliteSyncHistory(db).save('pair', {});
    await journal.complete(current: current, local: version, remote: version);
    expect(await journal.load('pair', 'folder/file.txt'), isNull);
    expect(
      await db.query(
        'download_creation_attempts',
        where: 'operation_id = ?',
        whereArgs: [current.operationId],
      ),
      isEmpty,
    );
    expect(
      (await SqliteSyncHistory(
        db,
      ).load('pair'))['folder/file.txt']!.cloud!.fingerprint,
      'b' * 64,
    );
  });

  test('source identity and publication survive restart together', () async {
    var journal = SqliteDownloadJournal(db);
    await journal.prepareRecoverable(prepared(), source());
    await db.close();
    db = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    journal = SqliteDownloadJournal(db);
    final pending = (await journal.listPending('pair')).single;
    final restored = (await journal.loadSource(pending))!;
    expect(restored.sourceId, 'remote');
    expect(restored.accountId, 'account');
    expect(restored.sourceRoot, 'drive-root');
    expect(restored.modifiedAt, DateTime.utc(2025));
  });

  test(
    'legacy publication without source identity cannot be completed',
    () async {
      final journal = SqliteDownloadJournal(db);
      await journal.prepare(prepared());
      await expectLater(
        journal.advance(current: prepared(), nextPhase: 'creating'),
        throwsStateError,
      );
      await db.update(
        'download_publications',
        {'phase': 'published', 'document_id': 'final'},
        where: 'operation_id = ?',
        whereArgs: [prepared().operationId],
      );
      final pending = (await journal.load('pair', 'folder/file.txt'))!;
      final version = FileVersion(
        fingerprint: 'b' * 64,
        modifiedAt: DateTime.utc(2025),
      );
      await expectLater(
        journal.complete(current: pending, local: version, remote: version),
        throwsStateError,
      );
      expect(
        (await journal.load('pair', 'folder/file.txt'))!.phase,
        'published',
      );
      expect(await SqliteSyncHistory(db).load('pair'), isEmpty);
    },
  );

  test('source mismatch cannot create a recovery record', () async {
    final journal = SqliteDownloadJournal(db);
    final wrong = DownloadPublicationSource(
      accountId: 'other',
      sourceId: 'remote',
      sourceRoot: 'drive-root',
      sourceParent: 'drive-parent',
      fingerprint: 'b' * 64,
      size: 3,
      modifiedAt: DateTime.utc(2025),
    );
    await expectLater(
      journal.prepareRecoverable(prepared(), wrong),
      throwsFormatException,
    );
    expect(await journal.load('pair', 'folder/file.txt'), isNull);
  });

  test('failed source insert rolls back publication intent', () async {
    await db.execute(
      '''CREATE TRIGGER reject_download_source BEFORE INSERT ON download_publication_sources
      BEGIN SELECT RAISE(ABORT, 'simulated failure'); END''',
    );
    final journal = SqliteDownloadJournal(db);
    await expectLater(
      journal.prepareRecoverable(prepared(), source()),
      throwsA(isA<DatabaseException>()),
    );
    expect(await journal.load('pair', 'folder/file.txt'), isNull);
  });

  test(
    'version three upgrade preserves history and legacy pending intent',
    () async {
      final oldPath = path.join(dir.path, 'v3.sqlite');
      var old = await databaseFactoryFfi.openDatabase(
        oldPath,
        options: OpenDatabaseOptions(
          version: 3,
          singleInstance: false,
          onCreate: (db, _) async {
            await SqliteSyncHistory.createHistorySchema(db);
            await SqliteSyncHistory.createRunLeaseSchema(db);
            await SqliteSyncHistory.createDownloadJournalSchema(db);
          },
        ),
      );
      await SqliteSyncHistory(old).save('pair', {
        'existing': PreviousVersions(
          local: FileVersion(
            fingerprint: 'old',
            modifiedAt: DateTime.utc(2025),
          ),
        ),
      });
      await SqliteDownloadJournal(old).prepare(prepared());
      await old.close();
      old = await databaseFactoryFfi.openDatabase(
        oldPath,
        options: OpenDatabaseOptions(
          version: 4,
          singleInstance: false,
          onUpgrade: (db, from, to) =>
              SqliteSyncHistory.upgradeSchema(db, from, to),
        ),
      );
      final journal = SqliteDownloadJournal(old);
      final pending = (await journal.load('pair', 'folder/file.txt'))!;
      expect(await journal.loadSource(pending), isNull);
      expect(
        (await SqliteSyncHistory(
          old,
        ).load('pair'))['existing']!.local!.fingerprint,
        'old',
      );
      await old.close();
    },
  );

  test('version two upgrade preserves history and adds journal', () async {
    final oldPath = path.join(dir.path, 'old.sqlite');
    var old = await databaseFactoryFfi.openDatabase(
      oldPath,
      options: OpenDatabaseOptions(
        version: 2,
        singleInstance: false,
        onCreate: (db, _) async {
          await SqliteSyncHistory.createHistorySchema(db);
          await SqliteSyncHistory.createRunLeaseSchema(db);
        },
      ),
    );
    await SqliteSyncHistory(old).save('pair', {
      'file': PreviousVersions(
        local: FileVersion(fingerprint: 'hash', modifiedAt: DateTime.utc(2025)),
      ),
    });
    await old.close();
    old = await databaseFactoryFfi.openDatabase(
      oldPath,
      options: OpenDatabaseOptions(
        version: 3,
        singleInstance: false,
        onUpgrade: (db, from, to) =>
            SqliteSyncHistory.upgradeSchema(db, from, to),
      ),
    );
    expect(
      (await SqliteSyncHistory(old).load('pair'))['file']!.local!.fingerprint,
      'hash',
    );
    await SqliteDownloadJournal(old).prepare(prepared());
    expect(
      (await SqliteDownloadJournal(old).load('pair', 'folder/file.txt'))!.phase,
      'prepared',
    );
    await old.close();
  });
}

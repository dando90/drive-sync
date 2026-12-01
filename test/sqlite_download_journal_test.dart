import 'dart:io';

import 'package:drivesync/platform/sqlite_download_journal.dart';
import 'package:drivesync/platform/sqlite_sync_history.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  late Directory dir;
  late String dbPath;
  late Database db;
  DownloadPublication prepared() => DownloadPublication(
    pairId: 'pair',
    path: 'folder/file.txt',
    operationId: 'a' * 32,
    stageKey: 'b' * 64,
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

  test('intent and uncertain creation survive reopening', () async {
    var journal = SqliteDownloadJournal(db);
    await journal.prepare(prepared());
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
    'refuses duplicate intent, stale transitions and unsafe paths',
    () async {
      final journal = SqliteDownloadJournal(db);
      await journal.prepare(prepared());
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
    await journal.prepare(prepared());
    await journal.advance(current: prepared(), nextPhase: 'creating');
    var current = (await journal.load('pair', 'folder/file.txt'))!;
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
      fingerprint: 'hash',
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
      (await SqliteSyncHistory(db).load('pair'))['folder/file.txt']!.cloud,
      isNull,
    );
    await SqliteSyncHistory(db).save('pair', {});
    await journal.complete(current: current, local: version, remote: version);
    expect(await journal.load('pair', 'folder/file.txt'), isNull);
    expect(
      (await SqliteSyncHistory(
        db,
      ).load('pair'))['folder/file.txt']!.cloud!.fingerprint,
      'hash',
    );
  });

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

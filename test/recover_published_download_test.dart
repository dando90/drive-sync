import 'package:drivesync/platform/private_download_stage.dart';
import 'package:drivesync/platform/sqlite_download_journal.dart';
import 'package:drivesync/platform/sqlite_sync_history.dart';
import 'package:drivesync/platform/sqlite_download_recovery.dart';
import 'package:drivesync/sync/recover_published_download.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'new_file_upload_test.dart' show MemoryGuard;

void main() {
  sqfliteFfiInit();
  late Database db;
  late SqliteDownloadJournal journal;
  late DownloadPublication pending;
  late MemoryGuard guard;
  late FileVersion version;
  var permitted = true;
  var localCalls = 0;
  var remoteCalls = 0;
  var mutateLocal = false;
  var dropNetwork = false;
  var changeJournal = false;
  var localId = 'local-id';
  var remoteId = 'remote';
  var currentAccount = 'account';
  var changeAccount = false;

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await SqliteSyncHistory.createSchema(db);
    journal = SqliteDownloadJournal(db);
    version = FileVersion(
      fingerprint: 'a' * 64,
      modifiedAt: DateTime.utc(2025),
    );
    pending = DownloadPublication(
      pairId: 'pair',
      path: 'file.txt',
      operationId: 'b' * 32,
      stageKey: DownloadStageIdentity(
        pairId: 'pair',
        accountId: 'account',
        remoteId: 'remote',
        fingerprint: 'a' * 64,
        size: 3,
        destinationRoot: 'local-root',
        destinationPath: 'file.txt',
      ).key,
      rootId: 'local-root',
      phase: 'prepared',
    );
    await journal.prepareRecoverable(
      pending,
      DownloadPublicationSource(
        accountId: 'account',
        sourceId: 'remote',
        sourceRoot: 'remote-root',
        sourceParent: 'remote-parent',
        fingerprint: 'a' * 64,
        size: 3,
        modifiedAt: DateTime.utc(2025),
      ),
    );
    await journal.advance(current: pending, nextPhase: 'creating');
    pending = (await journal.load('pair', 'file.txt'))!;
    await journal.advance(
      current: pending,
      nextPhase: 'created',
      documentId: 'temp',
    );
    pending = (await journal.load('pair', 'file.txt'))!;
    await journal.advance(current: pending, nextPhase: 'publishing');
    pending = (await journal.load('pair', 'file.txt'))!;
    await journal.advance(
      current: pending,
      nextPhase: 'published',
      documentId: 'local-id',
    );
    pending = (await journal.load('pair', 'file.txt'))!;
    guard = MemoryGuard();
    permitted = true;
    localCalls = 0;
    remoteCalls = 0;
    mutateLocal = false;
    dropNetwork = false;
    changeJournal = false;
    localId = 'local-id';
    remoteId = 'remote';
    currentAccount = 'account';
    changeAccount = false;
  });
  tearDown(() async => db.close());

  Future<void> run({String account = 'account'}) =>
      SqliteDownloadRecovery(journal: journal, guard: guard).run(
        pairId: 'pair',
        path: 'file.txt',
        currentAccountId: () => account == 'account' ? currentAccount : account,
        permitted: () => permitted,
        inspectLocal: (r) async {
          expect(r.localRoot, 'local-root');
          expect(r.path, 'file.txt');
          localCalls++;
          return RecoveredFile(
            id: localId,
            size: 3,
            version: mutateLocal && localCalls > 1
                ? FileVersion(
                    fingerprint: 'a' * 64,
                    modifiedAt: DateTime.utc(2026),
                  )
                : version,
          );
        },
        inspectRemote: (r) async {
          expect(r.remoteRoot, 'remote-root');
          expect(r.remoteParent, 'remote-parent');
          remoteCalls++;
          if (changeAccount) currentAccount = 'other';
          if (dropNetwork) permitted = false;
          if (changeJournal && remoteCalls == 2) {
            await db.update(
              'download_publications',
              {'document_id': 'other-id'},
              where: 'operation_id = ?',
              whereArgs: [pending.operationId],
            );
          }
          return RecoveredFile(id: remoteId, size: 3, version: version);
        },
      );

  test('reconciles an already published file transactionally', () async {
    await run();
    expect(await journal.load('pair', 'file.txt'), isNull);
    expect(
      (await SqliteSyncHistory(
        db,
      ).load('pair'))['file.txt']!.local!.fingerprint,
      'a' * 64,
    );
    expect(localCalls, 2);
    expect(remoteCalls, 2);
  });
  test('remote identity mismatch keeps recovery intent', () async {
    remoteId = 'other';
    await expectLater(run(), throwsStateError);
    expect((await journal.load('pair', 'file.txt'))!.phase, 'published');
    expect(await SqliteSyncHistory(db).load('pair'), isEmpty);
  });
  test(
    'account change during recovery keeps intent and history intact',
    () async {
      changeAccount = true;
      await expectLater(run(), throwsStateError);
      expect((await journal.load('pair', 'file.txt'))!.phase, 'published');
      expect(await SqliteSyncHistory(db).load('pair'), isEmpty);
    },
  );
  test('local change during recovery keeps intent', () async {
    mutateLocal = true;
    await expectLater(run(), throwsStateError);
    expect(await journal.load('pair', 'file.txt'), isNotNull);
  });
  test('unexpected local identity never advances history', () async {
    localId = 'other';
    await expectLater(run(), throwsStateError);
    expect(await journal.load('pair', 'file.txt'), isNotNull);
    expect(await SqliteSyncHistory(db).load('pair'), isEmpty);
  });
  test('network loss during verification retains intent', () async {
    dropNetwork = true;
    await expectLater(run(), throwsStateError);
    expect(await journal.load('pair', 'file.txt'), isNotNull);
    expect(await SqliteSyncHistory(db).load('pair'), isEmpty);
  });
  test('changed journal prevents committing stale verification', () async {
    changeJournal = true;
    await expectLater(run(), throwsStateError);
    expect((await journal.load('pair', 'file.txt'))!.documentId, 'other-id');
    expect(await SqliteSyncHistory(db).load('pair'), isEmpty);
  });
  test('wrong account and denied network never inspect or commit', () async {
    await expectLater(run(account: 'other'), throwsStateError);
    permitted = false;
    await expectLater(run(), throwsStateError);
    expect(localCalls, 0);
    expect(remoteCalls, 0);
    expect(await journal.load('pair', 'file.txt'), isNotNull);
  });
}

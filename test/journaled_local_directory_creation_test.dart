import 'package:drivesync/platform/journaled_local_directory_creation.dart';
import 'package:drivesync/platform/sqlite_download_journal.dart';
import 'package:drivesync/platform/sqlite_local_directory_journal.dart';
import 'package:drivesync/platform/sqlite_sync_history.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'new_file_upload_test.dart' show MemoryGuard;

class PermissionChangingJournal extends SqliteLocalDirectoryJournal {
  PermissionChangingJournal(super.database, this.onBegin);
  final void Function() onBegin;
  @override
  Future<void> begin(LocalDirectoryCreation value) async {
    await super.begin(value);
    onBegin();
  }
}

void main() {
  sqfliteFfiInit();
  late Database db;
  late SqliteLocalDirectoryJournal journal;
  late MemoryGuard guard;
  late LocalDirectoryCreation intent;
  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await SqliteSyncHistory.createSchema(db);
    journal = SqliteLocalDirectoryJournal(db);
    guard = MemoryGuard();
    intent = LocalDirectoryCreation(
      pairId: 'pair',
      path: 'a/b',
      rootId: 'root',
      operationId: 'a' * 32,
      phase: 'creating',
    );
  });
  tearDown(() async => db.close());

  test('verifies source and destination and completes the journal', () async {
    String? folder;
    var checks = 0;
    var creates = 0;
    final operation = JournaledLocalDirectoryCreation(
      guard: guard,
      journal: journal,
      inspect: (_, __) async => folder,
      create: (_, entry) async {
        expect(guard.held, isTrue);
        await journal.claim(entry);
        creates++;
        return folder = 'document-id';
      },
    );
    await operation.run(
      intent: intent,
      permitted: () => true,
      verifySource: () async {
        checks++;
      },
    );
    expect(creates, 1);
    expect(checks, 2);
    expect(await journal.listPending('pair'), isEmpty);
    expect(guard.held, isFalse);
    await operation.run(
      intent: intent,
      permitted: () => true,
      verifySource: () async {
        checks++;
      },
    );
    expect(creates, 1);
  });

  test('lost creation response keeps the record and prevents retry', () async {
    var creates = 0;
    final operation = JournaledLocalDirectoryCreation(
      guard: guard,
      journal: journal,
      inspect: (_, __) async => null,
      create: (_, entry) async {
        creates++;
        await journal.claim(entry);
        throw StateError('response lost');
      },
    );
    Future<void> run() => operation.run(
      intent: intent,
      permitted: () => true,
      verifySource: () async {},
    );
    await expectLater(run(), throwsStateError);
    expect((await journal.listPending('pair')).single.phase, 'creating');
    await expectLater(run(), throwsStateError);
    expect(creates, 1);
    expect(guard.held, isFalse);
  });

  test(
    'permission loss before dispatch removes the undispatched intent',
    () async {
      var allowed = true;
      final changing = PermissionChangingJournal(db, () => allowed = false);
      final operation = JournaledLocalDirectoryCreation(
        guard: guard,
        journal: changing,
        inspect: (_, __) async => null,
        create: (_, __) async => throw StateError('must not create'),
      );
      await expectLater(
        operation.run(
          intent: intent,
          permitted: () => allowed,
          verifySource: () async {},
        ),
        throwsStateError,
      );
      expect(await journal.listPending('pair'), isEmpty);
      expect(guard.held, isFalse);
    },
  );

  test('pending file downloads prevent directory creation', () async {
    await SqliteDownloadJournal(db).prepare(
      DownloadPublication(
        pairId: 'pair',
        path: 'file.txt',
        operationId: 'b' * 32,
        stageKey: 'c' * 64,
        rootId: 'root',
        phase: 'prepared',
      ),
    );
    var inspected = false;
    final operation = JournaledLocalDirectoryCreation(
      guard: guard,
      journal: journal,
      inspect: (_, __) async {
        inspected = true;
        return null;
      },
      create: (_, __) async => throw StateError('must not create'),
    );
    await expectLater(
      operation.run(
        intent: intent,
        permitted: () => true,
        verifySource: () async {},
      ),
      throwsStateError,
    );
    expect(inspected, isFalse);
    expect(await journal.listPending('pair'), isEmpty);
    expect(guard.held, isFalse);
  });

  test(
    'a changed destination after creation remains pending for review',
    () async {
      var inspections = 0;
      final operation = JournaledLocalDirectoryCreation(
        guard: guard,
        journal: journal,
        inspect: (_, __) async => inspections++ == 0 ? null : 'different-id',
        create: (_, entry) async {
          await journal.claim(entry);
          return 'expected-id';
        },
      );
      await expectLater(
        operation.run(
          intent: intent,
          permitted: () => true,
          verifySource: () async {},
        ),
        throwsStateError,
      );
      expect((await journal.listPending('pair')).single.phase, 'creating');
      expect(guard.held, isFalse);
    },
  );
}

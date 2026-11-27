import 'dart:io';

import 'package:drivesync/platform/sqlite_sync_history.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  late Database db;
  late SqliteSyncHistory history;
  final original = FileVersion(
    fingerprint: 'abc',
    modifiedAt: DateTime.utc(2025, 1, 2, 3, 4, 5, 678, 901),
  );
  final newer = FileVersion(fingerprint: 'def', modifiedAt: DateTime.utc(2026));

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await SqliteSyncHistory.createSchema(db);
    history = SqliteSyncHistory(db);
  });
  tearDown(() => db.close());

  test(
    'stores versions independently per pair with exact timestamps',
    () async {
      await history.save('pair-a', {
        'dir/file': PreviousVersions(local: original, cloud: newer),
      });
      await history.save('pair-b', {
        'different': PreviousVersions(local: newer),
      });
      final result = await history.load('pair-a');
      expect(result.keys, ['dir/file']);
      expect(result['dir/file']!.local!.fingerprint, 'abc');
      expect(result['dir/file']!.local!.modifiedAt, original.modifiedAt);
      expect((await history.load('pair-b')).keys, ['different']);
    },
  );

  test('rolls back the complete baseline when an insertion fails', () async {
    await history.save('pair', {'old': PreviousVersions(local: original)});
    await db.execute(
      "CREATE TRIGGER reject_bad BEFORE INSERT ON sync_history WHEN NEW.path = 'bad' BEGIN SELECT RAISE(ABORT, 'rejected'); END",
    );
    await expectLater(
      history.save('pair', {
        'new': PreviousVersions(local: newer),
        'bad': PreviousVersions(local: newer),
      }),
      throwsA(isA<DatabaseException>()),
    );
    final result = await history.load('pair');
    expect(result.keys, ['old']);
    expect(result['old']!.local!.fingerprint, 'abc');
  });

  test(
    'rejects corrupt rows rather than returning an empty baseline',
    () async {
      await db.insert('sync_history', {
        'pair_id': 'pair',
        'path': 'file',
        'local_hash': '',
        'local_modified': 1,
      });
      await expectLater(history.load('pair'), throwsFormatException);
    },
  );

  test('rejects invalid paths before changing the baseline', () async {
    await history.save('pair', {'old': PreviousVersions(local: original)});
    await expectLater(
      history.save('pair', {'../unsafe': PreviousVersions(local: newer)}),
      throwsFormatException,
    );
    expect((await history.load('pair')).keys, ['old']);
  });

  test('committed history survives closing and reopening a database', () async {
    final dir = await Directory.systemTemp.createTemp('drivesync-history-');
    final dbPath = path.join(dir.path, 'history.sqlite');
    try {
      var diskDb = await databaseFactoryFfi.openDatabase(dbPath);
      await SqliteSyncHistory.createSchema(diskDb);
      await SqliteSyncHistory(
        diskDb,
      ).save('pair', {'file': PreviousVersions(local: original)});
      await diskDb.close();
      diskDb = await databaseFactoryFfi.openDatabase(dbPath);
      expect(
        (await SqliteSyncHistory(
          diskDb,
        ).load('pair'))['file']!.local!.fingerprint,
        'abc',
      );
      await diskDb.close();
    } finally {
      await dir.delete(recursive: true);
    }
  });
}

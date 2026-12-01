import 'dart:io';

import 'package:drivesync/platform/sqlite_run_guard.dart';
import 'package:drivesync/platform/sqlite_sync_history.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:drivesync/sync/run_guard.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  late Directory directory;
  late String dbPath;
  late Database first;
  late Database second;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('drivesync-lock-');
    dbPath = path.join(directory.path, 'history.sqlite');
    first = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    await SqliteSyncHistory.createSchema(first);
    second = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
  });
  tearDown(() async {
    await first.close();
    await second.close();
    await directory.delete(recursive: true);
  });

  test(
    'only one concurrent run can acquire a pair across connections',
    () async {
      final one = SqliteRunGuard(first);
      final two = SqliteRunGuard(second);
      final leases = await Future.wait([
        one.tryAcquire('pair'),
        two.tryAcquire('pair'),
      ]);
      expect(leases.where((lease) => lease != null), hasLength(1));
      await leases.whereType<SyncRunLease>().single.release();
      final next = await two.tryAcquire('pair');
      expect(next, isNotNull);
      await next!.release();
    },
  );

  test('different pairs are serialized and release is idempotent', () async {
    final guard = SqliteRunGuard(first);
    final one = await guard.tryAcquire('one');
    expect(one, isNotNull);
    expect(await guard.tryAcquire('two'), isNull);
    await one!.release();
    await one.release();
    final two = await guard.tryAcquire('two');
    expect(two, isNotNull);
    await two!.release();
  });

  test('unreleased lease survives reopening and remains blocked', () async {
    final lease = await SqliteRunGuard(first).tryAcquire('pair');
    expect(lease, isNotNull);
    await first.close();
    first = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    expect(await SqliteRunGuard(first).tryAcquire('pair'), isNull);
  });

  test('version-one history survives creation of the lease table', () async {
    final oldPath = path.join(directory.path, 'old.sqlite');
    var oldDb = await databaseFactoryFfi.openDatabase(
      oldPath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) => SqliteSyncHistory.createHistorySchema(db),
        singleInstance: false,
      ),
    );
    final version = FileVersion(
      fingerprint: 'abc',
      modifiedAt: DateTime.utc(2025),
    );
    await SqliteSyncHistory(
      oldDb,
    ).save('pair', {'file': PreviousVersions(local: version)});
    await oldDb.close();
    oldDb = await databaseFactoryFfi.openDatabase(
      oldPath,
      options: OpenDatabaseOptions(
        version: 2,
        onUpgrade: (db, oldVersion, newVersion) =>
            SqliteSyncHistory.upgradeSchema(db, oldVersion, newVersion),
        singleInstance: false,
      ),
    );
    expect(
      (await SqliteSyncHistory(oldDb).load('pair'))['file']!.local!.fingerprint,
      'abc',
    );
    final lease = await SqliteRunGuard(oldDb).tryAcquire('pair');
    expect(lease, isNotNull);
    await lease!.release();
    await oldDb.close();
  });
}

import 'package:drivesync/platform/android_directory_target_inspector.dart';
import 'package:drivesync/platform/android_experimental_directory_creation.dart';
import 'package:drivesync/platform/android_experimental_journal_directory_create.dart';
import 'package:drivesync/platform/android_foreground_guard.dart';
import 'package:drivesync/platform/sqlite_local_directory_journal.dart';
import 'package:drivesync/platform/sqlite_sync_history.dart';
import 'package:drivesync/sync/run_guard.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  const channel = MethodChannel('test/dir-coordinator');
  const guardChannel = MethodChannel('test/dir-coordinator-guard');
  const root =
      'content://com.android.externalstorage.documents/tree/primary%3Atest';
  const uri =
      'content://com.android.externalstorage.documents/document/primary%3Atest%2Ffolder';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(guardChannel, null);
  });

  test('inspector rejects files and identities from other providers', () async {
    final inspector = AndroidDirectoryTargetInspector(channel: channel);
    var entry = <String, Object?>{
      'parentUri': root,
      'name': 'folder',
      'exists': false,
    };
    messenger.setMockMethodCallHandler(channel, (_) async => entry);
    expect(await inspector.inspect(root, 'folder'), isNull);
    entry = {
      'parentUri': root,
      'name': 'folder',
      'exists': true,
      'isDirectory': false,
      'documentUri': uri,
    };
    await expectLater(inspector.inspect(root, 'folder'), throwsStateError);
    entry = {
      'parentUri': root,
      'name': 'folder',
      'exists': true,
      'isDirectory': true,
      'documentUri': 'content://other/document/folder',
    };
    await expectLater(inspector.inspect(root, 'folder'), throwsStateError);
    await expectLater(
      inspector.inspect(root, '../folder'),
      throwsFormatException,
    );
  });

  for (final lostResponse in [false, true]) {
    for (final scoped in [false, true]) {
      test(
        'coordinates Android bridge with SQLite; lost response: $lostResponse; scoped: $scoped',
        () async {
          final db = await databaseFactoryFfi.openDatabase(
            inMemoryDatabasePath,
          );
          addTearDown(db.close);
          await SqliteSyncHistory.createSchema(db);
          final journal = SqliteLocalDirectoryJournal(db);
          final intent = LocalDirectoryCreation(
            pairId: 'pair',
            path: 'folder',
            rootId: root,
            operationId: 'a' * 32,
            phase: 'creating',
          );
          var acquired = 0;
          var released = 0;
          messenger.setMockMethodCallHandler(guardChannel, (call) async {
            if (call.method == 'acquire') {
              acquired++;
              return 'token';
            }
            released++;
            return true;
          });
          var exists = false;
          var calls = 0;
          messenger.setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'inspectDownloadTarget') {
              return {
                'parentUri': root,
                'name': 'folder',
                'exists': exists,
                if (exists) ...{'isDirectory': true, 'documentUri': uri},
              };
            }
            if (call.method == 'experimentalJournalDirectoryCreate') {
              calls++;
              await journal.claim(intent);
              exists = true;
              if (lostResponse) throw PlatformException(code: 'response_lost');
              return {'rootUri': root, 'path': 'folder', 'uri': uri};
            }
            throw StateError('unexpected method');
          });
          final guard = AndroidForegroundGuard(
            channel: guardChannel,
            experimentalDirectoryCreate:
                AndroidExperimentalJournalDirectoryCreate(channel: channel),
          );
          final owner = scoped ? await guard.tryAcquire('pair') : null;
          final scope = owner == null
              ? null
              : ScopedRunGuard(pairId: 'pair', owner: owner);
          final operation = AndroidExperimentalDirectoryCreation(
            guard: scope ?? guard,
            journal: journal,
            inspector: AndroidDirectoryTargetInspector(channel: channel),
          );
          Future<void> run() => operation.run(
            intent: intent,
            permitted: () => true,
            verifySource: () async {},
          );
          if (lostResponse) {
            await expectLater(run(), throwsA(isA<PlatformException>()));
            expect(
              (await journal.listPending('pair')).single.phase,
              'creating',
            );
            await expectLater(run(), throwsStateError);
          } else {
            await run();
            expect(await journal.listPending('pair'), isEmpty);
          }
          expect(calls, 1);
          expect(acquired, lostResponse && !scoped ? 2 : 1);
          if (scope != null) {
            expect(released, 0);
            await scope.close();
            await owner!.release();
          }
          expect(released, acquired);
        },
      );
    }
  }
}

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drivesync/drive/drive_download.dart';
import 'package:drivesync/platform/android_experimental_download_destination.dart';
import 'package:drivesync/platform/android_download_target.dart';
import 'package:drivesync/platform/android_experimental_journal_append.dart';
import 'package:drivesync/platform/android_experimental_journal_create.dart';
import 'package:drivesync/platform/android_foreground_guard.dart';
import 'package:drivesync/platform/android_tree_scanner.dart';
import 'package:drivesync/platform/journaled_new_file_download.dart';
import 'package:drivesync/platform/private_download_stage.dart';
import 'package:drivesync/platform/sqlite_download_journal.dart';
import 'package:drivesync/platform/sqlite_sync_history.dart';
import 'package:drivesync/sync/run_guard.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  const guardChannel = MethodChannel('test/download-destination-guard');
  const foldersChannel = MethodChannel('test/download-destination-folders');
  const root =
      'content://com.android.externalstorage.documents/tree/primary%3Atest';
  const uri =
      'content://com.android.externalstorage.documents/document/primary%3Atest%2Ffile';
  final emptyHash = sha256.convert([]).toString();
  final hash = sha256.convert([1, 2, 3]).toString();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test(
    'connects the journal, native creation, append and final inspection',
    () async {
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await SqliteSyncHistory.createSchema(db);
      addTearDown(() async {
        messenger.setMockMethodCallHandler(guardChannel, null);
        messenger.setMockMethodCallHandler(foldersChannel, null);
        await db.close();
      });
      final journal = SqliteDownloadJournal(db);
      final intent = DownloadPublication(
        pairId: 'pair',
        path: 'file',
        operationId: 'a' * 32,
        stageKey: DownloadStageIdentity(
          pairId: 'pair',
          accountId: 'account',
          remoteId: 'remote',
          fingerprint: hash,
          size: 3,
          destinationRoot: root,
          destinationPath: 'file',
        ).key,
        rootId: root,
        phase: 'prepared',
      );
      await journal.prepareRecoverable(
        intent,
        DownloadPublicationSource(
          accountId: 'account',
          sourceId: 'remote',
          sourceRoot: 'root',
          sourceParent: 'parent',
          fingerprint: hash,
          size: 3,
          modifiedAt: DateTime.utc(2025),
        ),
      );
      messenger.setMockMethodCallHandler(
        guardChannel,
        (call) async => call.method == 'acquire' ? 'token' : true,
      );
      var size = -1;
      var appendCalls = 0;
      messenger.setMockMethodCallHandler(foldersChannel, (call) async {
        if (call.method == 'inspectDownloadTarget') {
          return {'parentUri': root, 'name': 'file', 'exists': size >= 0};
        }
        if (call.method == 'inspectRelativeFile') {
          return size < 0
              ? []
              : [
                  {
                    'path': 'file',
                    'type': 'file',
                    'uri': uri,
                    'size': size,
                    'sha256': size == 0 ? emptyHash : hash,
                    'modifiedMillis': 123,
                  },
                ];
        }
        if (call.method == 'experimentalJournalCreate') {
          size = 0;
          return {
            'rootUri': root,
            'path': 'file',
            'type': 'file',
            'uri': uri,
            'size': 0,
            'sha256': emptyHash,
            'modifiedMillis': 123,
          };
        }
        if (call.method == 'experimentalJournalAppend') {
          appendCalls++;
          expect(call.arguments['offset'], size);
          size = 3;
          return 3;
        }
        throw StateError('Unexpected method: ${call.method}');
      });
      final lease = (await AndroidForegroundGuard(
        channel: guardChannel,
        experimentalCreate: AndroidExperimentalJournalCreate(
          channel: foldersChannel,
        ),
        experimentalAppend: AndroidExperimentalJournalAppend(
          channel: foldersChannel,
        ),
      ).tryAcquire('pair'))!;
      var permitted = true;
      final destination = AndroidExperimentalDownloadDestination(
        pairId: 'pair',
        lease: lease,
        journal: journal,
        scanner: AndroidTreeScanner(channel: foldersChannel),
        targetInspector: AndroidDownloadTargetInspector(
          channel: foldersChannel,
        ),
        permitted: () => permitted,
      );
      expect(await destination.inspect(root, 'file'), isNull);
      await expectLater(destination.create(intent), throwsStateError);
      await journal.advance(current: intent, nextPhase: 'creating');
      final creating = (await journal.load('pair', 'file'))!;
      final created = await destination.create(creating);
      expect(created.id, uri);
      await journal.advance(
        current: creating,
        nextPhase: 'created',
        documentId: uri,
      );
      final pending = (await journal.load('pair', 'file'))!;
      permitted = false;
      await expectLater(destination.append(pending), throwsStateError);
      expect(appendCalls, 0);
      permitted = true;
      final completed = await destination.append(pending);
      expect(completed.version.fingerprint, hash);
      expect(completed.size, 3);
      expect(appendCalls, 1);
      await lease.release();
    },
  );

  test(
    'experimental coordinator downloads and records through Android bridge',
    () async {
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      await SqliteSyncHistory.createSchema(db);
      final directory = await Directory.systemTemp.createTemp(
        'android-download-',
      );
      addTearDown(() async {
        messenger.setMockMethodCallHandler(guardChannel, null);
        messenger.setMockMethodCallHandler(foldersChannel, null);
        await db.close();
        await directory.delete(recursive: true);
      });
      final identity = DownloadStageIdentity(
        pairId: 'pair',
        accountId: 'account',
        remoteId: 'remote',
        fingerprint: hash,
        size: 3,
        destinationRoot: root,
        destinationPath: 'file',
      );
      final intent = DownloadPublication(
        pairId: 'pair',
        path: 'file',
        operationId: 'c' * 32,
        stageKey: identity.key,
        rootId: root,
        phase: 'prepared',
      );
      final source = DownloadPublicationSource(
        accountId: 'account',
        sourceId: 'remote',
        sourceRoot: 'drive',
        sourceParent: 'drive',
        fingerprint: hash,
        size: 3,
        modifiedAt: DateTime.utc(2025),
      );
      final journal = SqliteDownloadJournal(db);
      var fileSize = -1;
      var creates = 0;
      var appendCalls = 0;
      messenger.setMockMethodCallHandler(
        guardChannel,
        (call) async => call.method == 'acquire' ? 'token' : true,
      );
      messenger.setMockMethodCallHandler(foldersChannel, (call) async {
        switch (call.method) {
          case 'inspectDownloadTarget':
            return {'parentUri': root, 'name': 'file', 'exists': fileSize >= 0};
          case 'inspectRelativeFile':
            return fileSize < 0
                ? []
                : [
                    {
                      'path': 'file',
                      'type': 'file',
                      'uri': uri,
                      'size': fileSize,
                      'sha256': fileSize == 0 ? emptyHash : hash,
                      'modifiedMillis': 123,
                    },
                  ];
          case 'experimentalJournalCreate':
            creates++;
            fileSize = 0;
            return {
              'rootUri': root,
              'path': 'file',
              'type': 'file',
              'uri': uri,
              'size': 0,
              'sha256': emptyHash,
              'modifiedMillis': 123,
            };
          case 'experimentalJournalAppend':
            fileSize = 3;
            if (appendCalls++ == 0) {
              throw PlatformException(code: 'response_lost');
            }
            return 3;
        }
        throw StateError('unexpected');
      });
      final guard = AndroidForegroundGuard(
        channel: guardChannel,
        experimentalCreate: AndroidExperimentalJournalCreate(
          channel: foldersChannel,
        ),
        experimentalAppend: AndroidExperimentalJournalAppend(
          channel: foldersChannel,
        ),
      );
      final buffer = PrivateDownloadStage(
        directory: directory,
        identity: identity,
      );
      final owner = (await guard.tryAcquire('pair'))!;
      final scope = ScopedRunGuard(pairId: 'pair', owner: owner);
      final operation = JournaledNewFileDownload.experimental(
        guard: scope,
        journal: journal,
        downloader: DriveDownload(
          client: MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
          headers: () async => {},
        ),
        destinationForLease: (lease) => AndroidExperimentalDownloadDestination(
          pairId: 'pair',
          lease: lease,
          journal: journal,
          scanner: AndroidTreeScanner(channel: foldersChannel),
          targetInspector: AndroidDownloadTargetInspector(
            channel: foldersChannel,
          ),
          permitted: () => true,
        ),
      );
      Future<void> run() => operation.run(
        intent: intent,
        source: source,
        currentAccountId: () => 'account',
        buffer: buffer,
        permitted: () => true,
        verifyRemote: () async {},
      );
      await expectLater(run(), throwsA(isA<PlatformException>()));
      expect((await journal.load('pair', 'file'))!.phase, 'created');
      expect(await SqliteSyncHistory(db).load('pair'), isEmpty);
      await run();
      expect(creates, 1);
      expect(appendCalls, 2);
      expect(fileSize, 3);
      expect(await journal.load('pair', 'file'), isNull);
      expect(
        (await SqliteSyncHistory(db).load('pair'))['file']!.local!.fingerprint,
        hash,
      );
      await scope.close();
      await owner.release();
    },
  );
}

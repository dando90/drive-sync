import 'dart:convert';
import 'dart:io';

import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/drive/background_new_files.dart';
import 'package:drivesync/platform/android_download_target.dart';
import 'package:drivesync/platform/android_experimental_download.dart';
import 'package:drivesync/platform/android_experimental_journal_append.dart';
import 'package:drivesync/platform/android_experimental_journal_create.dart';
import 'package:drivesync/platform/android_foreground_guard.dart';
import 'package:drivesync/platform/android_tree_scanner.dart';
import 'package:drivesync/platform/sqlite_download_journal.dart';
import 'package:drivesync/platform/sqlite_sync_history.dart';
import 'package:drivesync/ports/local_folders.dart';
import 'package:drivesync/sync/run_guard.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:drivesync/sync/storage.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'new_file_upload_service_test.dart' show TestAuth;
import 'new_file_upload_test.dart' show MemoryVault, digest;

class DynamicFolders extends Fake implements LocalFolders {
  DynamicFolders(this.size);
  final int Function() size;
  @override
  Future<LocalSnapshot> scan(String treeUri) async => LocalSnapshot(
    files: [
      if (size() == 3)
        StoredFile(
          path: 'file.txt',
          version: FileVersion(
            fingerprint: digest,
            modifiedAt: DateTime.fromMillisecondsSinceEpoch(123, isUtc: true),
          ),
        ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  for (final lostResponse in [false, true]) {
    test(
      'background batch uses journaled Android download; response lost: $lostResponse',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'background-download-',
        );
        const folders = MethodChannel('test/background-journal-folders');
        const guardChannel = MethodChannel('test/background-journal-guard');
        const root =
            'content://com.android.externalstorage.documents/tree/primary%3Atest';
        const file =
            'content://com.android.externalstorage.documents/document/primary%3Atest%2Ffile.txt';
        const emptyHash =
            'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        addTearDown(() async {
          messenger.setMockMethodCallHandler(folders, null);
          messenger.setMockMethodCallHandler(guardChannel, null);
          await dir.delete(recursive: true);
        });
        Future<SqliteSyncHistory> openHistory() async => SqliteSyncHistory(
          await databaseFactoryFfi.openDatabase(
            '${dir.path}/history.sqlite',
            options: OpenDatabaseOptions(
              singleInstance: false,
              version: 10,
              onCreate: (db, _) => SqliteSyncHistory.createSchema(db),
            ),
          ),
        );
        var fileSize = -1;
        var creates = 0;
        var failAppend = lostResponse;
        messenger.setMockMethodCallHandler(
          guardChannel,
          (call) async => call.method == 'acquire' ? 'token' : true,
        );
        messenger.setMockMethodCallHandler(folders, (call) async {
          switch (call.method) {
            case 'inspectDownloadTarget':
              return {
                'parentUri': root,
                'name': 'file.txt',
                'exists': fileSize >= 0,
              };
            case 'inspectRelativeFile':
              return fileSize < 0
                  ? []
                  : [
                      {
                        'path': 'file.txt',
                        'uri': file,
                        'size': fileSize,
                        'sha256': fileSize == 0 ? emptyHash : digest,
                        'modifiedMillis': 123,
                      },
                    ];
            case 'experimentalJournalCreate':
              creates++;
              fileSize = 0;
              return {
                'rootUri': root,
                'path': 'file.txt',
                'type': 'file',
                'uri': file,
                'size': 0,
                'sha256': emptyHash,
                'modifiedMillis': 123,
              };
            case 'experimentalJournalAppend':
              fileSize = 3;
              if (failAppend) {
                failAppend = false;
                throw PlatformException(code: 'response_lost');
              }
              return 3;
          }
          throw StateError('unexpected method');
        });
        final metadata = {
          'id': 'file-id',
          'name': 'file.txt',
          'mimeType': 'text/plain',
          'parents': ['parent'],
          'size': '3',
          'modifiedTime': '2025-01-01T00:00:00Z',
          'sha256Checksum': digest,
          'trashed': false,
        };
        final client = MockClient((request) async {
          if (request.url.queryParameters['alt'] == 'media') {
            return http.Response.bytes([97, 98, 99], 200);
          }
          if (request.url.path == '/drive/v3/files/parent') {
            return http.Response(
              jsonEncode({
                'id': 'parent',
                'mimeType': 'application/vnd.google-apps.folder',
                'trashed': false,
              }),
              200,
            );
          }
          if (request.url.path == '/drive/v3/files/file-id') {
            return http.Response(jsonEncode(metadata), 200);
          }
          if (request.url.path == '/drive/v3/files') {
            return http.Response(
              jsonEncode({
                'files': [metadata],
              }),
              200,
            );
          }
          throw StateError('unexpected Drive request');
        });
        final guard = AndroidForegroundGuard(
          channel: guardChannel,
          experimentalCreate: AndroidExperimentalJournalCreate(
            channel: folders,
          ),
          experimentalAppend: AndroidExperimentalJournalAppend(
            channel: folders,
          ),
        );
        final owner = (await guard.tryAcquire('pair'))!;
        final scoped = ScopedRunGuard(pairId: 'pair', owner: owner);
        final history = await openHistory();
        final downloader = AndroidExperimentalDownload(
          guard: scoped,
          openDirectory: () async => dir,
          openHistory: openHistory,
          scanner: AndroidTreeScanner(channel: folders),
          targetInspector: AndroidDownloadTargetInspector(channel: folders),
        );
        final operation = BackgroundNewFiles(
          local: DynamicFolders(() => fileSize),
          history: history,
          vault: MemoryVault(),
          guard: scoped,
          openRecoveryHistory: openHistory,
          client: client,
          auth: TestAuth(),
          experimentalDownload: downloader,
        );
        const pair = FolderPair(
          id: 'pair',
          localTreeUri: root,
          driveFolderId: 'parent',
          driveAccountId: 'account',
          direction: SyncDirection.bidirectional,
        );
        try {
          if (lostResponse) {
            await expectLater(
              operation.run(pair: pair, permitted: () => true),
              throwsA(isA<PlatformException>()),
            );
            expect(
              (await SqliteDownloadJournal(
                history.database,
              ).load('pair', 'file.txt'))!.phase,
              'created',
            );
            expect((await history.load('pair')), isEmpty);
            final progress = <(int, int)>[];
            final resumed = await operation.run(
              pair: pair,
              permitted: () => true,
              onProgress: (completed, total) =>
                  progress.add((completed, total)),
            );
            expect(resumed.downloaded, 1);
            expect(progress, [(1, 1), (1, 1)]);
            expect(
              (await history.load('pair'))['file.txt']!.local!.fingerprint,
              digest,
            );
            expect(
              await SqliteDownloadJournal(
                history.database,
              ).load('pair', 'file.txt'),
              isNull,
            );
          } else {
            final outcome = await operation.run(
              pair: pair,
              permitted: () => true,
            );
            expect(outcome.downloaded, 1);
            expect(
              (await history.load('pair'))['file.txt']!.local!.fingerprint,
              digest,
            );
            expect(
              await SqliteDownloadJournal(
                history.database,
              ).load('pair', 'file.txt'),
              isNull,
            );
          }
          expect(creates, 1);
        } finally {
          await history.close();
          await scoped.close();
          await owner.release();
          client.close();
        }
      },
    );
  }
}

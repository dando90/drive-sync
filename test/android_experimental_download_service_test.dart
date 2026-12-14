import 'dart:io';
import 'dart:convert';

import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/platform/android_experimental_download.dart';
import 'package:drivesync/platform/android_download_target.dart';
import 'package:drivesync/platform/android_directory_target_inspector.dart';
import 'package:drivesync/platform/android_experimental_journal_directory_create.dart';
import 'package:drivesync/platform/android_experimental_journal_append.dart';
import 'package:drivesync/platform/android_experimental_journal_create.dart';
import 'package:drivesync/platform/android_foreground_guard.dart';
import 'package:drivesync/platform/android_tree_scanner.dart';
import 'package:drivesync/platform/sqlite_download_journal.dart';
import 'package:drivesync/platform/sqlite_local_directory_journal.dart';
import 'package:drivesync/platform/sqlite_sync_history.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'new_file_upload_test.dart' show Remote, digest, version;
import 'recognize_matching_widget_test.dart' show PreviewAuth;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  for (final lostResponse in [false, true]) {
    test(
      'nested download creates required local folder; lost response: $lostResponse',
      () async {
        final dir = await Directory.systemTemp.createTemp('nested-download-');
        const channel = MethodChannel('test/nested-download-folders');
        const guardChannel = MethodChannel('test/nested-download-guard');
        const root =
            'content://com.android.externalstorage.documents/tree/primary%3Atest';
        const folderUri =
            'content://com.android.externalstorage.documents/document/primary%3Atest%2Fnested';
        const fileUri =
            'content://com.android.externalstorage.documents/document/primary%3Atest%2Fnested%2Ffile.txt';
        const empty =
            'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        addTearDown(() async {
          messenger.setMockMethodCallHandler(channel, null);
          messenger.setMockMethodCallHandler(guardChannel, null);
          await dir.delete(recursive: true);
        });
        Future<SqliteSyncHistory> openHistory() async => SqliteSyncHistory(
          await databaseFactoryFfi.openDatabase(
            '${dir.path}/history.sqlite',
            options: OpenDatabaseOptions(
              singleInstance: false,
              version: 8,
              onCreate: (db, _) => SqliteSyncHistory.createSchema(db),
            ),
          ),
        );
        var folderExists = false;
        var fileSize = -1;
        var directoryCreates = 0;
        var fileCreates = 0;
        messenger.setMockMethodCallHandler(
          guardChannel,
          (call) async => call.method == 'acquire' ? 'token' : true,
        );
        messenger.setMockMethodCallHandler(channel, (call) async {
          final path = call.arguments['path'] ?? call.arguments['name'];
          switch (call.method) {
            case 'inspectDownloadTarget':
              if (path == 'nested') {
                return {
                  'parentUri': root,
                  'name': 'nested',
                  'exists': folderExists,
                  if (folderExists) ...{
                    'isDirectory': true,
                    'documentUri': folderUri,
                  },
                };
              }
              if (!folderExists) {
                throw PlatformException(code: 'missing_parent');
              }
              return {
                'parentUri': folderUri,
                'name': 'file.txt',
                'exists': fileSize >= 0,
              };
            case 'experimentalJournalDirectoryCreate':
              directoryCreates++;
              final extra = await openHistory();
              try {
                final journal = SqliteLocalDirectoryJournal(extra.database);
                await journal.claim((await journal.listPending('pair')).single);
              } finally {
                await extra.close();
              }
              folderExists = true;
              if (lostResponse) throw PlatformException(code: 'response_lost');
              return {'rootUri': root, 'path': 'nested', 'uri': folderUri};
            case 'inspectRelativeFile':
              return fileSize < 0
                  ? []
                  : [
                      {
                        'path': 'nested/file.txt',
                        'uri': fileUri,
                        'size': fileSize,
                        'sha256': fileSize == 0 ? empty : digest,
                        'modifiedMillis': 123,
                      },
                    ];
            case 'experimentalJournalCreate':
              fileCreates++;
              fileSize = 0;
              return {
                'rootUri': root,
                'path': 'nested/file.txt',
                'type': 'file',
                'uri': fileUri,
                'size': 0,
                'sha256': empty,
                'modifiedMillis': 123,
              };
            case 'experimentalJournalAppend':
              fileSize = 3;
              return 3;
          }
          throw StateError('unexpected ${call.method}');
        });
        final client = MockClient((request) async {
          if (request.url.queryParameters['alt'] == 'media') {
            return http.Response.bytes([97, 98, 99], 200);
          }
          final endpoint = request.url.path;
          if (endpoint == '/drive/v3/files/parent') {
            return http.Response(
              jsonEncode({
                'id': 'parent',
                'mimeType': 'application/vnd.google-apps.folder',
                'trashed': false,
              }),
              200,
            );
          }
          if (endpoint == '/drive/v3/files/remote-folder') {
            return http.Response(
              jsonEncode({
                'id': 'remote-folder',
                'name': 'nested',
                'mimeType': 'application/vnd.google-apps.folder',
                'parents': ['parent'],
                'trashed': false,
              }),
              200,
            );
          }
          if (endpoint == '/drive/v3/files/file-id') {
            return http.Response(
              jsonEncode({
                'id': 'file-id',
                'name': 'file.txt',
                'mimeType': 'text/plain',
                'parents': ['remote-folder'],
                'size': '3',
                'modifiedTime': '2025-01-01T00:00:00Z',
                'sha256Checksum': digest,
                'trashed': false,
              }),
              200,
            );
          }
          if (endpoint == '/drive/v3/files') {
            final q = request.url.queryParameters['q'] ?? '';
            return http.Response(
              jsonEncode({
                'files': q.contains("name = 'nested'")
                    ? [
                        {
                          'id': 'remote-folder',
                          'name': 'nested',
                          'mimeType': 'application/vnd.google-apps.folder',
                        },
                      ]
                    : [
                        {
                          'id': 'file-id',
                          'name': 'file.txt',
                          'mimeType': 'text/plain',
                        },
                      ],
              }),
              200,
            );
          }
          throw StateError('unexpected Drive request: $endpoint');
        });
        final guard = AndroidForegroundGuard(
          channel: guardChannel,
          experimentalDirectoryCreate:
              AndroidExperimentalJournalDirectoryCreate(channel: channel),
          experimentalCreate: AndroidExperimentalJournalCreate(
            channel: channel,
          ),
          experimentalAppend: AndroidExperimentalJournalAppend(
            channel: channel,
          ),
        );
        final service = AndroidExperimentalDownload(
          guard: guard,
          openDirectory: () async => dir,
          openHistory: openHistory,
          scanner: AndroidTreeScanner(channel: channel),
          targetInspector: AndroidDownloadTargetInspector(channel: channel),
          directoryInspector: AndroidDirectoryTargetInspector(channel: channel),
        );
        const pair = FolderPair(
          id: 'pair',
          localTreeUri: root,
          driveFolderId: 'parent',
          driveAccountId: 'account',
          direction: SyncDirection.bidirectional,
        );
        Future<void> run() => service.run(
          pair: pair,
          path: 'nested/file.txt',
          preview: (fileId: 'file-id', size: 3, version: version),
          auth: PreviewAuth(),
          client: client,
          permitted: () => true,
        );
        if (lostResponse) {
          await expectLater(run(), throwsA(isA<PlatformException>()));
          await expectLater(run(), throwsStateError);
        } else {
          await run();
        }
        final history = await openHistory();
        try {
          final pending = await SqliteLocalDirectoryJournal(
            history.database,
          ).listPending('pair');
          expect(pending.length, lostResponse ? 1 : 0);
          if (lostResponse) expect(pending.single.phase, 'creating');
          expect(
            (await history.load('pair')).containsKey('nested/file.txt'),
            !lostResponse,
          );
        } finally {
          await history.close();
        }
        expect(directoryCreates, 1);
        expect(fileCreates, lostResponse ? 0 : 1);
      },
    );
  }
  test('starts and resumes an interrupted experimental download', () async {
    final dir = await Directory.systemTemp.createTemp('download-service-');
    const folders = MethodChannel('test/download-service-folders');
    const guardChannel = MethodChannel('test/download-service-guard');
    const root =
        'content://com.android.externalstorage.documents/tree/primary%3Atest';
    const file =
        'content://com.android.externalstorage.documents/document/primary%3Atest%2Ffile.txt';
    const empty =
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
          version: 6,
          onCreate: (db, _) => SqliteSyncHistory.createSchema(db),
        ),
      ),
    );
    var fileSize = -1;
    var creates = 0;
    var appends = 0;
    var parentAvailable = false;
    var targetAppears = false;
    messenger.setMockMethodCallHandler(
      guardChannel,
      (call) async => call.method == 'acquire' ? 'token' : true,
    );
    messenger.setMockMethodCallHandler(folders, (call) async {
      switch (call.method) {
        case 'inspectDownloadTarget':
          if (!parentAvailable) throw PlatformException(code: 'parent_missing');
          return {
            'parentUri': root,
            'name': 'file.txt',
            'exists': fileSize >= 0 || targetAppears,
          };
        case 'inspectRelativeFile':
          return fileSize < 0
              ? []
              : [
                  {
                    'path': 'file.txt',
                    'uri': file,
                    'size': fileSize,
                    'sha256': fileSize == 0 ? empty : digest,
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
            'sha256': empty,
            'modifiedMillis': 123,
          };
        case 'experimentalJournalAppend':
          fileSize = 3;
          if (appends++ == 0) throw PlatformException(code: 'response_lost');
          return 3;
      }
      throw StateError('unexpected method');
    });
    final remote = Remote()..uploaded = true;
    final client = MockClient((request) async {
      if (request.url.queryParameters['alt'] == 'media') {
        return http.Response.bytes([97, 98, 99], 200);
      }
      final forwarded = http.Request(request.method, request.url)
        ..headers.addAll(request.headers);
      return http.Response.fromStream(await remote.client.send(forwarded));
    });
    final guard = AndroidForegroundGuard(
      channel: guardChannel,
      experimentalCreate: AndroidExperimentalJournalCreate(channel: folders),
      experimentalAppend: AndroidExperimentalJournalAppend(channel: folders),
    );
    final service = AndroidExperimentalDownload(
      guard: guard,
      openDirectory: () async => dir,
      openHistory: openHistory,
      scanner: AndroidTreeScanner(channel: folders),
      targetInspector: AndroidDownloadTargetInspector(channel: folders),
    );
    const pair = FolderPair(
      id: 'pair',
      localTreeUri: root,
      driveFolderId: 'parent',
      driveAccountId: 'account',
      direction: SyncDirection.bidirectional,
    );
    Future<void> run(bool first) => service.run(
      pair: pair,
      path: 'file.txt',
      preview: first ? (fileId: 'file-id', size: 3, version: version) : null,
      auth: PreviewAuth(),
      client: client,
      permitted: () => true,
    );
    await expectLater(run(true), throwsA(isA<PlatformException>()));
    var history = await openHistory();
    expect(
      await SqliteDownloadJournal(history.database).load('pair', 'file.txt'),
      isNull,
    );
    expect(creates, 0);
    await history.close();
    parentAvailable = true;
    targetAppears = true;
    await expectLater(run(true), throwsStateError);
    history = await openHistory();
    expect(
      await SqliteDownloadJournal(history.database).load('pair', 'file.txt'),
      isNull,
    );
    await history.close();
    targetAppears = false;
    await expectLater(run(true), throwsA(isA<PlatformException>()));
    history = await openHistory();
    expect(
      (await SqliteDownloadJournal(
        history.database,
      ).load('pair', 'file.txt'))!.phase,
      'created',
    );
    await history.close();
    await run(false);
    history = await openHistory();
    expect(
      await SqliteDownloadJournal(history.database).load('pair', 'file.txt'),
      isNull,
    );
    expect(
      (await history.load('pair'))['file.txt']!.local!.fingerprint,
      digest,
    );
    await history.close();
    expect(creates, 1);
    expect(appends, 2);
  });
}

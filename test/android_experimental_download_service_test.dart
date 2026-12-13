import 'dart:io';

import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/platform/android_experimental_download.dart';
import 'package:drivesync/platform/android_download_target.dart';
import 'package:drivesync/platform/android_experimental_journal_append.dart';
import 'package:drivesync/platform/android_experimental_journal_create.dart';
import 'package:drivesync/platform/android_foreground_guard.dart';
import 'package:drivesync/platform/android_tree_scanner.dart';
import 'package:drivesync/platform/sqlite_download_journal.dart';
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

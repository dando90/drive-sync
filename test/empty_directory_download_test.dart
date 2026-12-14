import 'dart:convert';
import 'dart:io';

import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/platform/android_directory_target_inspector.dart';
import 'package:drivesync/platform/android_experimental_download.dart';
import 'package:drivesync/platform/android_experimental_journal_directory_create.dart';
import 'package:drivesync/platform/android_foreground_guard.dart';
import 'package:drivesync/platform/sqlite_local_directory_journal.dart';
import 'package:drivesync/platform/sqlite_sync_history.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'recognize_matching_widget_test.dart' show PreviewAuth;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  for (final hasDocument in [false, true]) {
    test(
      'checks source contents before creating local empty folder; document: $hasDocument',
      () async {
        final dir = await Directory.systemTemp.createTemp('empty-dir-');
        const channel = MethodChannel('test/empty-dir-folders');
        const guardChannel = MethodChannel('test/empty-dir-guard');
        const root =
            'content://com.android.externalstorage.documents/tree/primary%3Atest';
        const uri =
            'content://com.android.externalstorage.documents/document/primary%3Atest%2Fempty';
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        addTearDown(() async {
          messenger.setMockMethodCallHandler(channel, null);
          messenger.setMockMethodCallHandler(guardChannel, null);
          await dir.delete(recursive: true);
        });
        Future<SqliteSyncHistory> history() async => SqliteSyncHistory(
          await databaseFactoryFfi.openDatabase(
            '${dir.path}/history.sqlite',
            options: OpenDatabaseOptions(
              singleInstance: false,
              version: 8,
              onCreate: (db, _) => SqliteSyncHistory.createSchema(db),
            ),
          ),
        );
        var exists = false;
        var creations = 0;
        messenger.setMockMethodCallHandler(
          guardChannel,
          (call) async => call.method == 'acquire' ? 'token' : true,
        );
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'inspectDownloadTarget') {
            return {
              'parentUri': root,
              'name': 'empty',
              'exists': exists,
              if (exists) ...{'isDirectory': true, 'documentUri': uri},
            };
          }
          if (call.method == 'experimentalJournalDirectoryCreate') {
            final db = await history();
            try {
              final journal = SqliteLocalDirectoryJournal(db.database);
              await journal.claim((await journal.listPending('pair')).single);
            } finally {
              await db.close();
            }
            creations++;
            exists = true;
            return {'rootUri': root, 'path': 'empty', 'uri': uri};
          }
          throw StateError('unexpected ${call.method}');
        });
        final client = MockClient((request) async {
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
          if (endpoint == '/drive/v3/files/empty-id') {
            return http.Response(
              jsonEncode({
                'id': 'empty-id',
                'name': 'empty',
                'mimeType': 'application/vnd.google-apps.folder',
                'parents': ['parent'],
                'trashed': false,
              }),
              200,
            );
          }
          if (endpoint == '/drive/v3/files') {
            final q = request.url.queryParameters['q'] ?? '';
            final entries = q.contains("name = 'empty'")
                ? [
                    {
                      'id': 'empty-id',
                      'name': 'empty',
                      'mimeType': 'application/vnd.google-apps.folder',
                    },
                  ]
                : hasDocument
                ? [
                    {
                      'id': 'doc',
                      'name': 'document',
                      'mimeType': 'application/vnd.google-apps.document',
                    },
                  ]
                : [];
            return http.Response(jsonEncode({'files': entries}), 200);
          }
          throw StateError('unexpected request');
        });
        final guard = AndroidForegroundGuard(
          channel: guardChannel,
          experimentalDirectoryCreate:
              AndroidExperimentalJournalDirectoryCreate(channel: channel),
        );
        final service = AndroidExperimentalDownload(
          guard: guard,
          openDirectory: () async => dir,
          openHistory: history,
          directoryInspector: AndroidDirectoryTargetInspector(channel: channel),
        );
        const pair = FolderPair(
          id: 'pair',
          localTreeUri: root,
          driveFolderId: 'parent',
          driveAccountId: 'account',
          direction: SyncDirection.bidirectional,
        );
        final result = service.createEmptyDirectory(
          pair: pair,
          path: 'empty',
          auth: PreviewAuth(),
          client: client,
          permitted: () => true,
        );
        if (hasDocument) {
          await expectLater(result, throwsStateError);
        } else {
          await result;
        }
        expect(creations, hasDocument ? 0 : 1);
        final db = await history();
        expect(
          await SqliteLocalDirectoryJournal(db.database).listPending('pair'),
          isEmpty,
        );
        await db.close();
      },
    );
  }
}

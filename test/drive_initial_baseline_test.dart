import 'dart:convert';
import 'dart:io';

import 'package:drivesync/drive/drive_initial_baseline.dart';
import 'package:drivesync/ports/drive_auth.dart';
import 'package:drivesync/platform/sqlite_sync_history.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'initial_baseline_test.dart' show Guard, History;
import 'snapshot_sources_test.dart' show TestFolders;

class TestAuth extends Fake implements DriveAuth {
  @override
  String? accountId = 'account';
  @override
  Future<Map<String, String>> headers() async => {};
}

void main() {
  sqfliteFfiInit();
  test(
    'verified baseline survives database reopen and is not recreated',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'baseline-integration-',
      );
      final dbPath = path.join(directory.path, 'history.sqlite');
      var database = await databaseFactoryFfi.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      try {
        await SqliteSyncHistory.createSchema(database);
        final client = MockClient((request) async {
          if (request.url.path == '/drive/v3/files/root') {
            return http.Response(
              '{"id":"root","mimeType":"application/vnd.google-apps.folder","trashed":false}',
              200,
            );
          }
          return http.Response(
            jsonEncode({
              'files': [
                {
                  'id': 'file-id',
                  'name': 'a',
                  'mimeType': 'text/plain',
                  'modifiedTime': '2025-01-01T00:00:00Z',
                  'size': '3',
                  'sha256Checksum': 'a' * 64,
                },
              ],
            }),
            200,
          );
        });
        final auth = TestAuth();
        Future<List<String>> run() =>
            DriveInitialBaseline(
              client: client,
              auth: auth,
              local: TestFolders(),
              history: SqliteSyncHistory(database),
              guard: Guard(),
            ).recordMatches(
              pairId: 'pair',
              localTree: 'selected-tree',
              driveRoot: 'root',
              expectedAccountId: 'account',
              permitted: () => true,
            );
        expect(await run(), ['a']);
        await database.close();
        database = await databaseFactoryFfi.openDatabase(
          dbPath,
          options: OpenDatabaseOptions(singleInstance: false),
        );
        final persisted = await SqliteSyncHistory(database).load('pair');
        expect(persisted['a']!.local!.fingerprint, 'a' * 64);
        expect(persisted['a']!.cloud!.fingerprint, 'a' * 64);
        expect(await run(), isEmpty);
        client.close();
      } finally {
        await database.close();
        await directory.delete(recursive: true);
      }
    },
  );
  test(
    'composes actual Drive inventory with local scan and guarded history',
    () async {
      final auth = TestAuth();
      final history = History();
      final guard = Guard();
      var requests = 0;
      final client = MockClient((request) async {
        if (request.url.path == '/drive/v3/files/root') {
          return http.Response(
            '{"id":"root","mimeType":"application/vnd.google-apps.folder","trashed":false}',
            200,
          );
        }
        expect(request.url.path, '/drive/v3/files');
        requests++;
        return http.Response(
          jsonEncode({
            'files': [
              {
                'id': 'file-id',
                'name': 'a',
                'mimeType': 'text/plain',
                'modifiedTime': '2025-01-01T00:00:00Z',
                'size': '3',
                'sha256Checksum': 'a' * 64,
              },
            ],
          }),
          200,
        );
      });
      final operation = DriveInitialBaseline(
        client: client,
        auth: auth,
        local: TestFolders(),
        history: history,
        guard: guard,
      );
      expect(
        await operation.recordMatches(
          pairId: 'pair',
          localTree: 'selected-tree',
          driveRoot: 'root',
          expectedAccountId: 'account',
          permitted: () => true,
        ),
        ['a'],
      );
      expect(requests, 2);
      expect(history.entries['a']!.cloud!.fingerprint, 'a' * 64);
      expect(guard.busy, isFalse);
    },
  );

  test(
    'account change during inventory prevents baseline and releases lock',
    () async {
      final auth = TestAuth();
      final history = History();
      final guard = Guard();
      final client = MockClient((_) async {
        auth.accountId = 'other';
        return http.Response('{"files":[]}', 200);
      });
      final operation = DriveInitialBaseline(
        client: client,
        auth: auth,
        local: TestFolders(),
        history: history,
        guard: guard,
      );
      await expectLater(
        operation.recordMatches(
          pairId: 'pair',
          localTree: 'selected-tree',
          driveRoot: 'root',
          expectedAccountId: 'account',
          permitted: () => true,
        ),
        throwsStateError,
      );
      expect(history.saves, 0);
      expect(guard.busy, isFalse);
    },
  );
}

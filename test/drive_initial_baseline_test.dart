import 'dart:convert';

import 'package:drivesync/drive/drive_initial_baseline.dart';
import 'package:drivesync/ports/drive_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'initial_baseline_test.dart' show Guard, History;
import 'snapshot_sources_test.dart' show TestFolders;

class TestAuth extends Fake implements DriveAuth {
  @override
  String? accountId = 'account';
  @override
  Future<Map<String, String>> headers() async => {};
}

void main() {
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

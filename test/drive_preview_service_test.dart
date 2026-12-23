import 'dart:convert';

import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/drive/drive_preview_service.dart';
import 'package:drivesync/ports/local_folders.dart';
import 'package:drivesync/sync/storage.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'recognize_matching_widget_test.dart'
    show PreviewAuth, PreviewHistory, PreviewVault;

class Folders extends Fake implements LocalFolders {
  void Function()? duringScan;
  @override
  Future<LocalSnapshot> scan(String treeUri) async {
    duringScan?.call();
    return LocalSnapshot(
      files: [
        StoredFile(
          path: 'test.txt',
          version: FileVersion(
            fingerprint: 'a' * 64,
            modifiedAt: DateTime.utc(2025),
          ),
        ),
      ],
    );
  }
}

void main() {
  const pair = FolderPair(
    id: 'pair',
    localTreeUri: 'local',
    driveFolderId: 'drive',
    driveAccountId: 'account',
    direction: SyncDirection.bidirectional,
  );
  late PreviewAuth auth;
  late Folders local;
  late PreviewHistory history;
  late int requests;
  late DrivePreviewService service;

  setUp(() {
    auth = PreviewAuth();
    local = Folders();
    history = PreviewHistory();
    requests = 0;
    service = DrivePreviewService(
      auth: auth,
      local: local,
      history: history,
      vault: PreviewVault(),
      client: MockClient((request) async {
        requests++;
        if (request.url.path.endsWith('/drive')) {
          return http.Response(
            jsonEncode({
              'id': 'drive',
              'mimeType': 'application/vnd.google-apps.folder',
              'trashed': false,
            }),
            200,
          );
        }
        return http.Response(jsonEncode({'files': []}), 200);
      }),
    );
  });

  test('plans a new upload from complete local and Drive scans', () async {
    final result = await service.inspect(pair: pair, permitted: () => true);
    expect(result.items.single.path, 'test.txt');
    expect(result.items.single.newRemoteFile, isTrue);
    expect(history.entries, isEmpty);
    expect(requests, greaterThan(0));
  });

  test(
    'rejects account change during local scan before reading Drive',
    () async {
      local.duringScan = () => auth.accountId = 'other';
      await expectLater(
        service.inspect(pair: pair, permitted: () => true),
        throwsStateError,
      );
      expect(requests, 0);
      expect(history.entries, isEmpty);
    },
  );

  test('refuses a disallowed network before scanning', () async {
    await expectLater(
      service.inspect(pair: pair, permitted: () => false),
      throwsStateError,
    );
    expect(requests, 0);
    expect(history.entries, isEmpty);
  });
}

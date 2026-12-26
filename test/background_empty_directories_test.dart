import 'dart:convert';

import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/drive/background_new_files.dart';
import 'package:drivesync/ports/local_folders.dart';
import 'package:drivesync/sync/background_sync_runner.dart';
import 'package:drivesync/sync/storage.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'background_new_uploads_test.dart' show History;
import 'drive_folder_creator_test.dart' show Guard, Remote, Vault;
import 'new_file_upload_service_test.dart' show TestAuth;

class Folders extends Fake implements LocalFolders {
  int scans = 0;
  bool disappearOnRecheck = false;
  @override
  Future<LocalSnapshot> scan(String treeUri) async {
    scans++;
    return LocalSnapshot(
      directories: disappearOnRecheck && scans > 1 ? [] : ['folder'],
      files: const [],
    );
  }
}

void main() {
  FolderPair pair(SyncDirection direction) => FolderPair(
    id: 'pair',
    localTreeUri: 'local',
    driveFolderId: 'parent',
    driveAccountId: 'account',
    direction: direction,
  );
  late Folders local;
  late History history;
  late Remote remote;
  late http.Client client;
  late Vault vault;
  late Guard guard;
  setUp(() {
    local = Folders();
    history = History();
    remote = Remote();
    vault = Vault();
    guard = Guard();
    client = MockClient((request) async {
      if (request.url.path == '/drive/v3/files' &&
          (request.url.queryParameters['q'] ?? '').contains(
            "'reserved' in parents",
          )) {
        return http.Response('{"files":[]}', 200);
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
      final copy = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = request.bodyBytes;
      return http.Response.fromStream(await remote.client.send(copy));
    });
  });
  tearDown(() {
    client.close();
    remote.client.close();
  });
  BackgroundNewFiles operation(bool enabled) => BackgroundNewFiles(
    local: local,
    history: history,
    vault: vault,
    guard: guard,
    openRecoveryHistory: () async => history,
    client: client,
    auth: TestAuth(),
    experimentalEmptyDirectories: enabled,
  );

  test('requires explicit consent before creating an empty folder', () async {
    await expectLater(
      operation(
        false,
      ).run(pair: pair(SyncDirection.bidirectional), permitted: () => true),
      throwsA(isA<BackgroundIncomplete>()),
    );
    expect(remote.creates, 0);
    final result = await operation(
      true,
    ).run(pair: pair(SyncDirection.bidirectional), permitted: () => true);
    expect(remote.creates, 1);
    expect(result.remaining, 0);
  });

  test(
    'does not create for cloud-only direction or after a local change',
    () async {
      await operation(
        true,
      ).run(pair: pair(SyncDirection.cloudToLocal), permitted: () => true);
      expect(remote.creates, 0);
      local.scans = 0;
      local.disappearOnRecheck = true;
      await expectLater(
        operation(
          true,
        ).run(pair: pair(SyncDirection.bidirectional), permitted: () => true),
        throwsStateError,
      );
      expect(remote.creates, 0);
    },
  );

  test('a lost creation response does not trigger a second creation', () async {
    remote.dropResponse = true;
    await expectLater(
      operation(
        true,
      ).run(pair: pair(SyncDirection.bidirectional), permitted: () => true),
      throwsStateError,
    );
    expect(remote.creates, 1);
    final result = await operation(
      true,
    ).run(pair: pair(SyncDirection.bidirectional), permitted: () => true);
    expect(result.remaining, 0);
    expect(remote.creates, 1);
  });
}

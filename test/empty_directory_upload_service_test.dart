import 'dart:convert';

import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/drive/empty_directory_upload_service.dart';
import 'package:drivesync/ports/local_folders.dart';
import 'package:drivesync/sync/storage.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'drive_folder_creator_test.dart' show Guard, Remote, Vault;
import 'new_file_upload_service_test.dart' show TestAuth;

class Folders extends Fake implements LocalFolders {
  bool empty = true;
  void Function()? onScan;
  @override
  Future<LocalSnapshot> scan(String treeUri) async {
    onScan?.call();
    return LocalSnapshot(directories: empty ? ['folder'] : [], files: const []);
  }
}

void main() {
  const pair = FolderPair(
    id: 'pair',
    localTreeUri: 'local',
    driveFolderId: 'parent',
    driveAccountId: 'account',
    direction: SyncDirection.bidirectional,
  );
  late Folders folders;
  late Remote remote;
  late http.Client client;
  late TestAuth auth;
  late EmptyDirectoryUploadService service;

  setUp(() {
    folders = Folders();
    remote = Remote();
    auth = TestAuth();
    client = MockClient((request) async {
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
    service = EmptyDirectoryUploadService(
      local: folders,
      vault: Vault(),
      guard: Guard(),
      client: client,
      auth: auth,
    );
  });
  tearDown(() {
    client.close();
    remote.client.close();
  });

  test('rescans and creates a verified directory', () async {
    await service.run(pair: pair, path: 'folder', permitted: () => true);
    expect(remote.creates, 1);
    expect(remote.exists, isTrue);
  });

  test(
    'does not create after local directory disappears or network is denied',
    () async {
      folders.empty = false;
      await expectLater(
        service.run(pair: pair, path: 'folder', permitted: () => true),
        throwsStateError,
      );
      folders.empty = true;
      await expectLater(
        service.run(pair: pair, path: 'folder', permitted: () => false),
        throwsStateError,
      );
      expect(remote.creates, 0);
    },
  );

  test(
    'account change during the local scan prevents remote creation',
    () async {
      folders.onScan = () => auth.accountId = 'another-account';
      await expectLater(
        service.run(pair: pair, path: 'folder', permitted: () => true),
        throwsStateError,
      );
      expect(remote.creates, 0);
    },
  );
}

import 'dart:convert';

import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/drive/background_new_files.dart';
import 'package:drivesync/ports/drive_auth.dart';
import 'package:drivesync/ports/download_recovery.dart';
import 'package:drivesync/ports/experimental_download.dart';
import 'package:drivesync/ports/local_folders.dart';
import 'package:drivesync/sync/background_sync_runner.dart';
import 'package:drivesync/sync/storage.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:drivesync/sync/sync_preview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'background_new_uploads_test.dart' show Folders, History;
import 'new_file_upload_service_test.dart' show TestAuth;
import 'new_file_upload_test.dart' show MemoryGuard, MemoryVault, Remote;

class EmptyFolders extends Fake implements LocalFolders {
  @override
  Future<LocalSnapshot> scan(String treeUri) async =>
      const LocalSnapshot(files: []);
}

class UncertainHistory extends History {
  @override
  Future<List<PendingDownload>> pendingDownloads(String pairId) async => [
    const PendingDownload(path: 'remote.txt', phase: 'creating'),
  ];
}

class PendingHistory extends History {
  @override
  Future<List<PendingDownload>> pendingDownloads(String pairId) async => [
    const PendingDownload(path: 'remote.txt', phase: 'created'),
  ];
}

class FakeDownloader extends Fake implements ExperimentalDownload {
  final paths = <String>[];
  bool fail = false;
  @override
  Future<void> run({
    required FolderPair pair,
    required String path,
    required PreviewDownload? preview,
    required DriveAuth auth,
    required http.Client client,
    required bool Function() permitted,
    void Function(int, int)? onProgress,
  }) async {
    expect(permitted(), isTrue);
    expect(preview!.fileId, 'remote-id');
    paths.add(path);
    if (fail) throw StateError('download failed');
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
  late History history;
  late FakeDownloader downloader;
  late http.Client client;
  setUp(() {
    history = History();
    downloader = FakeDownloader();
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
      if (request.url.path == '/drive/v3/files') {
        return http.Response(
          jsonEncode({
            'files': [
              {
                'id': 'remote-id',
                'name': 'remote.txt',
                'mimeType': 'text/plain',
                'size': '3',
                'modifiedTime': '2025-01-01T00:00:00Z',
                'sha256Checksum': 'a' * 64,
              },
            ],
          }),
          200,
        );
      }
      throw StateError('unexpected request');
    });
  });
  BackgroundNewFiles operation({ExperimentalDownload? download}) =>
      BackgroundNewFiles(
        local: EmptyFolders(),
        history: history,
        vault: MemoryVault(),
        guard: MemoryGuard(),
        openRecoveryHistory: () async => history,
        client: client,
        auth: TestAuth(),
        experimentalDownload: download,
      );

  test(
    'a remote-only file remains incomplete unless download is explicitly enabled',
    () async {
      await expectLater(
        operation().run(
          pair: pair(SyncDirection.bidirectional),
          permitted: () => true,
        ),
        throwsA(
          isA<BackgroundIncomplete>().having(
            (e) => e.remaining,
            'remaining',
            1,
          ),
        ),
      );
      expect(downloader.paths, isEmpty);
      final events = <(int, int)>[];
      final result = await operation(download: downloader).run(
        pair: pair(SyncDirection.bidirectional),
        permitted: () => true,
        onProgress: (completed, total) => events.add((completed, total)),
      );
      expect(result.downloaded, 1);
      expect(result.remaining, 0);
      expect(downloader.paths, ['remote.txt']);
      expect(events, [(0, 1), (1, 1)]);
    },
  );

  test('a one-way upload never downloads a destination-only file', () async {
    final result = await operation(
      download: downloader,
    ).run(pair: pair(SyncDirection.localToCloud), permitted: () => true);
    expect(result.downloaded, 0);
    expect(downloader.paths, isEmpty);
  });

  test('progress counts uploads and downloads in one batch', () async {
    final remote = Remote();
    final combinedClient = MockClient((request) async {
      if (request.method == 'GET' &&
          request.url.path == '/drive/v3/files' &&
          !(request.url.queryParameters['q'] ?? '').contains('name =')) {
        return http.Response(
          jsonEncode({
            'files': [
              {
                'id': 'remote-id',
                'name': 'remote.txt',
                'mimeType': 'text/plain',
                'size': '3',
                'modifiedTime': '2025-01-01T00:00:00Z',
                'sha256Checksum': 'a' * 64,
              },
              if (remote.uploaded)
                {'id': 'file-id', 'name': 'file.txt', 'mimeType': 'text/plain'},
            ],
          }),
          200,
        );
      }
      final copy = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = request.bodyBytes;
      return http.Response.fromStream(await remote.client.send(copy));
    });
    addTearDown(combinedClient.close);
    addTearDown(remote.client.close);
    final events = <(int, int)>[];
    final result =
        await BackgroundNewFiles(
          local: Folders(),
          history: history,
          vault: MemoryVault(),
          guard: MemoryGuard(),
          openRecoveryHistory: () async => history,
          client: combinedClient,
          auth: TestAuth(),
          experimentalDownload: downloader,
        ).run(
          pair: pair(SyncDirection.bidirectional),
          permitted: () => true,
          onProgress: (completed, total) => events.add((completed, total)),
        );
    expect(result.uploaded, 1);
    expect(result.downloaded, 1);
    expect(events, [(0, 2), (1, 2), (2, 2)]);
  });

  test('a download failure propagates without recording a baseline', () async {
    downloader.fail = true;
    final events = <(int, int)>[];
    await expectLater(
      operation(download: downloader).run(
        pair: pair(SyncDirection.cloudToLocal),
        permitted: () => true,
        onProgress: (completed, total) => events.add((completed, total)),
      ),
      throwsStateError,
    );
    expect(history.entries, isEmpty);
    expect(events, [(0, 1)]);
  });

  test(
    'an unresolved upload prevents downloading even a different remote file',
    () async {
      await history.prepareUpload(
        pairId: 'pair',
        path: 'old.txt',
        identityHash: 'id',
        sourceHash: 'source',
      );
      await expectLater(
        operation(
          download: downloader,
        ).run(pair: pair(SyncDirection.bidirectional), permitted: () => true),
        throwsA(isA<BackgroundIncomplete>()),
      );
      expect(downloader.paths, isEmpty);
      expect(history.entries, isEmpty);
    },
  );
  test('uncertain creation is never automatically repeated', () async {
    history = UncertainHistory();
    await expectLater(
      operation(
        download: downloader,
      ).run(pair: pair(SyncDirection.bidirectional), permitted: () => true),
      throwsA(isA<BackgroundIncomplete>()),
    );
    expect(downloader.paths, isEmpty);
  });
  test(
    'pending download is not resumed without consent, in upload-only mode, or alongside an unresolved upload',
    () async {
      history = PendingHistory();
      await expectLater(
        operation().run(
          pair: pair(SyncDirection.bidirectional),
          permitted: () => true,
        ),
        throwsA(isA<BackgroundIncomplete>()),
      );
      await expectLater(
        operation(
          download: downloader,
        ).run(pair: pair(SyncDirection.localToCloud), permitted: () => true),
        throwsA(isA<BackgroundIncomplete>()),
      );
      await history.prepareUpload(
        pairId: 'pair',
        path: 'old.txt',
        identityHash: 'id',
        sourceHash: 'source',
      );
      await expectLater(
        operation(
          download: downloader,
        ).run(pair: pair(SyncDirection.bidirectional), permitted: () => true),
        throwsA(isA<BackgroundIncomplete>()),
      );
      expect(downloader.paths, isEmpty);
    },
  );
}

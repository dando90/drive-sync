import 'dart:typed_data';

import 'package:drivesync/drive/drive_checksum_resolver.dart';
import 'package:drivesync/drive/drive_download.dart';
import 'package:drivesync/drive/drive_lookup.dart';
import 'package:drivesync/drive/new_file_download.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'new_file_upload_test.dart'
    show MemoryGuard, MemoryHistory, Remote, digest, version;

class Stage implements DownloadStage {
  final List<int> bytes = [];
  Future<void> Function()? publish;
  @override
  Future<int> length() async => bytes.length;
  @override
  Future<void> append(Uint8List data) async => bytes.addAll(data);
  @override
  Future<void> verifyAndCommit({
    required int length,
    required String sha256,
  }) async {
    expect(bytes, [97, 98, 99]);
    expect(sha256, digest);
    await publish!();
  }
}

void main() {
  late Remote remote;
  late MemoryHistory history;
  late MemoryGuard guard;
  late Stage stage;
  late NewFileDownload coordinator;
  FileVersion? local;
  var metadataCalls = 0;
  var mutateAfterFirstCheck = false;
  setUp(() {
    remote = Remote()..uploaded = true;
    history = MemoryHistory();
    guard = MemoryGuard();
    stage = Stage();
    local = null;
    metadataCalls = 0;
    mutateAfterFirstCheck = false;
    stage.publish = () async {
      local = version;
    };
    final client = MockClient((request) async {
      if (request.url.queryParameters['alt'] == 'media') {
        return http.Response.bytes([97, 98, 99], 200);
      }
      if (request.url.path == '/drive/v3/files/file-id') {
        metadataCalls++;
        if (mutateAfterFirstCheck && metadataCalls > 1) {
          remote.checksum = 'f' * 64;
        }
      }
      final copy = http.Request(request.method, request.url)
        ..headers.addAll(request.headers);
      return http.Response.fromStream(await remote.client.send(copy));
    });
    Future<Map<String, String>> headers() async => {};
    coordinator = NewFileDownload(
      guard: guard,
      history: history,
      lookup: DriveLookup(
        client: client,
        headers: headers,
        networkPermitted: () => true,
      ),
      checksum: DriveChecksumResolver(client: client, headers: headers),
      downloader: DriveDownload(client: client, headers: headers),
    );
  });
  Future<void> run() => coordinator.run(
    pairId: 'pair',
    expectedAccountId: 'account',
    currentAccountId: 'account',
    parentId: 'parent',
    fileId: 'file-id',
    relativePath: 'file.txt',
    expectedRemote: version,
    expectedSize: 3,
    stage: stage,
    networkPermitted: () => true,
    inspectLocal: () async => local,
  );

  test('publishes a new file and records verified history', () async {
    await run();
    expect(local?.fingerprint, digest);
    expect(history.values['file.txt']?.cloud?.fingerprint, digest);
    expect(metadataCalls, 3);
  });
  test('never publishes over an existing local file', () async {
    local = version;
    await expectLater(run(), throwsStateError);
    expect(stage.bytes, isEmpty);
    expect(history.values, isEmpty);
  });
  test('does not publish if the remote file changes during download', () async {
    mutateAfterFirstCheck = true;
    await expectLater(run(), throwsStateError);
    expect(local, isNull);
    expect(stage.bytes, [97, 98, 99]);
    expect(history.values, isEmpty);
  });
  test('a failed history write cannot cause an overwrite on retry', () async {
    history.failNextSave = true;
    await expectLater(run(), throwsStateError);
    expect(local, isNotNull);
    expect(history.values, isEmpty);
    await expectLater(run(), throwsStateError);
    expect(history.values, isEmpty);
  });
  test('nested files require verification of the full remote path', () async {
    await expectLater(
      coordinator.run(
        pairId: 'pair',
        expectedAccountId: 'account',
        currentAccountId: 'account',
        parentId: 'parent',
        fileId: 'file-id',
        relativePath: 'folder/file.txt',
        expectedRemote: version,
        expectedSize: 3,
        stage: stage,
        networkPermitted: () => true,
        inspectLocal: () async => local,
      ),
      throwsStateError,
    );
    expect(stage.bytes, isEmpty);
    expect(history.values, isEmpty);
  });
  test('does not publish when a remote parent path changes', () async {
    await expectLater(
      coordinator.run(
        pairId: 'pair',
        expectedAccountId: 'account',
        currentAccountId: 'account',
        parentId: 'parent',
        fileId: 'file-id',
        relativePath: 'folder/file.txt',
        expectedRemote: version,
        expectedSize: 3,
        stage: stage,
        networkPermitted: () => true,
        inspectLocal: () async => local,
        verifyParent: () async => false,
      ),
      throwsStateError,
    );
    expect(stage.bytes, isEmpty);
    expect(local, isNull);
    expect(history.values, isEmpty);
  });
}

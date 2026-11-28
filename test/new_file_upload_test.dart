import 'dart:convert';
import 'dart:typed_data';

import 'package:drivesync/drive/drive_checksum_resolver.dart';
import 'package:drivesync/drive/drive_id_reservations.dart';
import 'package:drivesync/drive/drive_lookup.dart';
import 'package:drivesync/drive/new_file_upload.dart';
import 'package:drivesync/drive/resumable_upload.dart';
import 'package:drivesync/drive/secure_upload_sessions.dart';
import 'package:drivesync/sync/run_guard.dart';
import 'package:drivesync/sync/storage.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const digest =
    'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
final version = FileVersion(
  fingerprint: digest,
  modifiedAt: DateTime.utc(2025),
);

class MemoryVault implements SecretVault {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class MemoryHistory implements SyncHistory {
  final values = <String, PreviousVersions>{};
  bool failNextSave = false;
  @override
  Future<Map<String, PreviousVersions>> load(String pairId) async =>
      Map.of(values);
  @override
  Future<void> save(
    String pairId,
    Map<String, PreviousVersions> versions,
  ) async {
    if (failNextSave) {
      failNextSave = false;
      throw StateError('database failure');
    }
    values
      ..clear()
      ..addAll(versions);
  }
}

class MemoryGuard implements SyncRunGuard {
  bool held = false;
  @override
  Future<SyncRunLease?> tryAcquire(String pairId) async {
    if (held) return null;
    held = true;
    return MemoryLease(this);
  }
}

class MemoryLease implements SyncRunLease {
  MemoryLease(this.guard);
  final MemoryGuard guard;
  @override
  Future<void> release() async {
    guard.held = false;
  }
}

class Source implements UploadSource {
  Source([String content = 'abc'])
    : data = Uint8List.fromList(utf8.encode(content));
  final Uint8List data;
  @override
  int get length => data.length;
  @override
  Future<Uint8List> read(int offset, int length) async =>
      Uint8List.sublistView(data, offset, offset + length);
}

class Remote {
  bool uploaded = false;
  bool collision = false;
  bool collideAfterUpload = false;
  bool dropUploadResponse = false;
  int createRequests = 0;
  int size = 3;
  String checksum = digest;
  late final client = MockClient((request) async {
    final path = request.url.path;
    if (path == '/drive/v3/files/generateIds') {
      return http.Response('{"ids":["file-id"]}', 200);
    }
    if (path == '/drive/v3/files' && request.method == 'GET') {
      if (uploaded && collideAfterUpload) {
        return http.Response(
          '{"files": [{"id":"file-id","name":"file.txt","mimeType":"text/plain"},{"id":"other","name":"file.txt","mimeType":"text/plain"}]}',
          200,
        );
      }
      if (collision) {
        return http.Response(
          '{"files":[{"id":"other","name":"file.txt","mimeType":"text/plain"}]}',
          200,
        );
      }
      return http.Response(
        uploaded
            ? '{"files":[{"id":"file-id","name":"file.txt","mimeType":"text/plain"}]}'
            : '{"files":[]}',
        200,
      );
    }
    if (path == '/upload/drive/v3/files' && request.method == 'POST') {
      createRequests++;
      return http.Response(
        '',
        200,
        headers: {'location': 'https://www.googleapis.com/upload/session'},
      );
    }
    if (path == '/upload/session' && request.method == 'PUT') {
      if (request.headers['content-range']?.startsWith('bytes */') ?? false) {
        return http.Response('', 308);
      }
      uploaded = true;
      if (dropUploadResponse) {
        dropUploadResponse = false;
        throw StateError('connection lost');
      }
      return http.Response('{"id":"file-id"}', 200);
    }
    if (path == '/drive/v3/files/file-id') {
      return http.Response(
        '{"id":"file-id","name":"file.txt","mimeType":"text/plain","parents":["parent"],"size":"$size","modifiedTime":"2025-01-01T00:00:00Z","sha256Checksum":"$checksum","trashed":false}',
        200,
      );
    }
    throw StateError('unexpected request: ${request.method} $path');
  });
}

void main() {
  late MemoryVault vault;
  late MemoryHistory history;
  late MemoryGuard guard;
  late Remote remote;
  late NewFileUpload upload;
  setUp(() {
    vault = MemoryVault();
    history = MemoryHistory();
    guard = MemoryGuard();
    remote = Remote();
    Future<Map<String, String>> headers() async => {};
    upload = NewFileUpload(
      guard: guard,
      history: history,
      lookup: DriveLookup(
        client: remote.client,
        headers: headers,
        networkPermitted: () => true,
      ),
      ids: DriveIdReservations(
        client: remote.client,
        headers: headers,
        vault: vault,
      ),
      uploader: ResumableDriveUpload(
        client: remote.client,
        headers: headers,
        sessions: SecureUploadSessions(vault: vault),
      ),
      checksum: DriveChecksumResolver(client: remote.client, headers: headers),
    );
  });
  Future<NewUploadResult> run({
    Future<FileVersion?> Function()? verify,
    Future<bool> Function()? verifyParent,
  }) => upload.run(
    pairId: 'pair',
    expectedAccountId: 'account',
    currentAccountId: 'account',
    parentId: 'parent',
    relativePath: 'file.txt',
    expectedLocal: version,
    source: Source(),
    verifyLocal: verify ?? () async => version,
    verifyParent: verifyParent,
    networkPermitted: () => true,
  );

  test('uploads a new file and records only verified versions', () async {
    final result = await run();
    expect(result.fileId, 'file-id');
    expect(result.recovered, isFalse);
    expect(history.values['file.txt']!.cloud!.fingerprint, digest);
    expect(vault.values, isEmpty);
    expect(guard.held, isFalse);
  });
  test('uploads and verifies a new empty file', () async {
    const emptyDigest =
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
    final empty = FileVersion(
      fingerprint: emptyDigest,
      modifiedAt: DateTime.utc(2025),
    );
    remote.size = 0;
    remote.checksum = emptyDigest;
    await upload.run(
      pairId: 'pair',
      expectedAccountId: 'account',
      currentAccountId: 'account',
      parentId: 'parent',
      relativePath: 'file.txt',
      expectedLocal: empty,
      source: Source(''),
      verifyLocal: () async => empty,
      networkPermitted: () => true,
    );
    expect(remote.uploaded, isTrue);
    expect(history.values['file.txt']!.cloud!.fingerprint, emptyDigest);
  });
  test(
    'reconciles an empty file after its completion response is lost',
    () async {
      const emptyDigest =
          'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
      final empty = FileVersion(
        fingerprint: emptyDigest,
        modifiedAt: DateTime.utc(2025),
      );
      remote.size = 0;
      remote.checksum = emptyDigest;
      remote.dropUploadResponse = true;
      Future<NewUploadResult> send() => upload.run(
        pairId: 'pair',
        expectedAccountId: 'account',
        currentAccountId: 'account',
        parentId: 'parent',
        relativePath: 'file.txt',
        expectedLocal: empty,
        source: Source(''),
        verifyLocal: () async => empty,
        networkPermitted: () => true,
      );
      await expectLater(send(), throwsStateError);
      expect(history.values, isEmpty);
      expect((await send()).recovered, isTrue);
      expect(remote.createRequests, 1);
      expect(history.values['file.txt']!.cloud!.fingerprint, emptyDigest);
    },
  );
  test(
    'recovers after history failure without creating the file twice',
    () async {
      history.failNextSave = true;
      await expectLater(run(), throwsStateError);
      expect(remote.uploaded, isTrue);
      expect(vault.values, isNotEmpty);
      final result = await run();
      expect(result.recovered, isTrue);
      expect(remote.createRequests, 1);
      expect(history.values.containsKey('file.txt'), isTrue);
      expect(vault.values, isEmpty);
    },
  );
  test(
    'recovers if Drive created the file but the upload response was lost',
    () async {
      remote.dropUploadResponse = true;
      await expectLater(run(), throwsStateError);
      expect(remote.uploaded, isTrue);
      expect(history.values, isEmpty);
      final result = await run();
      expect(result.recovered, isTrue);
      expect(remote.createRequests, 1);
      expect(vault.values, isEmpty);
    },
  );

  test(
    'does not advance history if a name collision appears during upload',
    () async {
      remote.collideAfterUpload = true;
      await expectLater(run(), throwsStateError);
      expect(remote.uploaded, isTrue);
      expect(history.values, isEmpty);
      expect(vault.values, isNotEmpty);
    },
  );
  test('does not upload when another object has the same name', () async {
    remote.collision = true;
    await expectLater(run(), throwsStateError);
    expect(remote.createRequests, 0);
    expect(history.values, isEmpty);
    expect(guard.held, isFalse);
  });
  test('does not advance history if source changes during upload', () async {
    var checks = 0;
    await expectLater(
      run(
        verify: () async {
          checks++;
          return checks == 1
              ? version
              : FileVersion(
                  fingerprint: 'f' * 64,
                  modifiedAt: DateTime.utc(2026),
                );
        },
      ),
      throwsStateError,
    );
    expect(remote.uploaded, isTrue);
    expect(history.values, isEmpty);
    expect(vault.values, isNotEmpty);
  });
  test(
    'does not advance history when the destination path changes during upload',
    () async {
      var checks = 0;
      await expectLater(
        run(verifyParent: () async => ++checks == 1),
        throwsStateError,
      );
      expect(remote.uploaded, isTrue);
      expect(history.values, isEmpty);
      expect(vault.values, isNotEmpty);
    },
  );
  test('does not upload when the destination path already changed', () async {
    await expectLater(run(verifyParent: () async => false), throwsStateError);
    expect(remote.createRequests, 0);
    expect(history.values, isEmpty);
  });
  test('does not run when another synchronization holds the guard', () async {
    guard.held = true;
    await expectLater(run(), throwsStateError);
    expect(remote.createRequests, 0);
    expect(history.values, isEmpty);
  });
}

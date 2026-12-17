import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';

import 'package:drivesync/drive/drive_checksum_resolver.dart';
import 'package:drivesync/drive/drive_id_reservations.dart';
import 'package:drivesync/drive/drive_lookup.dart';
import 'package:drivesync/drive/drive_folder_path.dart';
import 'package:drivesync/drive/new_file_upload.dart';
import 'package:drivesync/drive/resumable_upload.dart';
import 'package:drivesync/drive/secure_upload_sessions.dart';
import 'package:drivesync/sync/run_guard.dart';
import 'package:drivesync/sync/storage.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:drivesync/sync/upload_intent_store.dart';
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

class MemoryUploadIntents implements UploadIntentStore {
  final entries = <String, (String, String)>{};
  final dates = <String, DateTime?>{};
  bool failFinish = false;
  @override
  Future<void> prepareUpload({
    required String pairId,
    required String path,
    required String identityHash,
    required String sourceHash,
    DateTime? sourceModifiedAt,
  }) async {
    final key = '$pairId/$path';
    final existing = entries[key];
    if (existing != null && existing != (identityHash, sourceHash)) {
      throw StateError('Un caricamento precedente richiede recupero');
    }
    if (existing == null) dates[key] = sourceModifiedAt?.toUtc();
    entries[key] = (identityHash, sourceHash);
  }

  @override
  Future<bool> hasPendingUpload(String pairId, String path) async =>
      entries.containsKey('$pairId/$path');
  @override
  Future<List<String>> pendingUploadPaths(String pairId) async =>
      entries.keys
          .where((key) => key.startsWith('$pairId/'))
          .map((key) => key.substring(pairId.length + 1))
          .toList()
        ..sort();

  @override
  Future<PendingUploadVersion?> pendingUploadVersion(
    String pairId,
    String path,
  ) async {
    final key = '$pairId/$path';
    final value = entries[key];
    return value == null
        ? null
        : PendingUploadVersion(
            identityHash: value.$1,
            sourceHash: value.$2,
            sourceModifiedAt: dates[key],
          );
  }

  @override
  Future<void> finishUpload({
    required String pairId,
    required String path,
    required String identityHash,
    required String sourceHash,
  }) async {
    if (failFinish) throw StateError('errore registro');
    final key = '$pairId/$path';
    if (entries[key] != (identityHash, sourceHash)) {
      throw StateError('Registrazione upload cambiata');
    }
    entries.remove(key);
    dates.remove(key);
  }
}

class MemoryHistory implements SyncHistory {
  final values = <String, PreviousVersions>{};
  bool failNextSave = false;
  void Function()? onLoad;
  @override
  Future<Map<String, PreviousVersions>> load(String pairId) async {
    onLoad?.call();
    return Map.of(values);
  }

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
  bool expireSession = false;
  bool rejectCreate = false;
  bool expireChunk = false;
  bool removeParentAfterUpload = false;
  void Function()? onExpire;
  int createRequests = 0;
  int size = 3;
  String checksum = digest;
  late final client = MockClient((request) async {
    final path = request.url.path;
    if (path == '/drive/v3/files/parent') {
      return http.Response(
        jsonEncode({
          'id': 'parent',
          'mimeType': 'application/vnd.google-apps.folder',
          'trashed': removeParentAfterUpload && uploaded,
        }),
        200,
      );
    }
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
      if (rejectCreate) return http.Response('', 409);
      return http.Response(
        '',
        200,
        headers: {'location': 'https://www.googleapis.com/upload/session'},
      );
    }
    if (path == '/upload/session' && request.method == 'PUT') {
      if (request.headers['content-range']?.startsWith('bytes */') ?? false) {
        if (expireSession) {
          expireSession = false;
          onExpire?.call();
          return http.Response('', 404);
        }
        return http.Response('', 308);
      }
      if (expireChunk) {
        expireChunk = false;
        return http.Response('', 410);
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
  late MemoryUploadIntents intents;
  setUp(() {
    vault = MemoryVault();
    history = MemoryHistory();
    guard = MemoryGuard();
    remote = Remote();
    intents = MemoryUploadIntents();
    Future<Map<String, String>> headers() async => {};
    upload = NewFileUpload(
      guard: guard,
      history: history,
      intents: intents,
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
    String? Function()? account,
  }) => upload.run(
    pairId: 'pair',
    expectedAccountId: 'account',
    currentAccountId: account ?? () => 'account',
    parentId: 'parent',
    relativePath: 'file.txt',
    expectedLocal: version,
    source: Source(),
    verifyLocal: verify ?? () async => version,
    verifyParent: verifyParent,
    networkPermitted: () => true,
  );

  test(
    'a changed source cannot replace an interrupted upload intent',
    () async {
      remote.dropUploadResponse = true;
      await expectLater(run(), throwsA(anything));
      expect(await intents.hasPendingUpload('pair', 'file.txt'), isTrue);
      final creates = remote.createRequests;
      final newVersion = FileVersion(
        fingerprint: sha256.convert(utf8.encode('xyz')).toString(),
        modifiedAt: DateTime.utc(2026),
      );
      await expectLater(
        upload.run(
          pairId: 'pair',
          expectedAccountId: 'account',
          currentAccountId: () => 'account',
          parentId: 'parent',
          relativePath: 'file.txt',
          expectedLocal: newVersion,
          source: Source('xyz'),
          verifyLocal: () async => newVersion,
          networkPermitted: () => true,
        ),
        throwsStateError,
      );
      expect(remote.createRequests, creates);
      expect(history.values, isEmpty);
      expect(await intents.hasPendingUpload('pair', 'file.txt'), isTrue);
    },
  );

  test(
    'recovers the uploaded old baseline when the local source changed',
    () async {
      remote.dropUploadResponse = true;
      await expectLater(run(), throwsA(anything));
      final changed = FileVersion(
        fingerprint: sha256.convert(utf8.encode('xyz')).toString(),
        modifiedAt: DateTime.utc(2026),
      );
      final result = await upload.recoverUploadedVersion(
        pairId: 'pair',
        expectedAccountId: 'account',
        currentAccountId: () => 'account',
        parentId: 'parent',
        relativePath: 'file.txt',
        networkPermitted: () => true,
        verifyParent: () async => true,
        verifyLocal: () async => changed,
      );
      expect(result.recovered, isTrue);
      expect(remote.createRequests, 1);
      final previous = history.values['file.txt']!;
      expect(previous.local!.fingerprint, digest);
      expect(previous.local!.modifiedAt, version.modifiedAt);
      expect(previous.cloud!.fingerprint, digest);
      expect(
        const SyncPlanner().decide(
          direction: SyncDirection.bidirectional,
          local: changed,
          cloud: previous.cloud,
          previous: previous,
        ),
        SyncAction.upload,
      );
      expect(await intents.hasPendingUpload('pair', 'file.txt'), isFalse);
    },
  );

  test(
    'refuses old-version recovery if local is absent or Drive content changed',
    () async {
      remote.dropUploadResponse = true;
      await expectLater(run(), throwsA(anything));
      Future<NewUploadResult> recover(
        Future<FileVersion?> Function() inspect,
      ) => upload.recoverUploadedVersion(
        pairId: 'pair',
        expectedAccountId: 'account',
        currentAccountId: () => 'account',
        parentId: 'parent',
        relativePath: 'file.txt',
        networkPermitted: () => true,
        verifyParent: () async => true,
        verifyLocal: inspect,
      );
      await expectLater(recover(() async => null), throwsStateError);
      remote.checksum = 'a' * 64;
      await expectLater(recover(() async => version), throwsStateError);
      expect(history.values, isEmpty);
      expect(await intents.hasPendingUpload('pair', 'file.txt'), isTrue);
      expect(remote.createRequests, 1);
    },
  );

  test(
    'old-version recovery refuses changing local content and legacy timestamps',
    () async {
      remote.dropUploadResponse = true;
      await expectLater(run(), throwsA(anything));
      var inspections = 0;
      Future<NewUploadResult> recover(
        Future<FileVersion?> Function() inspect,
      ) => upload.recoverUploadedVersion(
        pairId: 'pair',
        expectedAccountId: 'account',
        currentAccountId: () => 'account',
        parentId: 'parent',
        relativePath: 'file.txt',
        networkPermitted: () => true,
        verifyParent: () async => true,
        verifyLocal: inspect,
      );
      await expectLater(
        recover(() async {
          inspections++;
          return inspections == 1
              ? version
              : FileVersion(
                  fingerprint: 'a' * 64,
                  modifiedAt: DateTime.utc(2026),
                );
        }),
        throwsStateError,
      );
      expect(history.values, isEmpty);
      intents.dates['pair/file.txt'] = null;
      await expectLater(recover(() async => version), throwsStateError);
      expect(history.values, isEmpty);
      expect(await intents.hasPendingUpload('pair', 'file.txt'), isTrue);
      expect(remote.createRequests, 1);
    },
  );

  test(
    'old-version recovery stops if the account changes before saving',
    () async {
      remote.dropUploadResponse = true;
      await expectLater(run(), throwsA(anything));
      var account = 'account';
      var checks = 0;
      await expectLater(
        upload.recoverUploadedVersion(
          pairId: 'pair',
          expectedAccountId: 'account',
          currentAccountId: () => account,
          parentId: 'parent',
          relativePath: 'file.txt',
          networkPermitted: () => true,
          verifyParent: () async => true,
          verifyLocal: () async {
            if (++checks == 2) account = 'another';
            return version;
          },
        ),
        throwsStateError,
      );
      expect(history.values, isEmpty);
      expect(await intents.hasPendingUpload('pair', 'file.txt'), isTrue);
      expect(remote.createRequests, 1);
      expect(guard.held, isFalse);
    },
  );

  test(
    'cleanup failure preserves a successful baseline and pending intent',
    () async {
      intents.failFinish = true;
      final result = await run();
      expect(result.cleanupPending, isTrue);
      expect(history.values['file.txt']!.local!.fingerprint, digest);
      expect(remote.createRequests, 1);
      expect(await intents.hasPendingUpload('pair', 'file.txt'), isTrue);
      intents.failFinish = false;
      await upload.recoverCompletedCleanup(
        pairId: 'pair',
        expectedAccountId: 'account',
        currentAccountId: () => 'account',
        parentId: 'parent',
        relativePath: 'file.txt',
        networkPermitted: () => true,
        verifyParent: () async => true,
      );
      expect(await intents.hasPendingUpload('pair', 'file.txt'), isFalse);
      expect(history.values['file.txt']!.local!.fingerprint, digest);
      expect(remote.createRequests, 1);
    },
  );

  test(
    'cleanup recovery refuses a different intent or missing baseline',
    () async {
      remote.dropUploadResponse = true;
      await expectLater(run(), throwsA(anything));
      Future<void> recover() => upload.recoverCompletedCleanup(
        pairId: 'pair',
        expectedAccountId: 'account',
        currentAccountId: () => 'account',
        parentId: 'parent',
        relativePath: 'file.txt',
        networkPermitted: () => true,
        verifyParent: () async => true,
      );
      await expectLater(recover(), throwsStateError);
      history.values['file.txt'] = PreviousVersions(
        local: FileVersion(
          fingerprint: 'a' * 64,
          modifiedAt: DateTime.utc(2025),
        ),
        cloud: FileVersion(
          fingerprint: 'a' * 64,
          modifiedAt: DateTime.utc(2025),
        ),
      );
      await expectLater(recover(), throwsStateError);
      expect(await intents.hasPendingUpload('pair', 'file.txt'), isTrue);
      expect(guard.held, isFalse);
      expect(remote.createRequests, 1);
    },
  );

  test(
    'selected folder disappearing after upload leaves recovery data and history intact',
    () async {
      remote.removeParentAfterUpload = true;
      final resolver = DriveFolderPath(upload.lookup);
      await expectLater(
        run(
          verifyParent: () async =>
              await resolver.resolveVerified(
                rootId: 'parent',
                relativePath: '',
                networkPermitted: () => true,
              ) ==
              'parent',
        ),
        throwsFormatException,
      );
      expect(remote.uploaded, isTrue);
      expect(history.values, isEmpty);
      expect(guard.held, isFalse);
      final identity = newUploadIdentity(
        'pair',
        'account',
        'parent',
        'file.txt',
        digest,
      );
      expect(await upload.ids.findReserved(identity), 'file-id');
    },
  );

  test(
    'keeps the reserved ID when Drive rejects an expired-session retry',
    () async {
      final identity = newUploadIdentity(
        'pair',
        'account',
        'parent',
        'file.txt',
        digest,
      );
      await upload.ids.reserve(identity, networkPermitted: () => true);
      await upload.uploader.sessions.save(
        identity,
        Uri.parse('https://www.googleapis.com/upload/session'),
      );
      remote.expireSession = true;
      remote.rejectCreate = true;
      await expectLater(run(), throwsStateError);
      expect(remote.createRequests, 1);
      expect(await upload.ids.findReserved(identity), 'file-id');
      expect(history.values, isEmpty);
    },
  );
  test('uploads a new file and records only verified versions', () async {
    final result = await run();
    expect(result.fileId, 'file-id');
    expect(result.recovered, isFalse);
    expect(history.values['file.txt']!.cloud!.fingerprint, digest);
    expect(vault.values, isEmpty);
    expect(guard.held, isFalse);
  });
  test(
    'account change during upload prevents history and preserves recovery',
    () async {
      var account = 'account';
      var checks = 0;
      await expectLater(
        run(
          account: () => account,
          verify: () async {
            checks++;
            if (checks == 2) account = 'other';
            return version;
          },
        ),
        throwsStateError,
      );
      expect(remote.uploaded, isTrue);
      expect(history.values, isEmpty);
      expect(vault.values, isNotEmpty);
      expect(guard.held, isFalse);
    },
  );
  test('account change during final history read prevents recording', () async {
    var account = 'account';
    var reads = 0;
    history.onLoad = () {
      reads++;
      if (reads == 2) account = 'other';
    };
    await expectLater(run(account: () => account), throwsStateError);
    expect(remote.uploaded, isTrue);
    expect(history.values, isEmpty);
    expect(vault.values, isNotEmpty);
  });
  test(
    'restarts using the same ID when the session expires during a chunk',
    () async {
      remote.expireChunk = true;
      await run();
      expect(remote.createRequests, 2);
      expect(remote.uploaded, isTrue);
      expect(history.values['file.txt']!.cloud!.fingerprint, digest);
    },
  );
  test('restarts an expired session using the same reserved ID', () async {
    final identity = newUploadIdentity(
      'pair',
      'account',
      'parent',
      'file.txt',
      digest,
    );
    await upload.ids.reserve(identity, networkPermitted: () => true);
    await upload.uploader.sessions.save(
      identity,
      Uri.parse('https://www.googleapis.com/upload/session'),
    );
    remote.expireSession = true;
    await run();
    expect(remote.createRequests, 1);
    expect(remote.uploaded, isTrue);
    expect(history.values['file.txt']!.cloud!.fingerprint, digest);
    expect(vault.values, isEmpty);
  });
  test(
    'reconciles an expired session when its file appears after the first lookup',
    () async {
      final identity = newUploadIdentity(
        'pair',
        'account',
        'parent',
        'file.txt',
        digest,
      );
      await upload.ids.reserve(identity, networkPermitted: () => true);
      await upload.uploader.sessions.save(
        identity,
        Uri.parse('https://www.googleapis.com/upload/session'),
      );
      remote.expireSession = true;
      remote.onExpire = () => remote.uploaded = true;
      final result = await run();
      expect(result.recovered, isTrue);
      expect(remote.createRequests, 0);
      expect(history.values.containsKey('file.txt'), isTrue);
    },
  );
  test(
    'does not restart an expired session when a collision appears',
    () async {
      final identity = newUploadIdentity(
        'pair',
        'account',
        'parent',
        'file.txt',
        digest,
      );
      await upload.ids.reserve(identity, networkPermitted: () => true);
      await upload.uploader.sessions.save(
        identity,
        Uri.parse('https://www.googleapis.com/upload/session'),
      );
      remote.expireSession = true;
      remote.onExpire = () => remote.collision = true;
      await expectLater(run(), throwsStateError);
      expect(remote.createRequests, 0);
      expect(history.values, isEmpty);
      expect(await upload.uploader.sessions.load(identity), isNotNull);
    },
  );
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
      currentAccountId: () => 'account',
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
        currentAccountId: () => 'account',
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
    expect(await intents.hasPendingUpload('pair', 'file.txt'), isFalse);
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
  test(
    'retains the expired session if the local file changes before retry',
    () async {
      final identity = newUploadIdentity(
        'pair',
        'account',
        'parent',
        'file.txt',
        digest,
      );
      await upload.ids.reserve(identity, networkPermitted: () => true);
      await upload.uploader.sessions.save(
        identity,
        Uri.parse('https://www.googleapis.com/upload/session'),
      );
      remote.expireSession = true;
      var checks = 0;
      await expectLater(
        run(
          verify: () async => ++checks == 1
              ? version
              : FileVersion(
                  fingerprint: 'f' * 64,
                  modifiedAt: DateTime.utc(2026),
                ),
        ),
        throwsStateError,
      );
      expect(remote.createRequests, 0);
      expect(await upload.uploader.sessions.load(identity), isNotNull);
      expect(history.values, isEmpty);
    },
  );
}

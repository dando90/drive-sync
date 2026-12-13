import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drivesync/drive/drive_download.dart';
import 'package:drivesync/drive/drive_checksum_resolver.dart';
import 'package:drivesync/drive/drive_download_source_verifier.dart';
import 'package:drivesync/drive/drive_lookup.dart';
import 'package:drivesync/drive/drive_recovery_inspector.dart';
import 'package:drivesync/platform/journaled_new_file_download.dart';
import 'package:drivesync/platform/sqlite_local_directory_journal.dart';
import 'package:drivesync/platform/private_download_stage.dart';
import 'package:drivesync/platform/sqlite_download_journal.dart';
import 'package:drivesync/platform/sqlite_sync_history.dart';
import 'package:drivesync/ports/new_file_destination.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'new_file_upload_test.dart' show MemoryGuard, Remote;
import 'sqlite_new_file_publication_test.dart' show SimulatedDestination;

class NetworkChangingDestination extends SimulatedDestination {
  bool allowed = true;
  @override
  Future<DestinationFile?> inspect(String root, String path) async {
    allowed = false;
    return super.inspect(root, path);
  }
}

void main() {
  sqfliteFfiInit();
  late Database db;
  late Directory directory;
  late SqliteDownloadJournal journal;
  late SimulatedDestination destination;
  late PrivateDownloadStage buffer;
  late DownloadPublication intent;
  late DownloadPublicationSource source;
  late MemoryGuard guard;
  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await SqliteSyncHistory.createSchema(db);
    journal = SqliteDownloadJournal(db);
    directory = await Directory.systemTemp.createTemp('journaled-download-');
    destination = SimulatedDestination();
    guard = MemoryGuard();
    final digest = sha256.convert([97, 98, 99]).toString();
    final identity = DownloadStageIdentity(
      pairId: 'pair',
      accountId: 'account',
      remoteId: 'remote',
      fingerprint: digest,
      size: 3,
      destinationRoot: 'root',
      destinationPath: 'file.txt',
    );
    buffer = PrivateDownloadStage(directory: directory, identity: identity);
    intent = DownloadPublication(
      pairId: 'pair',
      path: 'file.txt',
      operationId: 'b' * 32,
      stageKey: identity.key,
      rootId: 'root',
      phase: 'prepared',
    );
    source = DownloadPublicationSource(
      accountId: 'account',
      sourceId: 'remote',
      sourceRoot: 'remote-root',
      sourceParent: 'parent',
      fingerprint: digest,
      size: 3,
      modifiedAt: DateTime.utc(2025),
    );
  });
  tearDown(() async {
    await db.close();
    await directory.delete(recursive: true);
  });

  Future<void> run(
    http.Client client, {
    Future<void> Function()? verify,
    bool Function()? allowed,
    String? Function()? account,
  }) =>
      JournaledNewFileDownload(
        guard: guard,
        journal: journal,
        destinationForLease: (_) => destination,
        downloader: DriveDownload(client: client, headers: () async => {}),
      ).run(
        intent: intent,
        source: source,
        currentAccountId: account ?? () => 'account',
        buffer: buffer,
        permitted: allowed ?? () => true,
        verifyRemote: verify ?? () async {},
      );

  test(
    'does not start while a local directory creation needs recovery',
    () async {
      await SqliteLocalDirectoryJournal(db).begin(
        LocalDirectoryCreation(
          pairId: 'pair',
          path: 'folder',
          rootId: 'root',
          operationId: 'f' * 32,
          phase: 'creating',
        ),
      );
      await expectLater(
        run(
          MockClient(
            (_) async => throw StateError('unexpected network request'),
          ),
        ),
        throwsStateError,
      );
      expect(await journal.load('pair', 'file.txt'), isNull);
      expect(guard.held, isFalse);
    },
  );

  test(
    'binds destination to the acquired lease and releases it on failure',
    () async {
      var called = false;
      final operation = JournaledNewFileDownload(
        guard: guard,
        journal: journal,
        destinationForLease: (lease) {
          called = true;
          expect(guard.held, isTrue);
          throw StateError('destination unavailable');
        },
        downloader: DriveDownload(
          client: MockClient(
            (_) async => throw StateError('unexpected network request'),
          ),
          headers: () async => {},
        ),
      );
      await expectLater(
        operation.run(
          intent: intent,
          source: source,
          currentAccountId: () => 'account',
          buffer: buffer,
          permitted: () => true,
          verifyRemote: () async {},
        ),
        throwsStateError,
      );
      expect(called, isTrue);
      expect(guard.held, isFalse);
      expect(await journal.load('pair', 'file.txt'), isNull);
    },
  );

  test(
    'recovers interrupted download and append before recording history',
    () async {
      await expectLater(
        run(MockClient((_) async => http.Response.bytes([97, 98], 200))),
        throwsStateError,
      );
      expect(await buffer.length(), 2);
      expect((await journal.load('pair', 'file.txt'))!.phase, 'prepared');
      destination.interruptAppend = true;
      await expectLater(
        run(
          MockClient((request) async {
            expect(request.headers['range'], 'bytes=2-');
            return http.Response.bytes(
              [99],
              206,
              headers: {'content-range': 'bytes 2-2/3'},
            );
          }),
        ),
        throwsStateError,
      );
      expect(destination.bytes, [97]);
      expect((await journal.load('pair', 'file.txt'))!.phase, 'created');
      expect(await SqliteSyncHistory(db).load('pair'), isEmpty);
      destination.interruptAppend = false;
      await run(
        MockClient((_) async => throw StateError('unexpected network request')),
      );
      expect(destination.bytes, [97, 98, 99]);
      expect(destination.createCalls, 1);
      expect(await journal.load('pair', 'file.txt'), isNull);
      expect(
        (await SqliteSyncHistory(
          db,
        ).load('pair'))['file.txt']!.local!.fingerprint,
        source.fingerprint,
      );
      expect(await buffer.length(), 3);
    },
  );

  test(
    'retries a corrupt private download without touching the destination',
    () async {
      await buffer.append(Uint8List.fromList([0, 0]));
      await expectLater(
        run(
          MockClient((request) async {
            expect(request.headers['range'], 'bytes=2-');
            return http.Response.bytes(
              [99],
              206,
              headers: {'content-range': 'bytes 2-2/3'},
            );
          }),
        ),
        throwsA(isA<InvalidDownloadBuffer>()),
      );
      expect(await buffer.length(), 0);
      expect(destination.createCalls, 0);
      expect((await journal.load('pair', 'file.txt'))!.phase, 'prepared');
      await run(
        MockClient((request) async {
          expect(request.headers['range'], isNull);
          return http.Response.bytes([97, 98, 99], 200);
        }),
      );
      expect(destination.bytes, [97, 98, 99]);
      expect(destination.createCalls, 1);
    },
  );

  test(
    'network loss during destination inspection prevents remote verification',
    () async {
      final target = NetworkChangingDestination();
      destination = target;
      var checks = 0;
      await expectLater(
        run(
          MockClient((_) async => throw StateError('unexpected')),
          allowed: () => target.allowed,
          verify: () async {
            checks++;
          },
        ),
        throwsStateError,
      );
      expect(checks, 0);
      expect(await journal.load('pair', 'file.txt'), isNull);
    },
  );

  test('existing destination is preserved and no intent is created', () async {
    destination.bytes = [42];
    await expectLater(
      run(MockClient((_) async => throw StateError('unexpected'))),
      throwsStateError,
    );
    expect(destination.bytes, [42]);
    expect(await journal.load('pair', 'file.txt'), isNull);
  });

  test('account change during transfer prevents publication', () async {
    var account = 'account';
    await expectLater(
      run(
        MockClient((_) async {
          account = 'other';
          return http.Response.bytes([97, 98, 99], 200);
        }),
        account: () => account,
      ),
      throwsStateError,
    );
    expect(destination.createCalls, 0);
    expect((await journal.load('pair', 'file.txt'))!.phase, 'prepared');
    expect(await SqliteSyncHistory(db).load('pair'), isEmpty);
  });

  test(
    'lost creation response never causes automatic second creation',
    () async {
      destination.loseCreateResponse = true;
      final client = MockClient(
        (_) async => http.Response.bytes([97, 98, 99], 200),
      );
      await expectLater(run(client), throwsStateError);
      expect((await journal.load('pair', 'file.txt'))!.phase, 'creating');
      destination.loseCreateResponse = false;
      await expectLater(run(client), throwsStateError);
      expect(destination.createCalls, 1);
      expect(await SqliteSyncHistory(db).load('pair'), isEmpty);
    },
  );

  test(
    'a destination changed during final remote check is not recorded',
    () async {
      await expectLater(
        run(
          MockClient((_) async => http.Response.bytes([97, 98, 99], 200)),
          verify: () async {
            if ((await journal.load('pair', 'file.txt'))?.phase ==
                'published') {
              destination.bytes = [42];
            }
          },
        ),
        throwsStateError,
      );
      expect(destination.bytes, [42]);
      expect((await journal.load('pair', 'file.txt'))!.phase, 'published');
      expect(await SqliteSyncHistory(db).load('pair'), isEmpty);
    },
  );

  test(
    'uses the Drive identity verifier throughout the journaled download',
    () async {
      final remote = Remote()..uploaded = true;
      var account = 'account';
      final client = MockClient((request) async {
        if (request.url.queryParameters['alt'] == 'media') {
          return http.Response.bytes([97, 98, 99], 200);
        }
        final copy = http.Request(request.method, request.url)
          ..headers.addAll(request.headers);
        return http.Response.fromStream(await remote.client.send(copy));
      });
      Future<Map<String, String>> headers() async => {};
      final verifier = DriveDownloadSourceVerifier(
        inspector: DriveRecoveryInspector(
          lookup: DriveLookup(
            client: client,
            headers: headers,
            networkPermitted: () => true,
          ),
          checksum: DriveChecksumResolver(client: client, headers: headers),
          permitted: () => true,
        ),
        currentAccountId: () => account,
        permitted: () => true,
      );
      final identity = DownloadStageIdentity(
        pairId: 'pair',
        accountId: 'account',
        remoteId: 'file-id',
        fingerprint: sha256.convert([97, 98, 99]).toString(),
        size: 3,
        destinationRoot: 'root',
        destinationPath: 'file.txt',
      );
      final intent = DownloadPublication(
        pairId: 'pair',
        path: 'file.txt',
        operationId: 'c' * 32,
        stageKey: identity.key,
        rootId: 'root',
        phase: 'prepared',
      );
      final source = DownloadPublicationSource(
        accountId: 'account',
        sourceId: 'file-id',
        sourceRoot: 'parent',
        sourceParent: 'parent',
        fingerprint: identity.fingerprint,
        size: 3,
        modifiedAt: DateTime.utc(2025),
      );
      destination.modifyDuringAppend = false;
      Future<void> verify() => verifier.verify(
        accountId: source.accountId,
        root: source.sourceRoot,
        parentId: source.sourceParent,
        path: intent.path,
        fileId: source.sourceId,
        size: source.size,
        version: versionFrom(source),
      );
      await JournaledNewFileDownload(
        guard: guard,
        journal: journal,
        destinationForLease: (_) => destination,
        downloader: DriveDownload(client: client, headers: headers),
      ).run(
        intent: intent,
        source: source,
        currentAccountId: () => account,
        buffer: PrivateDownloadStage(directory: directory, identity: identity),
        permitted: () => true,
        verifyRemote: verify,
      );
      expect(destination.bytes, [97, 98, 99]);
      expect(await journal.load('pair', 'file.txt'), isNull);
      expect(
        (await SqliteSyncHistory(db).load('pair')).containsKey('file.txt'),
        isTrue,
      );
    },
  );
}

FileVersion versionFrom(DownloadPublicationSource source) =>
    FileVersion(fingerprint: source.fingerprint, modifiedAt: source.modifiedAt);

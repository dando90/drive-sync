import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drivesync/drive/drive_download.dart';
import 'package:drivesync/platform/private_download_stage.dart';
import 'package:drivesync/platform/sqlite_download_journal.dart';
import 'package:drivesync/platform/sqlite_download_recovery.dart';
import 'package:drivesync/platform/sqlite_new_file_publication.dart';
import 'package:drivesync/platform/sqlite_sync_history.dart';
import 'package:drivesync/ports/new_file_destination.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:drivesync/sync/recover_published_download.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'new_file_upload_test.dart' show MemoryGuard;

class SimulatedDestination implements NewFileDestination {
  List<int>? bytes;
  int createCalls = 0;
  bool loseCreateResponse = false;
  bool interruptAppend = false;
  bool modifyDuringAppend = false;
  bool raceBeforeCreate = false;
  bool changeStageDuringAppend = false;
  String id = 'file-id';
  DestinationFile snapshot() => DestinationFile(
    id: id,
    root: 'root',
    path: 'file.txt',
    size: bytes!.length,
    version: FileVersion(
      fingerprint: sha256.convert(bytes!).toString(),
      modifiedAt: DateTime.utc(2025),
    ),
  );
  @override
  Future<DestinationFile?> inspect(String root, String path) async =>
      bytes == null ? null : snapshot();
  @override
  Future<DestinationFile> createNew(String root, String path) async {
    createCalls++;
    if (raceBeforeCreate) bytes = [42];
    if (bytes != null) throw StateError('already exists');
    bytes = [];
    if (loseCreateResponse) throw StateError('lost response');
    return snapshot();
  }

  @override
  Future<void> appendVerified(DestinationFile file, File verifiedSource) async {
    final source = await verifiedSource.readAsBytes();
    if (file.id != id || bytes == null || bytes!.length > source.length) {
      throw StateError('changed');
    }
    for (var i = 0; i < bytes!.length; i++) {
      if (bytes![i] != source[i]) throw StateError('prefix changed');
    }
    if (interruptAppend) {
      bytes!.add(source[bytes!.length]);
      throw StateError('interrupted');
    }
    bytes!.addAll(source.skip(bytes!.length));
    if (modifyDuringAppend) bytes!.add(99);
    if (changeStageDuringAppend) await verifiedSource.writeAsBytes([1, 2, 3]);
  }
}

class PublicationJournal extends SqliteDownloadJournal {
  PublicationJournal(super.database);
  void Function()? afterCreating;

  @override
  Future<void> advance({
    required DownloadPublication current,
    required String nextPhase,
    String? documentId,
  }) async {
    await super.advance(
      current: current,
      nextPhase: nextPhase,
      documentId: documentId,
    );
    if (nextPhase == 'creating') afterCreating?.call();
  }
}

void main() {
  sqfliteFfiInit();
  late Database db;
  late Directory dir;
  late File stage;
  late PublicationJournal journal;
  late SimulatedDestination destination;
  late SqliteNewFilePublication publisher;
  late String digest;
  var allowed = true;
  var remoteChanged = false;
  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await SqliteSyncHistory.createSchema(db);
    journal = PublicationJournal(db);
    dir = await Directory.systemTemp.createTemp('publish-test-');
    stage = File('${dir.path}/stage');
    await stage.writeAsBytes([97, 98, 99]);
    digest = sha256.convert([97, 98, 99]).toString();
    final pending = DownloadPublication(
      pairId: 'pair',
      path: 'file.txt',
      operationId: 'b' * 32,
      stageKey: DownloadStageIdentity(
        pairId: 'pair',
        accountId: 'account',
        remoteId: 'remote',
        fingerprint: digest,
        size: 3,
        destinationRoot: 'root',
        destinationPath: 'file.txt',
      ).key,
      rootId: 'root',
      phase: 'prepared',
    );
    await journal.prepareRecoverable(
      pending,
      DownloadPublicationSource(
        accountId: 'account',
        sourceId: 'remote',
        sourceRoot: 'remote-root',
        sourceParent: 'remote-parent',
        fingerprint: digest,
        size: 3,
        modifiedAt: DateTime.utc(2025),
      ),
    );
    destination = SimulatedDestination();
    publisher = SqliteNewFilePublication(
      journal: journal,
      destination: destination,
    );
    allowed = true;
    remoteChanged = false;
  });
  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });
  Future<void> publish() => publisher.publish(
    pairId: 'pair',
    path: 'file.txt',
    accountId: 'account',
    verifiedSource: stage,
    permitted: () => allowed,
    verifyRemote: () async {
      if (remoteChanged) throw StateError('remote changed');
    },
  );

  test(
    'can retry when permission is lost before dispatching creation',
    () async {
      journal.afterCreating = () => allowed = false;
      await expectLater(publish(), throwsStateError);
      expect(destination.createCalls, 0);
      expect((await journal.load('pair', 'file.txt'))!.phase, 'prepared');

      journal.afterCreating = null;
      allowed = true;
      await publish();
      expect(destination.createCalls, 1);
      expect(destination.bytes, [97, 98, 99]);
      expect((await journal.load('pair', 'file.txt'))!.phase, 'published');
    },
  );

  test(
    'resumes download and publication using the same private buffer and journal',
    () async {
      final identity = DownloadStageIdentity(
        pairId: 'pair',
        accountId: 'account',
        remoteId: 'remote',
        fingerprint: digest,
        size: 3,
        destinationRoot: 'root',
        destinationPath: 'file.txt',
      );
      PrivateDownloadStage buffer() =>
          PrivateDownloadStage(directory: dir, identity: identity);
      Future<void> download(http.Client client) =>
          DriveDownload(
            client: client,
            headers: () async => {},
          ).downloadToBuffer(
            fileId: 'remote',
            expectedSize: 3,
            sha256: digest,
            buffer: buffer(),
            networkPermitted: () => true,
            verifyRemote: () async {},
          );

      await expectLater(
        download(MockClient((_) async => http.Response.bytes([97, 98], 200))),
        throwsStateError,
      );
      expect(await buffer().length(), 2);
      await download(
        MockClient((request) async {
          expect(request.headers['range'], 'bytes=2-');
          return http.Response.bytes(
            [99],
            206,
            headers: {'content-range': 'bytes 2-2/3'},
          );
        }),
      );
      Future<void> publishBuffer() => buffer().withVerifiedFile(
        (file) => publisher.publish(
          pairId: 'pair',
          path: 'file.txt',
          accountId: 'account',
          verifiedSource: file,
          permitted: () => true,
          verifyRemote: () async {},
        ),
      );
      destination.interruptAppend = true;
      await expectLater(publishBuffer(), throwsStateError);
      expect(destination.bytes, [97]);
      expect((await journal.load('pair', 'file.txt'))!.phase, 'created');
      destination.interruptAppend = false;
      await publishBuffer();
      expect(destination.bytes, [97, 98, 99]);
      expect(destination.createCalls, 1);
      expect((await journal.load('pair', 'file.txt'))!.phase, 'published');
      expect(await SqliteSyncHistory(db).load('pair'), isEmpty);
      expect(await buffer().length(), 3);
    },
  );

  test(
    'creates a new file and records publication without recording history',
    () async {
      await publish();
      expect(destination.bytes, [97, 98, 99]);
      expect((await journal.load('pair', 'file.txt'))!.phase, 'published');
      expect(await SqliteSyncHistory(db).load('pair'), isEmpty);
      await publish();
      expect(destination.createCalls, 1);
    },
  );
  test('verified publication can be reconciled into history', () async {
    await publish();
    await SqliteDownloadRecovery(journal: journal, guard: MemoryGuard()).run(
      pairId: 'pair',
      path: 'file.txt',
      currentAccountId: () => 'account',
      permitted: () => true,
      inspectLocal: (_) async {
        final item = destination.snapshot();
        return RecoveredFile(
          id: item.id,
          size: item.size,
          version: item.version,
        );
      },
      inspectRemote: (_) async => RecoveredFile(
        id: 'remote',
        size: 3,
        version: FileVersion(
          fingerprint: digest,
          modifiedAt: DateTime.utc(2025),
        ),
      ),
    );
    expect(await journal.load('pair', 'file.txt'), isNull);
    expect(
      (await SqliteSyncHistory(
        db,
      ).load('pair'))['file.txt']!.local!.fingerprint,
      digest,
    );
  });
  test('existing destination is never opened or replaced', () async {
    destination.bytes = [5];
    await expectLater(publish(), throwsStateError);
    expect(destination.bytes, [5]);
    expect(destination.createCalls, 0);
    expect((await journal.load('pair', 'file.txt'))!.phase, 'prepared');
  });
  test('exclusive creation rejects a file created after preflight', () async {
    destination.raceBeforeCreate = true;
    await expectLater(publish(), throwsStateError);
    expect(destination.bytes, [42]);
    expect((await journal.load('pair', 'file.txt'))!.phase, 'creating');
    expect(await SqliteSyncHistory(db).load('pair'), isEmpty);
  });
  test(
    'lost create response blocks retry instead of making a duplicate',
    () async {
      destination.loseCreateResponse = true;
      await expectLater(publish(), throwsStateError);
      await expectLater(publish(), throwsStateError);
      expect(destination.createCalls, 1);
      expect((await journal.load('pair', 'file.txt'))!.phase, 'creating');
    },
  );
  test('resumes an interrupted append only with matching prefix', () async {
    destination.interruptAppend = true;
    await expectLater(publish(), throwsStateError);
    expect(destination.bytes, [97]);
    destination.interruptAppend = false;
    await publish();
    expect(destination.bytes, [97, 98, 99]);
    expect(destination.createCalls, 1);
  });
  test(
    'stops without changing a partial file modified by another process',
    () async {
      destination.interruptAppend = true;
      await expectLater(publish(), throwsStateError);
      destination.interruptAppend = false;
      destination.bytes![0] = 100;
      await expectLater(publish(), throwsStateError);
      expect(destination.bytes, [100]);
      expect((await journal.load('pair', 'file.txt'))!.phase, 'created');
    },
  );
  test(
    'rejects concurrent extra bytes and does not record completion',
    () async {
      destination.modifyDuringAppend = true;
      await expectLater(publish(), throwsStateError);
      expect(destination.bytes, [97, 98, 99, 99]);
      expect((await journal.load('pair', 'file.txt'))!.phase, 'created');
    },
  );
  test('denied network or changed source prevents creation', () async {
    allowed = false;
    await expectLater(publish(), throwsStateError);
    allowed = true;
    remoteChanged = true;
    await expectLater(publish(), throwsStateError);
    expect(destination.createCalls, 0);
  });
  test('modified staging file cannot advance publication', () async {
    destination.changeStageDuringAppend = true;
    await expectLater(publish(), throwsStateError);
    expect((await journal.load('pair', 'file.txt'))!.phase, 'created');
    expect(await SqliteSyncHistory(db).load('pair'), isEmpty);
  });
}

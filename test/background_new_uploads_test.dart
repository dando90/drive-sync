import 'dart:async';

import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/drive/background_new_uploads.dart';
import 'package:drivesync/ports/download_recovery.dart';
import 'package:drivesync/sync/pending_download_guard.dart';
import 'package:drivesync/sync/background_sync_runner.dart';
import 'package:drivesync/sync/storage.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';

import 'new_file_upload_service_test.dart' show TestAuth, TestFolders;
import 'new_file_upload_test.dart'
    show MemoryGuard, MemoryVault, Remote, version;
import 'recognize_matching_widget_test.dart' show PreviewHistory;
import 'background_sync_runner_test.dart' show TestAccount, TestAuthorization;

class Folders extends TestFolders {
  bool emptyDirectory = false;
  @override
  Future<LocalSnapshot> scan(String treeUri) async => LocalSnapshot(
    files: [StoredFile(path: 'file.txt', version: version)],
    directories: emptyDirectory ? ['empty'] : [],
  );
}

class History extends PreviewHistory {
  bool pending = false;
  @override
  Future<List<PendingDownload>> pendingDownloads(String pairId) async =>
      pending ? [const PendingDownload(path: 'partial', phase: 'created')] : [];
}

void main() {
  const pair = FolderPair(
    id: 'pair',
    localTreeUri: 'local',
    driveFolderId: 'parent',
    driveAccountId: 'account',
    direction: SyncDirection.bidirectional,
  );
  late History history;
  late Folders local;
  late Remote remote;
  late BackgroundNewUploads service;

  setUp(() {
    history = History();
    local = Folders();
    remote = Remote();
    service = BackgroundNewUploads(
      local: local,
      history: history,
      vault: MemoryVault(),
      guard: MemoryGuard(),
      openRecoveryHistory: () async => history,
      client: remote.client,
      auth: TestAuth(),
    );
  });

  test(
    'scans, transfers a new file, and reports unsupported remaining work',
    () async {
      local.emptyDirectory = true;
      await expectLater(
        service.run(pair: pair, permitted: () => true),
        throwsA(
          isA<BackgroundIncomplete>()
              .having((e) => e.uploaded, 'uploaded', 1)
              .having((e) => e.remaining, 'remaining', 1)
              .having((e) => e.cleanupPending, 'cleanupPending', false),
        ),
      );
      expect(
        history.entries['file.txt']!.local!.fingerprint,
        version.fingerprint,
      );
      expect(remote.createRequests, 1);
    },
  );

  test('reports completion when the new upload is the only work', () async {
    final events = <(int, int)>[];
    final result = await service.run(
      pair: pair,
      permitted: () => true,
      onProgress: (completed, total) => events.add((completed, total)),
    );
    expect(result.uploaded, 1);
    expect(result.remaining, 0);
    expect(result.cleanupPending, isFalse);
    expect(events, [(0, 1), (1, 1)]);
  });

  test('pending local recovery prevents scanning and transfers', () async {
    history.pending = true;
    await expectLater(
      service.run(pair: pair, permitted: () => true),
      throwsA(isA<PendingDownloadsExist>()),
    );
    expect(remote.createRequests, 0);
    expect(history.entries, isEmpty);
  });

  test('denied network prevents transfer', () async {
    await expectLater(
      service.run(pair: pair, permitted: () => false),
      throwsStateError,
    );
    expect(remote.createRequests, 0);
    expect(history.entries, isEmpty);
  });

  test('an orphaned pending upload is reported as remaining work', () async {
    await history.prepareUpload(
      pairId: 'pair',
      path: 'missing.txt',
      identityHash: 'id',
      sourceHash: 'source',
    );
    await expectLater(
      service.run(pair: pair, permitted: () => true),
      throwsA(
        isA<BackgroundIncomplete>()
            .having((e) => e.uploaded, 'uploaded', 1)
            .having((e) => e.remaining, 'remaining', 1),
      ),
    );
  });

  test('runner reports incomplete when an empty directory remains', () async {
    local.emptyDirectory = true;
    final events = StreamController<NetworkKind>.broadcast(sync: true);
    addTearDown(events.close);
    final guard = MemoryGuard();
    final runner = BackgroundSyncRunner(
      loadSettings: () async => const SyncSettings(
        defaultNetwork: NetworkPolicy.wifiOnly,
        pairs: [pair],
      ),
      network: () => NetworkKind.wifi,
      networkChanges: events.stream,
      guard: guard,
      authorization: TestAuthorization()..account = TestAccount('account'),
      execute: (pair, account, permitted, scoped) async {
        final batch = BackgroundNewUploads(
          local: local,
          history: history,
          vault: MemoryVault(),
          guard: scoped,
          openRecoveryHistory: () async => history,
          client: remote.client,
          auth: TestAuth(),
        );
        await batch.run(pair: pair, permitted: permitted);
      },
    );
    expect(
      await runner.run('pair', cancelled: () => false),
      BackgroundRunStatus.incomplete,
    );
    expect(remote.createRequests, 1);
    expect(guard.held, isFalse);
  });

  test('transient network loss stops the batch before upload', () async {
    final events = StreamController<NetworkKind>.broadcast(sync: true);
    addTearDown(events.close);
    var network = NetworkKind.wifi;
    final guard = MemoryGuard();
    local.onOpen = () {
      network = NetworkKind.mobile;
      events.add(network);
      network = NetworkKind.wifi;
      events.add(network);
    };
    final runner = BackgroundSyncRunner(
      loadSettings: () async => const SyncSettings(
        defaultNetwork: NetworkPolicy.wifiOnly,
        pairs: [pair],
      ),
      network: () => network,
      networkChanges: events.stream,
      guard: guard,
      authorization: TestAuthorization()..account = TestAccount('account'),
      execute: (pair, account, permitted, scoped) async {
        await BackgroundNewUploads(
          local: local,
          history: history,
          vault: MemoryVault(),
          guard: scoped,
          openRecoveryHistory: () async => history,
          client: remote.client,
          auth: TestAuth(),
        ).run(pair: pair, permitted: permitted);
      },
    );
    expect(
      await runner.run('pair', cancelled: () => false),
      BackgroundRunStatus.interrupted,
    );
    expect(remote.createRequests, 0);
    expect(history.entries, isEmpty);
    expect(guard.held, isFalse);
  });
}

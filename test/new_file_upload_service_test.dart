import 'dart:async';

import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/drive/new_file_upload_service.dart';
import 'package:drivesync/ports/drive_auth.dart';
import 'package:drivesync/ports/download_recovery.dart';
import 'package:drivesync/ports/local_folders.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:drivesync/sync/sync_preview.dart';
import 'package:drivesync/sync/background_sync_runner.dart';
import 'package:drivesync/sync/pending_download_guard.dart';
import 'package:drivesync/sync/upload_source.dart';
import 'package:flutter_test/flutter_test.dart';

import 'new_file_upload_test.dart'
    show
        MemoryGuard,
        MemoryHistory,
        MemoryUploadIntents,
        MemoryVault,
        Remote,
        Source,
        version;
import 'background_sync_runner_test.dart' show TestAccount, TestAuthorization;
import 'recognize_matching_widget_test.dart' show PreviewHistory;

class TestRecoveryHistory extends PreviewHistory {
  bool pending = false;
  @override
  Future<List<PendingDownload>> pendingDownloads(String pairId) async => pending
      ? [const PendingDownload(path: 'unfinished', phase: 'created')]
      : [];
}

class TestFolders extends Fake implements LocalFolders {
  int opens = 0;
  void Function()? onOpen;
  @override
  Future<UploadSource> openSource(
    String treeUri,
    String path,
    FileVersion expected,
  ) async {
    opens++;
    onOpen?.call();
    return Source();
  }

  @override
  Future<FileVersion> inspectRootFile(String treeUri, String name) async =>
      version;
  @override
  Future<FileVersion> inspectRelativeFile(String treeUri, String path) async =>
      version;
}

class TestAuth extends Fake implements DriveAuth {
  @override
  String? accountId = 'account';
  @override
  Future<Map<String, String>> headers() async => {};
}

void main() {
  const pair = FolderPair(
    id: 'pair',
    localTreeUri: 'local',
    driveFolderId: 'parent',
    driveAccountId: 'account',
    direction: SyncDirection.bidirectional,
  );
  late TestFolders local;
  late TestAuth auth;
  late MemoryHistory history;
  late MemoryUploadIntents intents;
  late MemoryGuard guard;
  late TestRecoveryHistory recovery;
  late Remote remote;
  late NewFileUploadService service;
  setUp(() {
    local = TestFolders();
    auth = TestAuth();
    history = MemoryHistory();
    intents = MemoryUploadIntents();
    guard = MemoryGuard();
    recovery = TestRecoveryHistory();
    remote = Remote();
    service = NewFileUploadService(
      local: local,
      history: history,
      intents: intents,
      vault: MemoryVault(),
      guard: guard,
      openRecoveryHistory: () async => recovery,
      client: remote.client,
      auth: auth,
    );
  });
  PreviewItem item(String path) => PreviewItem(
    path: path,
    action: SyncAction.upload,
    newRemoteFile: true,
    localVersion: version,
  );

  test('uploads a verified new file and records its baseline', () async {
    expect(
      await service.upload(
        pair: pair,
        item: item('file.txt'),
        permitted: () => true,
      ),
      isFalse,
    );
    expect(remote.createRequests, 1);
    expect(history.values['file.txt']!.local!.fingerprint, version.fingerprint);
    expect(guard.held, isFalse);
  });

  test('rejects invalid paths before opening or creating any folder', () async {
    await expectLater(
      service.upload(
        pair: pair,
        item: item('../file.txt'),
        permitted: () => true,
      ),
      throwsFormatException,
    );
    expect(local.opens, 0);
    expect(remote.createRequests, 0);
    expect(history.values, isEmpty);
  });

  test('stops if account changes while opening the local source', () async {
    local.onOpen = () => auth.accountId = 'other';
    await expectLater(
      service.upload(pair: pair, item: item('file.txt'), permitted: () => true),
      throwsStateError,
    );
    expect(remote.createRequests, 0);
    expect(history.values, isEmpty);
    expect(guard.held, isFalse);
  });

  test('refuses upload in the download-only direction', () async {
    const reverse = FolderPair(
      id: 'pair',
      localTreeUri: 'local',
      driveFolderId: 'parent',
      driveAccountId: 'account',
      direction: SyncDirection.cloudToLocal,
    );
    await expectLater(
      service.upload(
        pair: reverse,
        item: item('file.txt'),
        permitted: () => true,
      ),
      throwsStateError,
    );
    expect(local.opens, 0);
    expect(remote.createRequests, 0);
  });

  test(
    'pending local recovery prevents creating remote folders or files',
    () async {
      recovery.pending = true;
      await expectLater(
        service.upload(
          pair: pair,
          item: item('folder/file.txt'),
          permitted: () => true,
        ),
        throwsA(isA<PendingDownloadsExist>()),
      );
      expect(remote.createRequests, 0);
      expect(history.values, isEmpty);
      expect(guard.held, isFalse);
    },
  );

  test(
    'the background coordinator can reuse the same upload service',
    () async {
      final events = StreamController<NetworkKind>.broadcast(sync: true);
      addTearDown(events.close);
      final runner = BackgroundSyncRunner(
        loadSettings: () async => const SyncSettings(
          defaultNetwork: NetworkPolicy.wifiOnly,
          pairs: [pair],
        ),
        network: () => NetworkKind.wifi,
        networkChanges: events.stream,
        guard: guard,
        authorization: TestAuthorization()..account = TestAccount('account'),
        execute: (current, _, allowed, scoped) async {
          final operation = NewFileUploadService(
            local: local,
            history: history,
            intents: intents,
            vault: MemoryVault(),
            guard: scoped,
            openRecoveryHistory: () async => recovery,
            client: remote.client,
            auth: auth,
          );
          await operation.upload(
            pair: current,
            item: item('file.txt'),
            permitted: allowed,
          );
        },
      );
      expect(
        await runner.run('pair', cancelled: () => false),
        BackgroundRunStatus.completed,
      );
      expect(remote.createRequests, 1);
      expect(
        history.values['file.txt']!.local!.fingerprint,
        version.fingerprint,
      );
      expect(guard.held, isFalse);
    },
  );
}

import 'package:drivesync/drive/drive_checksum_resolver.dart';
import 'package:drivesync/drive/drive_lookup.dart';
import 'package:drivesync/drive/drive_recovery_inspector.dart';
import 'package:drivesync/platform/android_recovery_inspector.dart';
import 'package:drivesync/platform/android_tree_scanner.dart';
import 'package:drivesync/platform/private_download_stage.dart';
import 'package:drivesync/platform/sqlite_download_journal.dart';
import 'package:drivesync/platform/sqlite_sync_history.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'new_file_upload_test.dart' show MemoryGuard, Remote, digest, version;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  const channel = MethodChannel('test/full-recovery');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('recovers published file through real adapters and SQLite', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    try {
      await SqliteSyncHistory.createSchema(db);
      final journal = SqliteDownloadJournal(db);
      const root = 'content://provider/tree/root';
      var pending = DownloadPublication(
        pairId: 'pair',
        path: 'file.txt',
        operationId: 'a' * 32,
        stageKey: DownloadStageIdentity(
          pairId: 'pair',
          accountId: 'account',
          remoteId: 'file-id',
          fingerprint: digest,
          size: 3,
          destinationRoot: root,
          destinationPath: 'file.txt',
        ).key,
        rootId: root,
        phase: 'prepared',
      );
      await journal.prepareRecoverable(
        pending,
        DownloadPublicationSource(
          accountId: 'account',
          sourceId: 'file-id',
          sourceRoot: 'parent',
          sourceParent: 'parent',
          fingerprint: digest,
          size: 3,
          modifiedAt: version.modifiedAt,
        ),
      );
      await journal.advance(current: pending, nextPhase: 'creating');
      pending = (await journal.load('pair', 'file.txt'))!;
      await journal.advance(
        current: pending,
        nextPhase: 'created',
        documentId: 'temp',
      );
      pending = (await journal.load('pair', 'file.txt'))!;
      await journal.advance(current: pending, nextPhase: 'publishing');
      pending = (await journal.load('pair', 'file.txt'))!;
      await journal.advance(
        current: pending,
        nextPhase: 'published',
        documentId: 'content://provider/document/file',
      );
      var localUri = 'content://provider/document/other';
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => [
          {
            'path': 'file.txt',
            'uri': localUri,
            'size': 3,
            'sha256': digest,
            'modifiedMillis': version.modifiedAt.millisecondsSinceEpoch,
          },
        ],
      );
      final local = AndroidRecoveryInspector(
        AndroidTreeScanner(channel: channel),
      );
      final remote = Remote()..uploaded = true;
      Future<Map<String, String>> headers() async => {};
      final drive = DriveRecoveryInspector(
        lookup: DriveLookup(
          client: remote.client,
          headers: headers,
          networkPermitted: () => true,
        ),
        checksum: DriveChecksumResolver(
          client: remote.client,
          headers: headers,
        ),
        permitted: () => true,
      );
      final recoveryStore = SqliteSyncHistory(db);
      final listed = await recoveryStore.pendingDownloads('pair');
      expect(listed.single.path, 'file.txt');
      expect(listed.single.phase, 'published');
      Future<void> runRecovery() => recoveryStore.recoverPublishedDownload(
        pairId: 'pair',
        path: 'file.txt',
        guard: MemoryGuard(),
        currentAccountId: () => 'account',
        permitted: () => true,
        inspectLocal: local.inspect,
        inspectRemote: drive.inspect,
      );
      await expectLater(runRecovery(), throwsStateError);
      expect((await journal.load('pair', 'file.txt'))!.phase, 'published');
      expect(await SqliteSyncHistory(db).load('pair'), isEmpty);
      localUri = 'content://provider/document/file';
      await runRecovery();
      expect(await recoveryStore.pendingDownloads('pair'), isEmpty);
      expect(await journal.load('pair', 'file.txt'), isNull);
      expect(
        (await SqliteSyncHistory(
          db,
        ).load('pair'))['file.txt']!.cloud!.fingerprint,
        digest,
      );
    } finally {
      await db.close();
    }
  });
}

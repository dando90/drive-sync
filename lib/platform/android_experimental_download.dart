import 'dart:io';

import 'package:http/http.dart' as http;

import '../config/sync_settings.dart';
import '../drive/drive_checksum_resolver.dart';
import '../drive/drive_download.dart';
import '../drive/drive_download_source_verifier.dart';
import '../drive/drive_folder_path.dart';
import '../drive/drive_lookup.dart';
import '../drive/drive_inventory.dart';
import '../drive/drive_recovery_inspector.dart';
import '../ports/drive_auth.dart';
import '../ports/experimental_download.dart';
import '../sync/run_guard.dart';
import '../sync/sync_planner.dart';
import '../sync/sync_preview.dart';
import 'android_experimental_download_destination.dart';
import 'android_download_target.dart';
import 'android_directory_target_inspector.dart';
import 'android_experimental_directory_creation.dart';
import 'android_foreground_guard.dart';
import 'android_tree_scanner.dart';
import 'journaled_new_file_download.dart';
import 'private_download_stage.dart';
import 'sqlite_download_journal.dart';
import 'sqlite_local_directory_journal.dart';
import 'sqlite_sync_history.dart';

/// Debug-only: intended solely for explicitly selected disposable test data.
/// SAF publication is not atomic against other applications.
class AndroidExperimentalDownload implements ExperimentalDownload {
  AndroidExperimentalDownload({
    required this.guard,
    required this.openDirectory,
    Future<SqliteSyncHistory> Function()? openHistory,
    AndroidTreeScanner? scanner,
    AndroidDownloadTargetInspector? targetInspector,
    AndroidDirectoryTargetInspector? directoryInspector,
  }) : _openHistory = openHistory ?? SqliteSyncHistory.open,
       _scanner = scanner ?? AndroidTreeScanner(),
       _targetInspector = targetInspector ?? AndroidDownloadTargetInspector(),
       _directoryInspector =
           directoryInspector ?? AndroidDirectoryTargetInspector();
  final SyncRunGuard guard;
  final Future<Directory> Function() openDirectory;
  final Future<SqliteSyncHistory> Function() _openHistory;
  final AndroidTreeScanner _scanner;
  final AndroidDownloadTargetInspector _targetInspector;
  final AndroidDirectoryTargetInspector _directoryInspector;

  @override
  Future<void> createEmptyDirectory({
    required FolderPair pair,
    required String path,
    required DriveAuth auth,
    required http.Client client,
    required bool Function() permitted,
  }) async {
    final account = pair.driveAccountId;
    bool allowed() => permitted() && auth.accountId == account;
    if (account == null || !allowed()) {
      throw StateError('Account o rete non consentiti');
    }
    final parts = path.split('/');
    if (path.contains(r'\') ||
        parts.any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Percorso cartella non valido');
    }
    final lookup = DriveLookup(
      client: client,
      headers: auth.headers,
      networkPermitted: allowed,
    );
    final resolver = DriveFolderPath(lookup);
    final source = await resolver.resolveVerified(
      rootId: pair.driveFolderId,
      relativePath: path,
      networkPermitted: allowed,
    );
    if (source == null) throw StateError('Cartella Drive non disponibile');
    Future<void> verifySource() async {
      final current = await resolver.resolveVerified(
        rootId: pair.driveFolderId,
        relativePath: path,
        networkPermitted: allowed,
      );
      if (current != source) throw StateError('Cartella Drive cambiata');
      final contents = await DriveInventory(
        client: client,
        headers: auth.headers,
        networkPermitted: allowed,
      ).scan(source);
      if (contents.files.isNotEmpty ||
          contents.directories.isNotEmpty ||
          contents.unsupported.isNotEmpty) {
        throw StateError('La cartella Drive non è più vuota');
      }
    }

    final history = await _openHistory();
    try {
      final creator = AndroidExperimentalDirectoryCreation(
        guard: guard,
        journal: SqliteLocalDirectoryJournal(history.database),
        inspector: _directoryInspector,
      );
      for (var i = 1; i <= parts.length; i++) {
        if (!allowed()) throw StateError('Operazione non consentita');
        await creator.run(
          intent: LocalDirectoryCreation(
            pairId: pair.id,
            path: parts.take(i).join('/'),
            rootId: pair.localTreeUri,
            operationId: newFolderPairId(),
            phase: 'creating',
          ),
          permitted: allowed,
          verifySource: verifySource,
        );
      }
    } finally {
      await history.close();
    }
  }

  @override
  Future<void> run({
    required FolderPair pair,
    required String path,
    required PreviewDownload? preview,
    required DriveAuth auth,
    required http.Client client,
    required bool Function() permitted,
    void Function(int received, int total)? onProgress,
  }) async {
    final account = pair.driveAccountId;
    bool allowed() => permitted() && auth.accountId == account;
    if (account == null || !allowed()) {
      throw StateError('Account o rete non consentiti');
    }
    final history = await _openHistory();
    try {
      final journal = SqliteDownloadJournal(history.database);
      final existing = await journal.load(pair.id, path);
      final lookup = DriveLookup(
        client: client,
        headers: auth.headers,
        networkPermitted: allowed,
      );
      DownloadPublicationSource source;
      DownloadPublication intent;
      if (existing != null) {
        final stored = await journal.loadSource(existing);
        if (stored == null ||
            existing.rootId != pair.localTreeUri ||
            stored.sourceRoot != pair.driveFolderId ||
            stored.accountId != account ||
            existing.phase == 'creating') {
          throw StateError('Download non recuperabile automaticamente');
        }
        source = stored;
        intent = DownloadPublication(
          pairId: existing.pairId,
          path: existing.path,
          operationId: existing.operationId,
          stageKey: existing.stageKey,
          rootId: existing.rootId,
          phase: 'prepared',
        );
      } else {
        if (preview == null) throw StateError('Anteprima non disponibile');
        final separator = path.lastIndexOf('/');
        final parent = await DriveFolderPath(lookup).resolveVerified(
          rootId: pair.driveFolderId,
          relativePath: separator < 0 ? '' : path.substring(0, separator),
          networkPermitted: allowed,
        );
        if (parent == null) throw StateError('Cartella Drive non disponibile');
        source = DownloadPublicationSource(
          accountId: account,
          sourceId: preview.fileId,
          sourceRoot: pair.driveFolderId,
          sourceParent: parent,
          fingerprint: preview.version.fingerprint,
          size: preview.size,
          modifiedAt: preview.version.modifiedAt,
        );
        final identity = DownloadStageIdentity(
          pairId: pair.id,
          accountId: account,
          remoteId: source.sourceId,
          fingerprint: source.fingerprint,
          size: source.size,
          destinationRoot: pair.localTreeUri,
          destinationPath: path,
        );
        intent = DownloadPublication(
          pairId: pair.id,
          path: path,
          operationId: newFolderPairId(),
          stageKey: identity.key,
          rootId: pair.localTreeUri,
          phase: 'prepared',
        );
      }
      final identity = DownloadStageIdentity(
        pairId: pair.id,
        accountId: account,
        remoteId: source.sourceId,
        fingerprint: source.fingerprint,
        size: source.size,
        destinationRoot: pair.localTreeUri,
        destinationPath: path,
      );
      final buffer = PrivateDownloadStage(
        directory: await openDirectory(),
        identity: identity,
      );
      final verifier = DriveDownloadSourceVerifier(
        inspector: DriveRecoveryInspector(
          lookup: lookup,
          checksum: DriveChecksumResolver(
            client: client,
            headers: auth.headers,
          ),
          permitted: allowed,
        ),
        currentAccountId: () => auth.accountId,
        permitted: allowed,
      );
      Future<void> verifyRemote() => verifier.verify(
        accountId: account,
        root: source.sourceRoot,
        parentId: source.sourceParent,
        path: path,
        fileId: source.sourceId,
        size: source.size,
        version: FileVersion(
          fingerprint: source.fingerprint,
          modifiedAt: source.modifiedAt,
        ),
      );
      // Only a new transfer may create parent directories. An interrupted
      // transfer already has its own recovery record and must be reconciled.
      if (existing == null) {
        final parts = path.split('/');
        final creator = AndroidExperimentalDirectoryCreation(
          guard: guard,
          journal: SqliteLocalDirectoryJournal(history.database),
          inspector: _directoryInspector,
        );
        for (var i = 1; i < parts.length; i++) {
          if (!allowed()) throw StateError('Operazione non consentita');
          await creator.run(
            intent: LocalDirectoryCreation(
              pairId: pair.id,
              path: parts.take(i).join('/'),
              rootId: pair.localTreeUri,
              operationId: newFolderPairId(),
              phase: 'creating',
            ),
            permitted: allowed,
            verifySource: verifyRemote,
          );
        }
      }
      await JournaledNewFileDownload.experimental(
        guard: guard,
        journal: journal,
        downloader: DriveDownload(client: client, headers: auth.headers),
        destinationForLease: (lease) {
          if (lease is! AndroidRunLease) {
            throw StateError('Blocco Android non disponibile');
          }
          return AndroidExperimentalDownloadDestination(
            pairId: pair.id,
            lease: lease,
            journal: journal,
            scanner: _scanner,
            targetInspector: _targetInspector,
            permitted: allowed,
          );
        },
      ).run(
        intent: intent,
        source: source,
        currentAccountId: () => auth.accountId,
        buffer: buffer,
        permitted: allowed,
        verifyRemote: verifyRemote,
        onProgress: onProgress,
      );
      // History is durable at this point; cleanup failure must not imply that
      // the transfer itself failed or invite a second creation.
      try {
        await buffer.discard();
      } catch (_) {
        /* private cache only */
      }
    } finally {
      await history.close();
    }
  }
}

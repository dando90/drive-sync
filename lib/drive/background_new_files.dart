import 'package:http/http.dart' as http;

import '../config/sync_settings.dart';
import '../ports/download_recovery.dart';
import '../ports/drive_auth.dart';
import '../ports/experimental_download.dart';
import '../ports/local_folders.dart';
import '../ports/secret_vault.dart';
import '../sync/background_sync_runner.dart';
import '../sync/run_guard.dart';
import '../sync/storage.dart';
import '../sync/sync_planner.dart';
import '../sync/upload_intent_store.dart';
import 'drive_preview_service.dart';
import 'empty_directory_upload_service.dart';
import 'new_file_upload_service.dart';

/// A partial execution result, never evidence that a pair is fully synced.
class BackgroundNewFilesResult {
  const BackgroundNewFilesResult({
    required this.uploaded,
    required this.downloaded,
    required this.remaining,
    required this.cleanupPending,
  });
  final int uploaded;
  final int downloaded;
  final int remaining;
  final bool cleanupPending;
}

/// Executes verified new uploads and, when explicitly provided, experimental
/// new-file downloads. Other work remains for a future run.
/// The caller owns a run-wide lease, an abortable client and the history.
/// This does not schedule work or implement a full synchronization.
class BackgroundNewFiles {
  BackgroundNewFiles({
    required this.local,
    required this.history,
    required this.vault,
    required this.guard,
    required this.openRecoveryHistory,
    required this.client,
    required this.auth,
    this.experimentalDownload,
    this.experimentalEmptyDirectories = false,
  });
  final LocalFolders local;
  final HistoryStore history;
  final SecretVault vault;
  final SyncRunGuard guard;
  final Future<HistoryStore> Function() openRecoveryHistory;
  final http.Client client;
  final DriveAuth auth;
  final ExperimentalDownload? experimentalDownload;
  final bool experimentalEmptyDirectories;

  Future<BackgroundNewFilesResult> run({
    required FolderPair pair,
    required bool Function() permitted,
    void Function(int completed, int total)? onProgress,
  }) async {
    final recovery = history;
    if (recovery is! DownloadRecoveryStore ||
        recovery is! LocalDirectoryRecoveryStore ||
        recovery is! UploadIntentStore) {
      throw StateError('Registro di recupero non disponibile');
    }
    if (!permitted()) throw StateError('Rete non consentita');
    final pendingDownloads = await (recovery as DownloadRecoveryStore)
        .pendingDownloads(pair.id);
    final pendingDirectories = await (recovery as LocalDirectoryRecoveryStore)
        .pendingLocalDirectories(pair.id);
    final preexistingUploads = await (recovery as UploadIntentStore)
        .pendingUploadPaths(pair.id);
    if (!permitted()) throw StateError('Rete non consentita');
    var recovered = 0;
    void report(int completed, int total) {
      try {
        onProgress?.call(completed, total);
      } catch (_) {
        // Progress is informational and never determines transfer safety.
      }
    }

    if (pendingDirectories.isNotEmpty ||
        pendingDownloads.length > 1 ||
        (pendingDownloads.isNotEmpty &&
            (experimentalDownload == null ||
                pair.direction == SyncDirection.localToCloud ||
                preexistingUploads.isNotEmpty ||
                !{
                  'prepared',
                  'created',
                  'publishing',
                  'published',
                }.contains(pendingDownloads.single.phase)))) {
      throw BackgroundIncomplete(
        remaining:
            pendingDownloads.length +
            pendingDirectories.length +
            preexistingUploads.length,
      );
    }
    if (pendingDownloads.isNotEmpty) {
      try {
        await experimentalDownload!.run(
          pair: pair,
          path: pendingDownloads.single.path,
          preview: null,
          auth: auth,
          client: client,
          permitted: permitted,
        );
      } catch (_) {
        if (!permitted()) rethrow;
        // An ambiguous or changed source needs inspection, not repeated writes.
        throw const BackgroundIncomplete(remaining: 1);
      }
      if (!permitted()) throw StateError('Rete non consentita');
      final stillPending = await (recovery as DownloadRecoveryStore)
          .pendingDownloads(pair.id);
      final newDirectories = await (recovery as LocalDirectoryRecoveryStore)
          .pendingLocalDirectories(pair.id);
      if (stillPending.isNotEmpty || newDirectories.isNotEmpty) {
        throw BackgroundIncomplete(
          remaining: stillPending.length + newDirectories.length,
        );
      }
      recovered++;
      report(recovered, recovered);
    }
    if (!permitted()) throw StateError('Rete non consentita');
    final result = await DrivePreviewService(
      local: local,
      history: history,
      vault: vault,
      client: client,
      auth: auth,
    ).inspect(pair: pair, permitted: permitted);
    final uploads = result.items.where((item) => item.newRemoteFile).toList();
    final downloads = result.items
        .where((item) => item.newLocalFile != null)
        .toList();
    var remaining =
        result.items
            .where(
              (item) =>
                  !item.newRemoteFile &&
                  item.newLocalFile == null &&
                  item.action != SyncAction.none,
            )
            .length +
        result.unsupported.length +
        result.emptyDirectoriesNotSynced.length +
        result.matchingUntrackedFiles;
    final upload = NewFileUploadService(
      local: local,
      history: history,
      intents: recovery as UploadIntentStore,
      vault: vault,
      guard: guard,
      openRecoveryHistory: openRecoveryHistory,
      client: client,
      auth: auth,
    );
    var completed = 0;
    var downloaded = 0;
    var cleanupPending = false;
    final total =
        recovered +
        uploads.length +
        (experimentalDownload == null ? 0 : downloads.length);

    report(recovered, total);
    for (final item in uploads) {
      if (!permitted()) throw StateError('Rete non consentita');
      cleanupPending =
          await upload.upload(pair: pair, item: item, permitted: permitted) ||
          cleanupPending;
      completed++;
      report(recovered + completed + downloaded, total);
      // Reconciliation is required before starting another mutation.
      if (cleanupPending) break;
    }
    final downloader = experimentalDownload;
    final pendingUploads = await (recovery as UploadIntentStore)
        .pendingUploadPaths(pair.id);
    if (!cleanupPending && pendingUploads.isEmpty && downloader != null) {
      for (final item in downloads) {
        if (!permitted()) throw StateError('Rete non consentita');
        await downloader.run(
          pair: pair,
          path: item.path,
          preview: item.newLocalFile,
          auth: auth,
          client: client,
          permitted: permitted,
        );
        downloaded++;
        report(recovered + completed + downloaded, total);
      }
    }
    if (!cleanupPending &&
        pendingUploads.isEmpty &&
        experimentalEmptyDirectories) {
      final directoryUpload = EmptyDirectoryUploadService(
        local: local,
        vault: vault,
        guard: guard,
        client: client,
        auth: auth,
      );
      for (final path in result.localEmptyDirectories) {
        if (!permitted()) throw StateError('Rete non consentita');
        await directoryUpload.run(pair: pair, path: path, permitted: permitted);
        remaining--;
      }
    }
    final outcome = BackgroundNewFilesResult(
      uploaded: completed,
      downloaded: recovered + downloaded,
      remaining:
          remaining +
          uploads.length -
          completed +
          downloads.length -
          downloaded +
          pendingUploads.length,
      cleanupPending: cleanupPending,
    );
    if (outcome.remaining != 0 || outcome.cleanupPending) {
      throw BackgroundIncomplete(
        uploaded: outcome.uploaded,
        remaining: outcome.remaining,
        cleanupPending: outcome.cleanupPending,
      );
    }
    return outcome;
  }
}

import 'package:http/http.dart' as http;

import '../config/sync_settings.dart';
import '../ports/download_recovery.dart';
import '../ports/drive_auth.dart';
import '../ports/local_folders.dart';
import '../ports/secret_vault.dart';
import '../sync/pending_download_guard.dart';
import '../sync/background_sync_runner.dart';
import '../sync/run_guard.dart';
import '../sync/storage.dart';
import '../sync/sync_planner.dart';
import '../sync/upload_intent_store.dart';
import 'drive_preview_service.dart';
import 'new_file_upload_service.dart';

/// A partial execution result, never evidence that a pair is fully synced.
class BackgroundNewUploadsResult {
  const BackgroundNewUploadsResult({
    required this.uploaded,
    required this.remaining,
    required this.cleanupPending,
  });
  final int uploaded;
  final int remaining;
  final bool cleanupPending;
}

/// Executes only verified new uploads, retaining other work for a future run.
/// The caller owns a run-wide lease, an abortable client and the history.
/// This does not schedule work or implement a full synchronization.
class BackgroundNewUploads {
  BackgroundNewUploads({
    required this.local,
    required this.history,
    required this.vault,
    required this.guard,
    required this.openRecoveryHistory,
    required this.client,
    required this.auth,
  });
  final LocalFolders local;
  final HistoryStore history;
  final SecretVault vault;
  final SyncRunGuard guard;
  final Future<HistoryStore> Function() openRecoveryHistory;
  final http.Client client;
  final DriveAuth auth;

  Future<BackgroundNewUploadsResult> run({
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
    if ((await (recovery as DownloadRecoveryStore).pendingDownloads(
          pair.id,
        )).isNotEmpty ||
        (await (recovery as LocalDirectoryRecoveryStore)
                .pendingLocalDirectories(pair.id))
            .isNotEmpty) {
      throw PendingDownloadsExist();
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
    final pendingUploads = await (recovery as UploadIntentStore)
        .pendingUploadPaths(pair.id);
    final uploadPaths = uploads.map((item) => item.path).toSet();
    final remaining =
        result.items
            .where(
              (item) => !item.newRemoteFile && item.action != SyncAction.none,
            )
            .length +
        result.unsupported.length +
        result.emptyDirectoriesNotSynced.length +
        result.matchingUntrackedFiles +
        pendingUploads.where((path) => !uploadPaths.contains(path)).length;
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
    var cleanupPending = false;
    void report() {
      try {
        onProgress?.call(completed, uploads.length);
      } catch (_) {
        // Progress is informational and never determines transfer safety.
      }
    }

    report();
    for (final item in uploads) {
      if (!permitted()) throw StateError('Rete non consentita');
      cleanupPending =
          await upload.upload(pair: pair, item: item, permitted: permitted) ||
          cleanupPending;
      completed++;
      report();
      // Reconciliation is required before starting another mutation.
      if (cleanupPending) break;
    }
    final outcome = BackgroundNewUploadsResult(
      uploaded: completed,
      remaining: remaining + uploads.length - completed,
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

import '../sync/recover_published_download.dart';
import '../sync/run_guard.dart';

/// Minimal, non-secret information for an interrupted local publication.
class PendingDownload {
  const PendingDownload({required this.path, required this.phase});
  final String path;
  final String phase;
}

/// Optional capability of a persistent history store. Pending transfers must
/// be inspected before treating a partial local file as ordinary user data.
abstract interface class DownloadRecoveryStore {
  Future<List<PendingDownload>> pendingDownloads(String pairId);

  Future<void> recoverPublishedDownload({
    required String pairId,
    required String path,
    required SyncRunGuard guard,
    required String? Function() currentAccountId,
    required bool Function() permitted,
    required Future<RecoveredFile> Function(PublishedDownload) inspectLocal,
    required Future<RecoveredFile> Function(PublishedDownload) inspectRemote,
  });
}

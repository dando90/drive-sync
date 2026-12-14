import '../sync/recover_published_download.dart';
import '../sync/run_guard.dart';

/// Minimal, non-secret information for an interrupted local publication.
class PendingDownload {
  const PendingDownload({required this.path, required this.phase});
  final String path;
  final String phase;
}

class PendingLocalDirectory {
  const PendingLocalDirectory({required this.path, required this.phase});
  final String path;
  final String phase;
}

abstract interface class LocalDirectoryRecoveryStore {
  Future<List<PendingLocalDirectory>> pendingLocalDirectories(String pairId);

  /// Requires user confirmation when [expectAbsent] is true. Never changes
  /// destination contents. The inspection must fail on ambiguity or errors.
  Future<void> resolvePendingDirectory({
    required String pairId,
    required String path,
    required String localRoot,
    required bool expectAbsent,
    required SyncRunGuard guard,
    required Future<String?> Function(String root, String path) inspect,
  });
}

/// Optional capability of a persistent history store. Pending transfers must
/// be inspected before treating a partial local file as ordinary user data.
abstract interface class DownloadRecoveryStore {
  Future<List<PendingDownload>> pendingDownloads(String pairId);

  /// No file is deleted or changed; only a never-dispatched intent is removed.
  Future<void> cancelPreparedDownload({
    required String pairId,
    required String path,
    required SyncRunGuard guard,
  });

  /// Explicitly forget an uncertain create only after a fresh absence check.
  /// No destination or source files are modified.
  Future<void> forgetUncertainDownload({
    required String pairId,
    required String path,
    required String localRoot,
    required SyncRunGuard guard,
    required Future<bool> Function(String root, String path) isAbsent,
  });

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

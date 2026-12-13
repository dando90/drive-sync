import '../ports/download_recovery.dart';
import 'run_guard.dart';
import 'storage.dart';

/// Blocks ordinary mutations while any download for the pair requires
/// reconciliation. The shared lease is acquired before reading the journal,
/// and retained until the caller finishes its mutation.
class PendingDownloadGuard implements SyncRunGuard {
  const PendingDownloadGuard({
    required this.delegate,
    required this.openHistory,
  });

  final SyncRunGuard delegate;
  final Future<HistoryStore> Function() openHistory;

  @override
  Future<SyncRunLease?> tryAcquire(String pairId) async {
    final lease = await delegate.tryAcquire(pairId);
    if (lease == null) return null;
    try {
      final history = await openHistory();
      try {
        if (history is! DownloadRecoveryStore) {
          throw StateError('Verifica download interrotti non disponibile');
        }
        if (history is! LocalDirectoryRecoveryStore) {
          throw StateError('Verifica cartelle interrotte non disponibile');
        }
        final pending = await (history as DownloadRecoveryStore)
            .pendingDownloads(pairId);
        final directories = await (history as LocalDirectoryRecoveryStore)
            .pendingLocalDirectories(pairId);
        if (pending.isNotEmpty || directories.isNotEmpty) {
          throw PendingDownloadsExist();
        }
      } finally {
        await history.close();
      }
      return lease;
    } catch (_) {
      await lease.release();
      rethrow;
    }
  }
}

class PendingDownloadsExist extends StateError {
  PendingDownloadsExist() : super('Download interrotti da controllare');
}

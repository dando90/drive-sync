import '../sync/recover_published_download.dart';
import '../sync/run_guard.dart';
import '../sync/sync_planner.dart';
import 'sqlite_download_journal.dart';

/// Adapts the persistent journal to the platform-independent recovery logic.
/// This handles only the already-published phase; it never creates files.
class SqliteDownloadRecovery {
  SqliteDownloadRecovery({required this.journal, required this.guard});
  final SqliteDownloadJournal journal;
  final SyncRunGuard guard;

  Future<void> run({
    required String pairId,
    required String path,
    required String? Function() currentAccountId,
    required bool Function() permitted,
    required Future<RecoveredFile> Function(PublishedDownload) inspectLocal,
    required Future<RecoveredFile> Function(PublishedDownload) inspectRemote,
  }) async {
    final pending = await journal.load(pairId, path);
    if (pending == null ||
        pending.phase != 'published' ||
        pending.documentId == null) {
      throw StateError('Pubblicazione non pronta per il recupero');
    }
    final source = await journal.loadSource(pending);
    if (source == null) {
      throw StateError('Identità della sorgente non disponibile');
    }
    final record = PublishedDownload(
      pairId: pending.pairId,
      path: pending.path,
      accountId: source.accountId,
      localRoot: pending.rootId,
      localId: pending.documentId!,
      remoteRoot: source.sourceRoot,
      remoteParent: source.sourceParent,
      remoteId: source.sourceId,
      size: source.size,
      remoteVersion: FileVersion(
        fingerprint: source.fingerprint,
        modifiedAt: source.modifiedAt,
      ),
    );
    await RecoverPublishedDownload(guard).run(
      record: record,
      currentAccountId: currentAccountId,
      permitted: permitted,
      inspectLocal: inspectLocal,
      inspectRemote: inspectRemote,
      commit: (local, remote) =>
          journal.complete(current: pending, local: local, remote: remote),
    );
  }
}

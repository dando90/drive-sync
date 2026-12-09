import 'run_guard.dart';
import 'sync_planner.dart';

/// A checked endpoint entry. Inspectors must verify the whole configured path,
/// throw on incomplete scans and reject ambiguous names or revoked access.
class RecoveredFile {
  const RecoveredFile({
    required this.id,
    required this.size,
    required this.version,
  });
  final String id;
  final int size;
  final FileVersion version;
}

/// Record reconstructed from durable publication metadata. No file is written
/// by this recovery path; commit must conditionally update the exact record.
class PublishedDownload {
  const PublishedDownload({
    required this.pairId,
    required this.path,
    required this.accountId,
    required this.localRoot,
    required this.localId,
    required this.remoteRoot,
    required this.remoteParent,
    required this.remoteId,
    required this.size,
    required this.remoteVersion,
  });
  final String pairId;
  final String path;
  final String accountId;
  final String localRoot;
  final String localId;
  final String remoteRoot;
  final String remoteParent;
  final String remoteId;
  final int size;
  final FileVersion remoteVersion;
}

/// Reconciles only an already published new file, never creates or replaces it.
/// A failure retains the durable intent; observers must return a fresh complete
/// verification and must bind both file identity and configured root/path.
class RecoverPublishedDownload {
  const RecoverPublishedDownload(this.guard);
  final SyncRunGuard guard;

  Future<void> run({
    required PublishedDownload record,
    required String? Function() currentAccountId,
    required bool Function() permitted,
    required Future<RecoveredFile> Function(PublishedDownload) inspectLocal,
    required Future<RecoveredFile> Function(PublishedDownload) inspectRemote,
    required Future<void> Function(FileVersion local, FileVersion remote)
    commit,
  }) async {
    if ([
          record.pairId,
          record.accountId,
          record.localRoot,
          record.localId,
          record.remoteRoot,
          record.remoteParent,
          record.remoteId,
        ].any((s) => s.isEmpty) ||
        record.size < 0 ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(record.remoteVersion.fingerprint) ||
        record.path.contains(r'\') ||
        record.path.split('/').any((s) => s.isEmpty || s == '.' || s == '..')) {
      throw const FormatException('Operazione di recupero non valida');
    }
    void checkNetwork() {
      if (!permitted()) throw StateError('Rete non consentita');
      if (currentAccountId() != record.accountId) {
        throw StateError('Account Google non corrispondente alla coppia');
      }
    }

    checkNetwork();
    final lease = await guard.tryAcquire(record.pairId);
    if (lease == null) throw StateError('Sincronizzazione già attiva');
    try {
      Future<(FileVersion, FileVersion)> verify() async {
        checkNetwork();
        final local = await inspectLocal(record);
        checkNetwork();
        final remote = await inspectRemote(record);
        checkNetwork();
        if (local.id != record.localId ||
            local.size != record.size ||
            local.version.fingerprint != record.remoteVersion.fingerprint ||
            remote.id != record.remoteId ||
            remote.size != record.size ||
            remote.version.fingerprint != record.remoteVersion.fingerprint ||
            !remote.version.modifiedAt.isAtSameMomentAs(
              record.remoteVersion.modifiedAt,
            )) {
          throw StateError('File modificato o non riconoscibile');
        }
        return (local.version, remote.version);
      }

      final first = await verify();
      final second = await verify();
      if (first.$1.fingerprint != second.$1.fingerprint ||
          !first.$1.modifiedAt.isAtSameMomentAs(second.$1.modifiedAt)) {
        throw StateError('File locale cambiato durante la verifica');
      }
      checkNetwork();
      await commit(second.$1, second.$2);
    } finally {
      await lease.release();
    }
  }
}

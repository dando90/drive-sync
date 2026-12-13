import '../drive/drive_download.dart';
import '../ports/new_file_destination.dart';
import '../sync/run_guard.dart';
import '../sync/sync_planner.dart';
import 'private_download_stage.dart';
import 'sqlite_download_journal.dart';
import 'sqlite_new_file_publication.dart';
import 'sqlite_sync_history.dart';
import 'sqlite_local_directory_journal.dart';

/// Direct publication; the final name may be visible while incomplete.
/// The default constructor requires exclusive creation. The explicitly named
/// experimental constructor is only for isolated tests with weaker providers.
class JournaledNewFileDownload {
  JournaledNewFileDownload({
    required this.guard,
    required this.journal,
    required NewFileDestination Function(SyncRunLease lease)
    this.destinationForLease,
    required this.downloader,
  }) : _experimental = false;

  /// Confined test-data path: no claim of atomic SAF creation or publication.
  JournaledNewFileDownload.experimental({
    required this.guard,
    required this.journal,
    required this.destinationForLease,
    required this.downloader,
  }) : _experimental = true;

  final SyncRunGuard guard;
  final SqliteDownloadJournal journal;

  /// Bind platform-specific operations to the lease that protects this run.
  /// The factory must not retain or use the lease after the run has finished.
  final ExperimentalFileDestination Function(SyncRunLease lease)
  destinationForLease;
  final DriveDownload downloader;
  final bool _experimental;

  /// [verifyRemote] must verify account, full parent path, unique name, file
  /// identity and source version; it must throw on incomplete information.
  /// The caller must expose incomplete files and recovery state explicitly.
  Future<void> run({
    required DownloadPublication intent,
    required DownloadPublicationSource source,
    required String? Function() currentAccountId,
    required PrivateDownloadStage buffer,
    required bool Function() permitted,
    required Future<void> Function() verifyRemote,
    void Function(int received, int total)? onProgress,
  }) async {
    void check() {
      if (!permitted()) throw StateError('Trasferimento non consentito');
      if (currentAccountId() != source.accountId) {
        throw StateError('Account Google non corrispondente alla coppia');
      }
    }

    bool allowed() => permitted() && currentAccountId() == source.accountId;

    final identity = buffer.identity;
    if (intent.phase != 'prepared' ||
        intent.documentId != null ||
        source.accountId.isEmpty ||
        identity.key != intent.stageKey ||
        identity.pairId != intent.pairId ||
        identity.destinationRoot != intent.rootId ||
        identity.destinationPath != intent.path ||
        identity.accountId != source.accountId ||
        identity.remoteId != source.sourceId ||
        identity.size != source.size ||
        identity.fingerprint != source.fingerprint) {
      throw StateError('Identità download non valida');
    }
    check();
    final lease = await guard.tryAcquire(intent.pairId);
    if (lease == null) {
      throw StateError('Un’altra sincronizzazione è già attiva');
    }
    try {
      check();
      final destination = destinationForLease(lease);
      check();
      if ((await SqliteLocalDirectoryJournal(
        journal.database,
      ).listPending(intent.pairId)).isNotEmpty) {
        throw StateError('Una cartella richiede recupero');
      }
      final allPending = await journal.listPending(intent.pairId);
      if (allPending.any(
        (item) =>
            item.path != intent.path || item.operationId != intent.operationId,
      )) {
        throw StateError('Altri download richiedono recupero');
      }
      var pending = await journal.load(intent.pairId, intent.path);
      if (pending == null) {
        if ((await SqliteSyncHistory(
          journal.database,
        ).load(intent.pairId)).containsKey(intent.path)) {
          throw StateError('File già presente nello storico');
        }
        if (await destination.inspect(intent.rootId, intent.path) != null) {
          throw StateError('Esiste già un elemento locale con questo nome');
        }
        check();
        await verifyRemote();
        check();
        await journal.prepareRecoverable(intent, source);
        pending = await journal.load(intent.pairId, intent.path);
      }
      if (pending == null ||
          pending.operationId != intent.operationId ||
          pending.stageKey != intent.stageKey ||
          pending.rootId != intent.rootId) {
        throw StateError('Operazione download cambiata');
      }
      final saved = await journal.loadSource(pending);
      if (saved == null ||
          saved.accountId != source.accountId ||
          saved.sourceId != source.sourceId ||
          saved.sourceRoot != source.sourceRoot ||
          saved.sourceParent != source.sourceParent ||
          saved.fingerprint != source.fingerprint ||
          saved.size != source.size ||
          !saved.modifiedAt.isAtSameMomentAs(source.modifiedAt)) {
        throw StateError('Sorgente download cambiata');
      }
      if (pending.phase == 'creating') {
        throw StateError(
          'Creazione locale incerta: recupero manuale necessario',
        );
      }
      check();
      await verifyRemote();
      check();
      try {
        await downloader.downloadToBuffer(
          fileId: source.sourceId,
          expectedSize: source.size,
          sha256: source.fingerprint,
          buffer: buffer,
          networkPermitted: allowed,
          verifyRemote: verifyRemote,
          onProgress: onProgress,
        );
      } on InvalidDownloadBuffer {
        // Only a private copy can be discarded here. After creation starts,
        // keep the evidence needed to reconcile the visible destination.
        if (pending.phase == 'prepared') await buffer.discard();
        rethrow;
      }
      check();
      await buffer.withVerifiedFile(
        (file) =>
            (_experimental
                    ? SqliteNewFilePublication.experimental(
                        journal: journal,
                        destination: destination,
                      )
                    : SqliteNewFilePublication(
                        journal: journal,
                        destination: destination as NewFileDestination,
                      ))
                .publish(
                  pairId: intent.pairId,
                  path: intent.path,
                  accountId: source.accountId,
                  verifiedSource: file,
                  permitted: allowed,
                  verifyRemote: verifyRemote,
                ),
      );
      check();
      final current = await journal.load(intent.pairId, intent.path);
      if (current == null ||
          current.phase != 'published' ||
          current.operationId != intent.operationId) {
        throw StateError('Pubblicazione non verificata');
      }
      final local = await destination.inspect(intent.rootId, intent.path);
      if (local == null ||
          local.id != current.documentId ||
          local.root != intent.rootId ||
          local.path != intent.path ||
          local.size != source.size ||
          local.version.fingerprint != source.fingerprint) {
        throw StateError('File locale non verificato');
      }
      check();
      await verifyRemote();
      check();
      final finalLocal = await destination.inspect(intent.rootId, intent.path);
      if (finalLocal == null ||
          finalLocal.id != local.id ||
          finalLocal.root != local.root ||
          finalLocal.path != local.path ||
          finalLocal.size != local.size ||
          finalLocal.version.fingerprint != local.version.fingerprint ||
          !finalLocal.version.modifiedAt.isAtSameMomentAs(
            local.version.modifiedAt,
          )) {
        throw StateError('File locale modificato durante la verifica');
      }
      check();
      await journal.complete(
        current: current,
        local: finalLocal.version,
        remote: FileVersion(
          fingerprint: source.fingerprint,
          modifiedAt: source.modifiedAt,
        ),
      );
      // The private stage remains until separate, explicit cleanup succeeds.
    } finally {
      await lease.release();
    }
  }
}

import '../sync/run_guard.dart';
import 'sqlite_download_journal.dart';
import 'sqlite_local_directory_journal.dart';

/// Direct creation for isolated experiments. The provider may race with other
/// apps; this coordinator does not make SAF creation atomic.
class JournaledLocalDirectoryCreation {
  JournaledLocalDirectoryCreation({
    required this.guard,
    required this.journal,
    required this.inspect,
    required this.create,
  });
  final SyncRunGuard guard;
  final SqliteLocalDirectoryJournal journal;

  /// Null means verified absence; non-directory, ambiguity and errors throw.
  final Future<String?> Function(String root, String path) inspect;
  final Future<String> Function(
    SyncRunLease lease,
    LocalDirectoryCreation intent,
  )
  create;

  Future<void> run({
    required LocalDirectoryCreation intent,
    required bool Function() permitted,
    required Future<void> Function() verifySource,
  }) async {
    if (intent.phase != 'creating' || intent.documentId != null) {
      throw const FormatException('Operazione cartella non valida');
    }
    void check() {
      if (!permitted()) throw StateError('Operazione non consentita');
    }

    check();
    final lease = await guard.tryAcquire(intent.pairId);
    if (lease == null) throw StateError('Sincronizzazione già attiva');
    try {
      check();
      if ((await journal.listPending(intent.pairId)).isNotEmpty ||
          (await SqliteDownloadJournal(
            journal.database,
          ).listPending(intent.pairId)).isNotEmpty) {
        throw StateError('Operazione precedente da recuperare');
      }
      await verifySource();
      check();
      final existing = await inspect(intent.rootId, intent.path);
      check();
      if (existing != null) {
        if (existing.isEmpty) throw StateError('Identità cartella non valida');
        return;
      }
      await journal.begin(intent);
      try {
        check();
      } catch (_) {
        await journal.cancelBeforeDispatch(intent);
        rethrow;
      }
      // Once dispatched the result may be uncertain even when it throws.
      final id = await create(lease, intent);
      check();
      if (id.isEmpty || await inspect(intent.rootId, intent.path) != id) {
        throw StateError('Cartella non verificabile');
      }
      check();
      await journal.markCreated(intent, id);
      final created = (await journal.listPending(
        intent.pairId,
      )).singleWhere((entry) => entry.operationId == intent.operationId);
      await verifySource();
      check();
      if (await inspect(intent.rootId, intent.path) != id) {
        throw StateError('Cartella modificata durante la verifica');
      }
      check();
      await journal.complete(created);
    } finally {
      await lease.release();
    }
  }
}

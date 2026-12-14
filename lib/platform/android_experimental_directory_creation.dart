import '../sync/run_guard.dart';
import 'android_directory_target_inspector.dart';
import 'android_foreground_guard.dart';
import 'journaled_local_directory_creation.dart';
import 'sqlite_local_directory_journal.dart';

/// Debug-only composition. This does not make SAF creation atomic.
class AndroidExperimentalDirectoryCreation {
  AndroidExperimentalDirectoryCreation({
    required this.guard,
    required this.journal,
    AndroidDirectoryTargetInspector? inspector,
  }) : _inspector = inspector ?? AndroidDirectoryTargetInspector();
  final SyncRunGuard guard;
  final SqliteLocalDirectoryJournal journal;
  final AndroidDirectoryTargetInspector _inspector;

  Future<void> run({
    required LocalDirectoryCreation intent,
    required bool Function() permitted,
    required Future<void> Function() verifySource,
  }) => JournaledLocalDirectoryCreation(
    guard: guard,
    journal: journal,
    inspect: _inspector.inspect,
    create: (lease, record) {
      if (lease is! AndroidRunLease) {
        throw StateError('Blocco Android non disponibile');
      }
      return lease.createDirectoryExperimental(
        path: record.path,
        operationId: record.operationId,
        expectedRoot: record.rootId,
      );
    },
  ).run(intent: intent, permitted: permitted, verifySource: verifySource);
}

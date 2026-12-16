import 'run_guard.dart';
import 'storage.dart';
import 'sync_planner.dart';

/// Prepares history for matching, stable files without changing either store.
///
/// This building block is not connected to the UI. Before using it with real
/// stores, every writer must share the same cross-process guard and the stores
/// must provide complete scans and reliable content fingerprints.
class InitialBaseline {
  InitialBaseline({
    required this.local,
    required this.cloud,
    required this.history,
    required this.guard,
    this.verifyBeforeSave,
  });

  final SnapshotSource local;
  final SnapshotSource cloud;
  final SyncHistory history;
  final SyncRunGuard guard;

  /// Runs while the lease is held, before any new matching history is saved.
  final Future<void> Function(Map<String, PreviousVersions> matches)?
  verifyBeforeSave;

  Future<List<String>> recordMatches({
    required String pairId,
    required bool Function() networkPermitted,
  }) async {
    if (pairId.isEmpty) throw ArgumentError.value(pairId, 'pairId');
    void checkNetwork() {
      if (!networkPermitted()) throw StateError('Rete non consentita');
    }

    checkNetwork();
    final lease = await guard.tryAcquire(pairId);
    if (lease == null) {
      throw StateError(
        'Un’altra sincronizzazione è già attiva o richiede recupero',
      );
    }
    try {
      final previous = Map<String, PreviousVersions>.of(
        await history.load(pairId),
      );
      final localBefore = _index(await local.scanSnapshot());
      checkNetwork();
      final cloudBefore = _index(await cloud.scanSnapshot());
      checkNetwork();
      final localAfter = _index(await local.scanSnapshot());
      checkNetwork();
      final cloudAfter = _index(await cloud.scanSnapshot());
      checkNetwork();
      final recorded = <String>[];
      for (final path in localBefore.keys) {
        if (previous.containsKey(path)) continue;
        final a = localBefore[path];
        final b = cloudBefore[path];
        final a2 = localAfter[path];
        final b2 = cloudAfter[path];
        if (a == null ||
            b == null ||
            a2 == null ||
            b2 == null ||
            a.fingerprint.isEmpty ||
            a.fingerprint != b.fingerprint ||
            !_unchanged(a, a2) ||
            !_unchanged(b, b2)) {
          continue;
        }
        previous[path] = PreviousVersions(local: a2, cloud: b2);
        recorded.add(path);
      }
      checkNetwork();
      if (recorded.isNotEmpty) {
        if (verifyBeforeSave != null) {
          await verifyBeforeSave!(
            Map.unmodifiable({
              for (final path in recorded) path: previous[path]!,
            }),
          );
          checkNetwork();
        }
        await history.save(pairId, previous);
      }
      recorded.sort();
      return List.unmodifiable(recorded);
    } finally {
      await lease.release();
    }
  }

  bool _unchanged(FileVersion a, FileVersion b) =>
      a.fingerprint == b.fingerprint &&
      a.modifiedAt.isAtSameMomentAs(b.modifiedAt);

  Map<String, FileVersion> _index(LocalSnapshot snapshot) {
    final result = <String, FileVersion>{};
    final directories = <String>{};
    bool validPath(String value) =>
        value.isNotEmpty &&
        !value.contains(r'\') &&
        value
            .split('/')
            .every((part) => part.isNotEmpty && part != '.' && part != '..');
    for (final directory in snapshot.directories) {
      if (!validPath(directory) || !directories.add(directory)) {
        throw FormatException('Cartella non valida o duplicata: $directory');
      }
    }
    for (final file in snapshot.files) {
      if (file.path.isEmpty ||
          file.path.contains(r'\') ||
          file.path
              .split('/')
              .any((part) => part.isEmpty || part == '.' || part == '..') ||
          result.containsKey(file.path)) {
        throw FormatException('Percorso non valido o duplicato: ${file.path}');
      }
      if (file.version.fingerprint.isEmpty) {
        throw StateError('Impronta file non disponibile');
      }
      result[file.path] = file.version;
    }
    for (final path in {...result.keys, ...directories}) {
      final parts = path.split('/');
      for (var i = 1; i < parts.length; i++) {
        directories.add(parts.take(i).join('/'));
      }
    }
    if (result.keys.any(directories.contains)) {
      throw StateError('Scansione con conflitto file e cartella');
    }
    return result;
  }
}

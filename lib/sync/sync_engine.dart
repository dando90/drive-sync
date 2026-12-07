import 'storage.dart';
import 'sync_planner.dart';

class SyncReport {
  const SyncReport({required this.completed, required this.conflicts});
  final int completed;
  final List<String> conflicts;
}

/// Coordinates complete scans and persists each verified result independently.
/// Callers must prevent concurrent runs for the same folder pair.
class SyncEngine {
  SyncEngine({required this.local, required this.cloud, required this.history});
  final ConditionalFileStore local;
  final ConditionalFileStore cloud;
  final SyncHistory history;
  final SyncPlanner _planner = const SyncPlanner();

  Future<SyncReport> run({
    required String pairId,
    required SyncDirection direction,
    required bool Function() networkPermitted,
    void Function(String path, SyncAction action)? onProgress,
  }) async {
    void checkNetwork() {
      if (!networkPermitted()) throw StateError('Rete non consentita');
    }

    checkNetwork();
    final previous = Map<String, PreviousVersions>.of(
      await history.load(pairId),
    );
    final localFiles = _index(await local.scan());
    checkNetwork();
    final cloudFiles = _index(await cloud.scan());
    checkNetwork();
    final paths = {
      ...previous.keys,
      ...localFiles.keys,
      ...cloudFiles.keys,
    }.toList()..sort();
    final conflicts = <String>[];
    var completed = 0;
    for (final path in paths) {
      checkNetwork();
      final localVersion = localFiles[path]?.version;
      final cloudVersion = cloudFiles[path]?.version;
      final action = _planner.decide(
        direction: direction,
        local: localVersion,
        cloud: cloudVersion,
        previous: previous[path],
      );
      onProgress?.call(path, action);
      if (action == SyncAction.conflict) {
        conflicts.add(path);
        continue;
      }
      // Re-read metadata before mutating: a stale scan must not overwrite edits.
      if (action != SyncAction.none) {
        final currentLocal = _index(await local.scan())[path]?.version;
        checkNetwork();
        final currentCloud = _index(await cloud.scan())[path]?.version;
        checkNetwork();
        if (!_unchanged(currentLocal, localVersion) ||
            !_unchanged(currentCloud, cloudVersion)) {
          conflicts.add(path);
          continue;
        }
      }
      switch (action) {
        case SyncAction.upload:
          await cloud.writeIfUnchanged(
            path,
            cloudVersion,
            local.readIfUnchanged(path, localVersion!),
          );
        case SyncAction.download:
          await local.writeIfUnchanged(
            path,
            localVersion,
            cloud.readIfUnchanged(path, cloudVersion!),
          );
        case SyncAction.deleteLocal:
          await local.deleteIfUnchanged(path, localVersion!);
        case SyncAction.deleteCloud:
          await cloud.deleteIfUnchanged(path, cloudVersion!);
        case SyncAction.conflict:
        case SyncAction.none:
          break;
      }
      checkNetwork();
      final verifiedLocal = _index(await local.scan())[path]?.version;
      checkNetwork();
      final verifiedCloud = _index(await cloud.scan())[path]?.version;
      checkNetwork();
      final valid = switch (action) {
        SyncAction.upload =>
          verifiedLocal != null &&
              _unchanged(verifiedLocal, localVersion) &&
              _same(verifiedLocal, verifiedCloud),
        SyncAction.download =>
          verifiedCloud != null &&
              _unchanged(verifiedCloud, cloudVersion) &&
              _same(verifiedLocal, verifiedCloud),
        SyncAction.deleteLocal =>
          verifiedLocal == null && _unchanged(verifiedCloud, cloudVersion),
        SyncAction.deleteCloud =>
          verifiedCloud == null && _unchanged(verifiedLocal, localVersion),
        SyncAction.none =>
          _unchanged(verifiedLocal, localVersion) &&
              _unchanged(verifiedCloud, cloudVersion),
        SyncAction.conflict => false,
      };
      if (!valid) throw StateError('Verifica non riuscita: $path');
      // Do not turn ignored, one-sided or divergent files into a baseline.
      // In particular, a destination file present on first run remains
      // untracked until both copies agree or an explicit transfer succeeds.
      if (action == SyncAction.none && !_same(verifiedLocal, verifiedCloud)) {
        continue;
      }
      if (verifiedLocal == null && verifiedCloud == null) {
        previous.remove(path);
      } else {
        previous[path] = PreviousVersions(
          local: verifiedLocal,
          cloud: verifiedCloud,
        );
      }
      await history.save(pairId, Map<String, PreviousVersions>.of(previous));
      if (action != SyncAction.none) completed++;
    }
    checkNetwork();
    return SyncReport(
      completed: completed,
      conflicts: List.unmodifiable(conflicts),
    );
  }

  Map<String, StoredFile> _index(List<StoredFile> files) {
    final result = <String, StoredFile>{};
    for (final file in files) {
      final parts = file.path.split('/');
      if (file.path.isEmpty ||
          parts.any((p) => p.isEmpty || p == '.' || p == '..') ||
          file.path.contains(r'\')) {
        throw StateError('Percorso non valido: ${file.path}');
      }
      if (result.containsKey(file.path)) {
        throw StateError('Percorso duplicato: ${file.path}');
      }
      if (file.version.fingerprint.isEmpty) {
        throw StateError('Impronta file non disponibile');
      }
      result[file.path] = file;
    }
    return result;
  }

  bool _same(FileVersion? a, FileVersion? b) =>
      a == null ? b == null : b != null && a.fingerprint == b.fingerprint;

  bool _unchanged(FileVersion? a, FileVersion? b) => a == null
      ? b == null
      : b != null &&
            a.fingerprint == b.fingerprint &&
            a.modifiedAt.isAtSameMomentAs(b.modifiedAt);
}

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
    final localSnapshot = _index(await local.scanSnapshot());
    checkNetwork();
    final cloudSnapshot = _index(await cloud.scanSnapshot());
    checkNetwork();
    final paths = {
      ...previous.keys,
      ...localSnapshot.files.keys,
      ...cloudSnapshot.files.keys,
    }.toList()..sort();
    final conflicts = <String>[];
    var completed = 0;
    for (final path in paths) {
      checkNetwork();
      if (_typeConflict(path, localSnapshot, cloudSnapshot)) {
        conflicts.add(path);
        continue;
      }
      final localVersion = localSnapshot.files[path]?.version;
      final cloudVersion = cloudSnapshot.files[path]?.version;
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
      // A one-sided entry ignored by the direction cannot become a common
      // baseline. Since it causes no mutation, no per-file rescan is needed.
      if (action == SyncAction.none && !_same(localVersion, cloudVersion)) {
        continue;
      }
      // The persisted shared baseline already describes both snapshots. No
      // transfer or history write is needed; a later change remains visible to
      // the next scan. Newly matched or metadata-changed files still go through
      // the verification below before their baseline can be recorded.
      final old = previous[path];
      if (action == SyncAction.none &&
          localVersion != null &&
          cloudVersion != null &&
          old?.local != null &&
          old?.cloud != null &&
          _same(localVersion, cloudVersion) &&
          _unchanged(localVersion, old!.local) &&
          _unchanged(cloudVersion, old.cloud)) {
        continue;
      }
      // Re-read metadata before mutating: a stale scan must not overwrite edits.
      if (action != SyncAction.none) {
        final currentLocalSnapshot = _index(await local.scanSnapshot());
        checkNetwork();
        final currentCloudSnapshot = _index(await cloud.scanSnapshot());
        checkNetwork();
        if (_typeConflict(path, currentLocalSnapshot, currentCloudSnapshot) ||
            !_unchanged(
              currentLocalSnapshot.files[path]?.version,
              localVersion,
            ) ||
            !_unchanged(
              currentCloudSnapshot.files[path]?.version,
              cloudVersion,
            )) {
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
      final verifiedLocalSnapshot = _index(await local.scanSnapshot());
      checkNetwork();
      final verifiedCloudSnapshot = _index(await cloud.scanSnapshot());
      checkNetwork();
      if (_typeConflict(path, verifiedLocalSnapshot, verifiedCloudSnapshot)) {
        throw StateError('Conflitto file e cartella: $path');
      }
      final verifiedLocal = verifiedLocalSnapshot.files[path]?.version;
      final verifiedCloud = verifiedCloudSnapshot.files[path]?.version;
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

  _Snapshot _index(LocalSnapshot snapshot) {
    final result = <String, StoredFile>{};
    final directories = <String>{};
    bool validPath(String value) =>
        value.isNotEmpty &&
        !value.contains(r'\') &&
        value.split('/').every((p) => p.isNotEmpty && p != '.' && p != '..');
    void addParents(String value) {
      final parts = value.split('/');
      for (var i = 1; i < parts.length; i++) {
        directories.add(parts.take(i).join('/'));
      }
    }

    for (final directory in snapshot.directories) {
      if (!validPath(directory) || !directories.add(directory)) {
        throw StateError('Cartella non valida o duplicata: $directory');
      }
      // Explicit directories can include implicit parents in any order.
    }
    for (final file in snapshot.files) {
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
      addParents(file.path);
    }
    for (final directory in snapshot.directories) {
      addParents(directory);
    }
    if (result.keys.any(directories.contains)) {
      throw StateError('Scansione con conflitto file e cartella');
    }
    return _Snapshot(result, directories);
  }

  bool _typeConflict(String path, _Snapshot local, _Snapshot cloud) {
    if ((local.files.containsKey(path) && cloud.directories.contains(path)) ||
        (cloud.files.containsKey(path) && local.directories.contains(path)) ||
        (local.directories.contains(path) && !local.files.containsKey(path)) ||
        (cloud.directories.contains(path) && !cloud.files.containsKey(path))) {
      return true;
    }
    final parts = path.split('/');
    for (var i = 1; i < parts.length; i++) {
      final parent = parts.take(i).join('/');
      if (local.files.containsKey(parent) || cloud.files.containsKey(parent)) {
        return true;
      }
    }
    return false;
  }

  bool _same(FileVersion? a, FileVersion? b) =>
      a == null ? b == null : b != null && a.fingerprint == b.fingerprint;

  bool _unchanged(FileVersion? a, FileVersion? b) => a == null
      ? b == null
      : b != null &&
            a.fingerprint == b.fingerprint &&
            a.modifiedAt.isAtSameMomentAs(b.modifiedAt);
}

class _Snapshot {
  _Snapshot(this.files, this.directories);
  final Map<String, StoredFile> files;
  final Set<String> directories;
}

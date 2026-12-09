import 'dart:async';
import 'dart:typed_data';

import 'sync_planner.dart';

/// Paths are relative to a selected root; implementations must reject traversal.
class StoredFile {
  const StoredFile({required this.path, required this.version});
  final String path;
  final FileVersion version;
}

/// Complete local scan including empty directories.
class LocalSnapshot {
  const LocalSnapshot({required this.files, this.directories = const []});
  final List<StoredFile> files;
  final List<String> directories;
}

/// Platform-specific directory implementation. An incomplete or failed scan
/// must throw, never report missing files as an empty directory.
abstract interface class FileStore {
  Future<List<StoredFile>> scan();
  Stream<Uint8List> read(String path);
  Future<void> write(String path, Stream<Uint8List> bytes);
  Future<void> delete(String path);
}

/// A complete inventory includes empty directories and all file/directory
/// collisions; it must throw rather than hide incomplete results.
abstract interface class SnapshotSource {
  Future<LocalSnapshot> scanSnapshot();
}

abstract interface class SnapshotFileStore
    implements FileStore, SnapshotSource {}

/// A store able to enforce version preconditions at the actual mutation.
/// Implementations must reject a changed or ambiguous target without modifying
/// it, including collisions with a directory or a file in a parent component;
/// null means that the target must still be absent. Reads must return the
/// expected immutable content or fail without allowing a partial write to be
/// committed. A preflight scan alone does not satisfy this contract.
abstract interface class ConditionalFileStore implements SnapshotFileStore {
  Stream<Uint8List> readIfUnchanged(String path, FileVersion expected);
  Future<void> writeIfUnchanged(
    String path,
    FileVersion? expected,
    Stream<Uint8List> bytes,
  );
  Future<void> deleteIfUnchanged(String path, FileVersion expected);
}

/// Persist only successful, verified results; a partial scan is not a baseline.
abstract interface class SyncHistory {
  Future<Map<String, PreviousVersions>> load(String pairId);
  Future<void> save(String pairId, Map<String, PreviousVersions> versions);
}

/// A history store with a lifecycle managed by the composition layer.
abstract interface class HistoryStore implements SyncHistory {
  Future<void> close();
}

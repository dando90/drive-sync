import 'dart:async';
import 'dart:typed_data';

import 'sync_planner.dart';

/// Paths are relative to a selected root; implementations must reject traversal.
class StoredFile {
  const StoredFile({required this.path, required this.version});
  final String path;
  final FileVersion version;
}

/// Platform-specific directory implementation. An incomplete or failed scan
/// must throw, never report missing files as an empty directory.
abstract interface class FileStore {
  Future<List<StoredFile>> scan();
  Stream<Uint8List> read(String path);
  Future<void> write(String path, Stream<Uint8List> bytes);
  Future<void> delete(String path);
}

/// Persist only successful, verified results; a partial scan is not a baseline.
abstract interface class SyncHistory {
  Future<Map<String, PreviousVersions>> load(String pairId);
  Future<void> save(String pairId, Map<String, PreviousVersions> versions);
}

import '../ports/local_folders.dart';
import '../sync/storage.dart';

/// Adapts the selected local tree without exposing any mutation operations.
class LocalFolderSnapshotSource implements SnapshotSource {
  LocalFolderSnapshotSource({required this.folders, required this.treeUri});
  final LocalFolders folders;
  final String treeUri;

  @override
  Future<LocalSnapshot> scanSnapshot() {
    if (treeUri.isEmpty) {
      throw const FormatException('Cartella locale non valida');
    }
    return folders.scan(treeUri);
  }
}

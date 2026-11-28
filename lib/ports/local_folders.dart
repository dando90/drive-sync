import '../sync/storage.dart';
import '../sync/sync_planner.dart';
import '../sync/upload_source.dart';

/// User-selected local tree access, implemented separately on each platform.
abstract interface class LocalFolders {
  Future<String?> pickFolder();
  Future<LocalSnapshot> scan(String treeUri);

  /// Read a single root file with verified metadata and content fingerprint.
  Future<FileVersion> inspectRootFile(String treeUri, String name);
  Future<FileVersion> inspectRelativeFile(String treeUri, String path);

  /// Reject missing, ambiguous or changed files before exposing a source.
  /// The fingerprint must match [expected], even if the path still exists.
  Future<UploadSource> openSource(
    String treeUri,
    String path,
    FileVersion expected,
  );
}

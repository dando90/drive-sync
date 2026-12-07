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

  /// Null means confirmed absence after a complete traversal; inaccessible,
  /// incomplete, ambiguous or directory-conflicting paths must throw.
  Future<FileVersion?> inspectFileIfPresent(String treeUri, String path);

  /// Diagnostic only: a positive result is not a guarantee of safe writes.
  /// Implementations must not write or truncate any content.
  Future<bool> probeNonDestructiveAppendAccess(String treeUri, String path);

  /// Debug-only experiment: creates a disposable file in a test directory and
  /// returns its name and result. The file is never removed automatically.
  Future<({String name, bool passed, String? issue})> probeDisposableAppend(
    String treeUri,
  );

  /// Reject missing, ambiguous or changed files before exposing a source.
  /// The fingerprint must match [expected], even if the path still exists.
  Future<UploadSource> openSource(
    String treeUri,
    String path,
    FileVersion expected,
  );
}

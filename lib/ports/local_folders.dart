import '../sync/storage.dart';
import '../sync/sync_planner.dart';
import '../sync/upload_source.dart';

/// User-selected local tree access, implemented separately on each platform.
abstract interface class LocalFolders {
  Future<String?> pickFolder();
  Future<LocalSnapshot> scan(String treeUri);
  Future<UploadSource> openSource(
    String treeUri,
    String path,
    FileVersion expected,
  );
}

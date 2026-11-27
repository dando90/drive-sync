import '../sync/storage.dart';

/// User-selected local tree access, implemented separately on each platform.
abstract interface class LocalFolders {
  Future<String?> pickFolder();
  Future<LocalSnapshot> scan(String treeUri);
}

import '../ports/local_folders.dart';
import '../sync/storage.dart';
import '../sync/sync_planner.dart';
import '../sync/upload_source.dart';
import 'android_tree_scanner.dart';
import 'local_folder_picker.dart';

class AndroidLocalFolders implements LocalFolders {
  AndroidLocalFolders({LocalFolderPicker? picker, AndroidTreeScanner? scanner})
    : _picker = picker ?? LocalFolderPicker(),
      _scanner = scanner ?? AndroidTreeScanner();
  final LocalFolderPicker _picker;
  final AndroidTreeScanner _scanner;

  @override
  Future<String?> pickFolder() => _picker.pick();

  @override
  Future<LocalSnapshot> scan(String treeUri) async {
    final result = await _scanner.scanSnapshot(treeUri);
    return LocalSnapshot(files: result.files, directories: result.directories);
  }

  @override
  Future<FileVersion> inspectRootFile(String treeUri, String name) async =>
      (await _scanner.scanRootFile(treeUri, name)).version;

  @override
  Future<FileVersion> inspectRelativeFile(String treeUri, String path) async =>
      (await _scanner.scanRelativeFile(treeUri, path)).version;

  @override
  Future<FileVersion?> inspectFileIfPresent(
    String treeUri,
    String path,
  ) async =>
      (await _scanner.inspectRelativeFileIfPresent(treeUri, path))?.version;

  @override
  Future<UploadSource> openSource(
    String treeUri,
    String path,
    FileVersion expected,
  ) async {
    final file = path.contains('/')
        ? await _scanner.scanRelativeFile(treeUri, path)
        : await _scanner.scanRootFile(treeUri, path);
    if (file.version.fingerprint != expected.fingerprint) {
      throw StateError('File locale non trovato o modificato');
    }
    return AndroidUploadSource(file);
  }
}

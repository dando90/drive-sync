import '../ports/local_folders.dart';
import '../sync/storage.dart';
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
}

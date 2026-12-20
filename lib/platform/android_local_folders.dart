import '../ports/local_folders.dart';
import '../sync/storage.dart';
import '../sync/sync_planner.dart';
import '../sync/upload_source.dart';
import 'android_tree_scanner.dart';
import 'android_append_access_probe.dart';
import 'package:flutter/services.dart';
import 'local_folder_picker.dart';

class AndroidLocalFolders implements LocalFolders {
  AndroidLocalFolders({
    LocalFolderPicker? picker,
    AndroidTreeScanner? scanner,
    AndroidAppendAccessProbe? appendProbe,
  }) : _picker = picker ?? LocalFolderPicker(),
       _scanner = scanner ?? AndroidTreeScanner(),
       _appendProbe = appendProbe ?? AndroidAppendAccessProbe();
  factory AndroidLocalFolders.background() => AndroidLocalFolders(
    scanner: AndroidTreeScanner(
      channel: const MethodChannel('it.drivesync/background_folders'),
    ),
  );
  final LocalFolderPicker _picker;
  final AndroidTreeScanner _scanner;
  final AndroidAppendAccessProbe _appendProbe;

  @override
  Future<({String name, bool passed, String? issue})> probeDisposableAppend(
    String treeUri,
  ) async {
    final tree = Uri.tryParse(treeUri);
    if (tree?.scheme != 'content' ||
        tree?.authority != 'com.android.externalstorage.documents') {
      throw const FormatException('Cartella di prova non valida');
    }
    final result = await const MethodChannel('it.drivesync/folders')
        .invokeMapMethod<String, dynamic>('probeDisposableAppend', {
          'treeUri': treeUri,
        });
    final name = result?['name'];
    final passed = result?['passed'];
    final issue = result?['issue'];
    if (name is! String ||
        !RegExp(r'^drivesync-prova-[a-f0-9]{32}\.bin$').hasMatch(name) ||
        passed is! bool ||
        (issue != null &&
            !{
              'busy',
              'folder_not_empty',
              'access',
              'lock',
              'unknown',
            }.contains(issue)) ||
        (passed && issue != null) ||
        (!passed && issue == null)) {
      throw StateError('Risultato della prova non disponibile');
    }
    return (name: name, passed: passed, issue: issue as String?);
  }

  @override
  Future<bool> probeNonDestructiveAppendAccess(String treeUri, String path) =>
      _appendProbe.probe(treeUri, path);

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
    return _scanner.openUploadSource(file);
  }
}

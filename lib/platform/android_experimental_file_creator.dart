import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import '../sync/sync_planner.dart';
import 'android_tree_scanner.dart';

/// Debug-only, unconnected creation probe. The caller must durably record
/// "creating" before invocation and must never retry an uncertain result.
/// This does not implement NewFileDestination or write any file contents.
class AndroidExperimentalFileCreator {
  AndroidExperimentalFileCreator({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('it.drivesync/folders');
  final MethodChannel _channel;

  Future<AndroidScannedFile> create(String treeUri, String path) async {
    final tree = Uri.tryParse(treeUri);
    if (tree?.scheme != 'content' ||
        tree?.authority != 'com.android.externalstorage.documents' ||
        path.contains(r'\') ||
        path
            .split('/')
            .any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Destinazione non valida');
    }
    final result = await _channel.invokeMapMethod<String, Object?>(
      'createExperimentalDownloadFile',
      {'treeUri': treeUri, 'path': path},
    );
    final uri = result?['uri'];
    final modified = result?['modifiedMillis'];
    if (result?['type'] != 'file' ||
        result?['path'] != path ||
        result?['size'] != 0 ||
        result?['sha256'] != sha256.convert([]).toString() ||
        uri is! String ||
        Uri.tryParse(uri)?.scheme != 'content' ||
        Uri.tryParse(uri)?.authority != tree!.authority ||
        modified is! int ||
        modified <= 0) {
      throw StateError('Documento creato non verificabile');
    }
    return AndroidScannedFile(
      path: path,
      uri: uri,
      size: 0,
      version: FileVersion(
        fingerprint: result!['sha256'] as String,
        modifiedAt: DateTime.fromMillisecondsSinceEpoch(modified, isUtc: true),
      ),
    );
  }
}

import 'package:flutter/services.dart';

/// A point-in-time directory lookup through the original tree grant.
/// Null means absence; files, incomplete results and ambiguity throw.
class AndroidDirectoryTargetInspector {
  AndroidDirectoryTargetInspector({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('it.drivesync/folders');
  final MethodChannel _channel;

  Future<String?> inspect(String treeUri, String path) async {
    final tree = Uri.tryParse(treeUri);
    final parts = path.split('/');
    if (tree?.scheme != 'content' ||
        tree?.authority != 'com.android.externalstorage.documents' ||
        path.contains(r'\') ||
        parts.any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Cartella non valida');
    }
    final result = await _channel.invokeMapMethod<String, Object?>(
      'inspectDownloadTarget',
      {'treeUri': treeUri, 'path': path},
    );
    final parent = Uri.tryParse(result?['parentUri'] as String? ?? '');
    final exists = result?['exists'];
    if (parent?.scheme != 'content' ||
        parent?.authority != tree!.authority ||
        result?['name'] != parts.last ||
        exists is! bool) {
      throw const FormatException('Cartella non verificabile');
    }
    if (!exists) return null;
    final id = result?['documentUri'];
    final document = id is String ? Uri.tryParse(id) : null;
    if (result?['isDirectory'] != true ||
        document?.scheme != 'content' ||
        document?.authority != tree.authority) {
      throw StateError('Percorso locale non è una cartella verificabile');
    }
    return id as String;
  }
}

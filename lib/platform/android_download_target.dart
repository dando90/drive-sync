import 'package:flutter/services.dart';

/// A point-in-time SAF preflight, not a reservation or permission to replace.
class AndroidDownloadTarget {
  const AndroidDownloadTarget({
    required this.parentUri,
    required this.name,
    required this.exists,
  });
  final String parentUri;
  final String name;
  final bool exists;
}

class AndroidDownloadTargetInspector {
  AndroidDownloadTargetInspector({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('it.drivesync/folders');
  final MethodChannel _channel;

  Future<AndroidDownloadTarget> inspect(String treeUri, String path) async {
    final parts = path.split('/');
    final tree = Uri.tryParse(treeUri);
    if (tree == null ||
        tree.scheme != 'content' ||
        tree.authority.isEmpty ||
        path.contains(r'\') ||
        parts.any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Destinazione non valida');
    }
    final result = await _channel.invokeMapMethod<String, Object?>(
      'inspectDownloadTarget',
      {'treeUri': treeUri, 'path': path},
    );
    final uri = result?['parentUri'];
    final name = result?['name'];
    final exists = result?['exists'];
    final parent = uri is String ? Uri.tryParse(uri) : null;
    if (uri is! String ||
        parent == null ||
        parent.scheme != 'content' ||
        parent.authority != tree.authority ||
        name != parts.last ||
        exists is! bool) {
      throw const FormatException('Destinazione non valida');
    }
    return AndroidDownloadTarget(
      parentUri: uri,
      name: name as String,
      exists: exists,
    );
  }
}

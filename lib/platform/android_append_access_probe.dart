import 'package:flutter/services.dart';

/// A debug-only diagnostic, not a capability guarantee. No bytes are written.
class AndroidAppendAccessProbe {
  AndroidAppendAccessProbe({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('it.drivesync/folders');
  final MethodChannel _channel;

  Future<bool> probe(String treeUri, String path) async {
    final tree = Uri.tryParse(treeUri);
    if (tree?.scheme != 'content' ||
        tree?.authority != 'com.android.externalstorage.documents' ||
        path.contains(r'\') ||
        path
            .split('/')
            .any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Destinazione non valida');
    }
    final result = await _channel.invokeMethod<bool>(
      'probeExperimentalAppendAccess',
      {'treeUri': treeUri, 'path': path},
    );
    if (result == null) throw StateError('Verifica non disponibile');
    return result;
  }
}

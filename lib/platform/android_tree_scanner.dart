import 'package:flutter/services.dart';

import '../sync/storage.dart';
import '../sync/sync_planner.dart';

/// Read-only Android Storage Access Framework inventory. The native side hashes
/// each file and fails the entire scan on errors or ambiguous directory names.
class AndroidTreeScanner {
  AndroidTreeScanner({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('it.drivesync/folders');
  final MethodChannel _channel;

  Future<List<StoredFile>> scan(String treeUri) async {
    final raw = await _channel
        .invokeListMethod<Object?>('scanTree', {'treeUri': treeUri});
    if (raw == null)
      throw const FormatException('Scansione locale non disponibile');
    final result = <StoredFile>[];
    final names = <String>{};
    for (final entry in raw) {
      if (entry is! Map ||
          entry['path'] is! String ||
          entry['sha256'] is! String ||
          entry['modifiedMillis'] is! int) {
        throw const FormatException('Metadati locali non validi');
      }
      final path = entry['path'] as String;
      final digest = entry['sha256'] as String;
      final modified = entry['modifiedMillis'] as int;
      if (path.isEmpty ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest) ||
          modified <= 0 ||
          !names.add(path)) {
        throw const FormatException('File locale non valido o duplicato');
      }
      result.add(StoredFile(
          path: path,
          version: FileVersion(
              fingerprint: digest,
              modifiedAt:
                  DateTime.fromMillisecondsSinceEpoch(modified, isUtc: true))));
    }
    return result;
  }
}

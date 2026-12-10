import '../sync/recover_published_download.dart';
import 'android_tree_scanner.dart';

/// Read-only inspection of a journaled SAF destination. A successful result
/// does not make SAF writes atomic or prevent changes after the inspection.
class AndroidRecoveryInspector {
  AndroidRecoveryInspector(this.scanner);
  final AndroidTreeScanner scanner;

  Future<RecoveredFile> inspect(PublishedDownload record) async {
    final root = Uri.tryParse(record.localRoot);
    final expected = Uri.tryParse(record.localId);
    if (root == null ||
        root.scheme != 'content' ||
        root.authority.isEmpty ||
        expected == null ||
        expected.scheme != 'content' ||
        expected.authority != root.authority) {
      throw const FormatException('Identità locale non valida');
    }
    final file = await scanner.inspectRelativeFileIfPresent(
      record.localRoot,
      record.path,
    );
    if (file == null ||
        file.uri != record.localId ||
        Uri.tryParse(file.uri)?.authority != root.authority) {
      throw StateError('File locale non riconoscibile');
    }
    return RecoveredFile(id: file.uri, size: file.size, version: file.version);
  }
}

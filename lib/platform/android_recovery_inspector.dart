import '../sync/recover_published_download.dart';
import 'android_tree_scanner.dart';

/// Re-scans the exact SAF path; permission errors and ambiguities propagate.
class AndroidRecoveryInspector {
  AndroidRecoveryInspector(this.scanner);
  final AndroidTreeScanner scanner;

  Future<RecoveredFile> inspect(PublishedDownload record) async {
    final file = await scanner.scanRelativeFile(record.localRoot, record.path);
    return RecoveredFile(id: file.uri, size: file.size, version: file.version);
  }
}

import 'package:http/http.dart' as http;

import '../config/sync_settings.dart';
import '../sync/sync_preview.dart';
import 'drive_auth.dart';

/// Debug-only transfer on disposable folders; not a production sync API.
abstract interface class ExperimentalDownload {
  Future<void> createEmptyDirectory({
    required FolderPair pair,
    required String path,
    required DriveAuth auth,
    required http.Client client,
    required bool Function() permitted,
  });
  Future<void> run({
    required FolderPair pair,
    required String path,
    required PreviewDownload? preview,
    required DriveAuth auth,
    required http.Client client,
    required bool Function() permitted,
    void Function(int received, int total)? onProgress,
  });
}

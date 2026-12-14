import 'sync_preview.dart';

class UploadBatchResult {
  const UploadBatchResult({
    required this.completed,
    required this.cleanupPending,
    this.failedPath,
    this.error,
  });
  final int completed;
  final bool cleanupPending;
  final String? failedPath;
  final Object? error;
}

/// Runs only previously eligible uploads in order, stopping on the
/// first error so the caller can refresh the preview before trying again.
class UploadBatch {
  const UploadBatch();

  Future<UploadBatchResult> run({
    required Iterable<PreviewItem> items,
    required bool Function() permitted,
    required Future<bool> Function(PreviewItem) upload,
    void Function(int completed, int total, String path)? onProgress,
    Future<void> Function(int completed, int total, bool cleanupPending)?
    onCompleted,
  }) async {
    final candidates = items
        .where((item) => item.newRemoteFile)
        .toList(growable: false);
    final paths = <String>{};
    for (final item in candidates) {
      if (item.path.isEmpty ||
          item.path.contains(r'\') ||
          item.path
              .split('/')
              .any((part) => part.isEmpty || part == '.' || part == '..') ||
          !paths.add(item.path)) {
        throw const FormatException('Elenco caricamenti non valido');
      }
    }
    var completed = 0;
    var cleanupPending = false;
    for (final item in candidates) {
      try {
        if (!permitted()) {
          throw StateError('Rete non consentita o app non attiva');
        }
        onProgress?.call(completed, candidates.length, item.path);
        final pending = await upload(item);
        cleanupPending = pending || cleanupPending;
        completed++;
      } catch (error) {
        return UploadBatchResult(
          completed: completed,
          cleanupPending: cleanupPending,
          failedPath: item.path,
          error: error,
        );
      }
      // This callback records display-only progress. A failure to persist it
      // must not turn a verified upload into a failed transfer or repeat it.
      try {
        await onCompleted?.call(completed, candidates.length, cleanupPending);
      } catch (_) {
        // The transactional upload history remains the source of truth.
      }
    }
    return UploadBatchResult(
      completed: completed,
      cleanupPending: cleanupPending,
    );
  }
}

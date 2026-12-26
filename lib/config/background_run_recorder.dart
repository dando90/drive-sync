import '../sync/background_sync_runner.dart';
import 'background_run_repository.dart';

/// Serializes best-effort display updates so stale progress cannot overwrite
/// the final result. Progress is sampled to avoid a write for every small file.
class BackgroundRunRecorder {
  BackgroundRunRecorder({required this.startedAt, required this.save})
    : _clock = Stopwatch()..start();
  final DateTime startedAt;
  final Future<void> Function(BackgroundRunSummary) save;
  final Stopwatch _clock;
  Future<void> _pending = Future.value();
  int? _lastWriteMs;
  int? _completed;
  int? _total;
  bool _closed = false;

  Future<void> start() => _enqueue(BackgroundRunSummary(startedAt: startedAt));

  void progress(int completed, int total) {
    if (_closed || completed < 0 || total < 0 || completed > total) return;
    _completed = completed;
    _total = total;
    final now = _clock.elapsedMilliseconds;
    if (_lastWriteMs != null && now - _lastWriteMs! < 1000) return;
    _lastWriteMs = now;
    _enqueue(
      BackgroundRunSummary(
        startedAt: startedAt,
        completedUploads: completed,
        totalUploads: total,
        countsTransfers: true,
      ),
    );
  }

  Future<void> finish(BackgroundRunStatus status) {
    _closed = true;
    return _enqueue(
      BackgroundRunSummary(
        startedAt: startedAt,
        finishedAt: DateTime.now().toUtc(),
        status: status,
        completedUploads: _completed,
        totalUploads: _total,
        countsTransfers: true,
      ),
    );
  }

  Future<void> _enqueue(BackgroundRunSummary summary) {
    _pending = _pending.then((_) => save(summary)).catchError((Object _) {});
    return _pending;
  }
}

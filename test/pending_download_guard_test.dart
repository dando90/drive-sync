import 'package:drivesync/ports/download_recovery.dart';
import 'package:drivesync/sync/pending_download_guard.dart';
import 'package:drivesync/sync/storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'recognize_matching_widget_test.dart' show PreviewGuard;

class TestHistory extends Fake
    implements
        HistoryStore,
        DownloadRecoveryStore,
        LocalDirectoryRecoveryStore {
  TestHistory(this.guard);
  final PreviewGuard guard;
  bool pending = false;
  bool closed = false;
  bool failClose = false;
  bool pendingDirectory = false;
  @override
  Future<List<PendingLocalDirectory>> pendingLocalDirectories(
    String pairId,
  ) async => pendingDirectory
      ? [const PendingLocalDirectory(path: 'a', phase: 'creating')]
      : [];
  @override
  Future<List<PendingDownload>> pendingDownloads(String pairId) async {
    expect(guard.busy, isTrue);
    expect(pairId, 'pair');
    return pending ? [const PendingDownload(path: 'a', phase: 'created')] : [];
  }

  @override
  Future<void> close() async {
    closed = true;
    if (failClose) throw StateError('close failed');
  }
}

void main() {
  test('blocks when a local directory creation needs recovery', () async {
    final delegate = PreviewGuard();
    final history = TestHistory(delegate)..pendingDirectory = true;
    final guard = PendingDownloadGuard(
      delegate: delegate,
      openHistory: () async => history,
    );
    await expectLater(
      guard.tryAcquire('pair'),
      throwsA(isA<PendingDownloadsExist>()),
    );
    expect(delegate.busy, isFalse);
  });
  test(
    'checks under the lease and retains it for an allowed mutation',
    () async {
      final delegate = PreviewGuard();
      final history = TestHistory(delegate);
      final guard = PendingDownloadGuard(
        delegate: delegate,
        openHistory: () async => history,
      );
      final lease = await guard.tryAcquire('pair');
      expect(lease, isNotNull);
      expect(history.closed, isTrue);
      expect(delegate.busy, isTrue);
      expect(await guard.tryAcquire('pair'), isNull);
      await lease!.release();
      expect(delegate.busy, isFalse);
    },
  );
  test('rejects pending downloads and releases the lease', () async {
    final delegate = PreviewGuard();
    final history = TestHistory(delegate)..pending = true;
    final guard = PendingDownloadGuard(
      delegate: delegate,
      openHistory: () async => history,
    );
    await expectLater(
      guard.tryAcquire('pair'),
      throwsA(isA<PendingDownloadsExist>()),
    );
    expect(history.closed, isTrue);
    expect(delegate.busy, isFalse);
  });
  test(
    'fails closed and releases the lease if checking or closing fails',
    () async {
      final delegate = PreviewGuard();
      final guard = PendingDownloadGuard(
        delegate: delegate,
        openHistory: () async => TestHistory(delegate)..failClose = true,
      );
      await expectLater(guard.tryAcquire('pair'), throwsStateError);
      expect(delegate.busy, isFalse);
      final failing = PendingDownloadGuard(
        delegate: delegate,
        openHistory: () async => throw StateError('database unavailable'),
      );
      await expectLater(failing.tryAcquire('pair'), throwsStateError);
      expect(delegate.busy, isFalse);
    },
  );
}

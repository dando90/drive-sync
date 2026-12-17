import 'dart:async';

/// A run lease conservatively prevents concurrent synchronization runs.
abstract interface class SyncRunLease {
  Future<void> release();
}

abstract interface class SyncRunGuard {
  /// Returns null if any run or unrecovered interrupted run holds the lease.
  Future<SyncRunLease?> tryAcquire(String pairId);
}

/// A sequential child scope of an already-held lease. It never releases the
/// owner and cannot be used for a different pair. Closing waits for any loan,
/// so an unawaited operation cannot outlive the underlying lock.
class ScopedRunGuard implements SyncRunGuard {
  ScopedRunGuard({required this.pairId, required SyncRunLease owner})
    : _owner = owner;
  final String pairId;
  final SyncRunLease _owner;
  bool isOwnedBy(SyncRunLease lease) => identical(_owner, lease);
  bool _closing = false;
  Completer<void>? _loan;

  @override
  Future<SyncRunLease?> tryAcquire(String requestedPairId) async {
    if (_closing || requestedPairId != pairId || _loan != null) return null;
    final loan = Completer<void>();
    _loan = loan;
    return _ScopedRunLease(_owner, () {
      if (identical(_loan, loan)) _loan = null;
      if (!loan.isCompleted) loan.complete();
    });
  }

  /// Stops new loans and waits for existing work; the caller owns the lease.
  Future<void> close() async {
    _closing = true;
    await _loan?.future;
  }
}

class _ScopedRunLease implements SyncRunLease {
  _ScopedRunLease(this._owner, this._onRelease);
  final SyncRunLease _owner;
  final void Function() _onRelease;
  bool _released = false;
  @override
  Future<void> release() async {
    if (_released) return;
    _released = true;
    _onRelease();
  }
}

/// Returns the owner only while a scoped loan is active. Platform adapters
/// must call this immediately before each native operation, never cache it.
SyncRunLease? activePlatformLease(SyncRunLease lease) {
  if (lease is _ScopedRunLease) return lease._released ? null : lease._owner;
  return lease;
}

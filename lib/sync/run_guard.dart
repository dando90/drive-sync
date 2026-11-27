/// A run lease conservatively prevents concurrent synchronization runs.
abstract interface class SyncRunLease {
  Future<void> release();
}

abstract interface class SyncRunGuard {
  /// Returns null if any run or unrecovered interrupted run holds the lease.
  Future<SyncRunLease?> tryAcquire(String pairId);
}

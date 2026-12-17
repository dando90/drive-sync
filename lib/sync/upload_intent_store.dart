class PendingUploadVersion {
  const PendingUploadVersion({
    required this.identityHash,
    required this.sourceHash,
    required this.sourceModifiedAt,
  });
  final String identityHash;
  final String sourceHash;

  /// Null for uploads registered before the source timestamp was persisted.
  final DateTime? sourceModifiedAt;
}

/// Durable, non-secret index of an upload that may require reconciliation.
/// A session URL or token must never be stored here.
abstract interface class UploadIntentStore {
  Future<void> prepareUpload({
    required String pairId,
    required String path,
    required String identityHash,
    required String sourceHash,
    DateTime? sourceModifiedAt,
  });

  Future<bool> hasPendingUpload(String pairId, String path);

  /// Paths requiring reconciliation, including files no longer on either side.
  Future<List<String>> pendingUploadPaths(String pairId);

  Future<PendingUploadVersion?> pendingUploadVersion(
    String pairId,
    String path,
  );

  /// Remove only the exact intent after durable verification and cleanup.
  Future<void> finishUpload({
    required String pairId,
    required String path,
    required String identityHash,
    required String sourceHash,
  });
}

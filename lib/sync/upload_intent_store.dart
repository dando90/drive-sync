/// Durable, non-secret index of an upload that may require reconciliation.
/// A session URL or token must never be stored here.
abstract interface class UploadIntentStore {
  Future<void> prepareUpload({
    required String pairId,
    required String path,
    required String identityHash,
    required String sourceHash,
  });

  Future<bool> hasPendingUpload(String pairId, String path);

  /// Remove only the exact intent after durable verification and cleanup.
  Future<void> finishUpload({
    required String pairId,
    required String path,
    required String identityHash,
    required String sourceHash,
  });
}

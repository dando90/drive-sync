/// Authentication contract; desktop and mobile may use different providers.
abstract interface class DriveAuth {
  String? get accountId;
  Future<String> signIn({required String webClientId});
  Future<Map<String, String>> headers();
  Future<void> signOut();
}

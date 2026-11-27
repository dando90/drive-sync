import 'package:google_sign_in/google_sign_in.dart';

/// Interactive sign-in; it must be started from a user gesture.
class DriveSignIn {
  static const scopes = ['https://www.googleapis.com/auth/drive'];
  static bool _initialized = false;
  GoogleSignInAccount? _account;
  String? get accountId => _account?.id;

  Future<String> signIn({required String webClientId}) async {
    if (webClientId.isEmpty) {
      throw StateError('Configurare il client OAuth web');
    }
    if (!_initialized) {
      await GoogleSignIn.instance.initialize(serverClientId: webClientId);
      _initialized = true;
    }
    final account = await GoogleSignIn.instance.authenticate();
    await account.authorizationClient.authorizeScopes(scopes);
    _account = account;
    return account.email;
  }

  Future<Map<String, String>> headers() async {
    final account = _account;
    if (account == null) throw StateError('Accesso Google necessario');
    final headers = await account.authorizationClient.authorizationHeaders(
      scopes,
    );
    if (headers == null) throw StateError('Autorizzazione Drive necessaria');
    return headers;
  }

  Future<void> signOut() async {
    await GoogleSignIn.instance.signOut();
    _account = null;
  }
}

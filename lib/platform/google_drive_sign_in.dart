import 'package:google_sign_in/google_sign_in.dart';

import '../ports/drive_auth.dart';
import 'google_account_directory.dart';
import 'platform_secret_vault.dart';

/// Interactive sign-in; it must be started from a user gesture.
class DriveSignIn implements DriveAuth {
  DriveSignIn({GoogleAccountDirectory? directory})
    : _directory = directory ?? GoogleAccountDirectory(PlatformSecretVault());
  final GoogleAccountDirectory _directory;
  static const scopes = ['https://www.googleapis.com/auth/drive'];
  static bool _initialized = false;
  static GoogleSignInAccount? _account;
  @override
  String? get accountId => _account?.id;

  @override
  Future<String> signIn({required String webClientId}) async {
    if (webClientId.isEmpty) {
      throw StateError('Configurare il client OAuth web');
    }
    if (!_initialized) {
      await GoogleSignIn.instance.initialize(serverClientId: webClientId);
      _initialized = true;
    }
    final account =
        _account ??
        await GoogleSignIn.instance.attemptLightweightAuthentication() ??
        await GoogleSignIn.instance.authenticate();
    await account.authorizationClient.authorizationForScopes(scopes) ??
        await account.authorizationClient.authorizeScopes(scopes);
    try {
      await _directory.remember(account.id, account.email);
    } catch (_) {
      // Foreground sign-in can continue; background access will fail closed.
    }
    _account = account;
    return account.email;
  }

  @override
  Future<Map<String, String>> headers() async {
    final account = _account;
    if (account == null) throw StateError('Accesso Google necessario');
    final headers = await account.authorizationClient.authorizationHeaders(
      scopes,
    );
    if (headers == null) throw StateError('Autorizzazione Drive necessaria');
    return headers;
  }

  @override
  Future<void> signOut() async {
    await GoogleSignIn.instance.signOut();
    _account = null;
  }
}

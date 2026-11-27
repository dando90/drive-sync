import 'package:shared_preferences/shared_preferences.dart';

/// The web OAuth client ID is public configuration, never a client secret.
class GoogleClientId {
  static const _key = 'google_web_client_id';
  static const _builtIn = String.fromEnvironment('GOOGLE_WEB_CLIENT_ID');

  static Future<String?> load() async {
    if (_builtIn.isNotEmpty) return _builtIn;
    return (await SharedPreferences.getInstance()).getString(_key);
  }

  static Future<void> save(String value) async {
    if (!RegExp(
      r'^[0-9]+-[a-zA-Z0-9_-]+\.apps\.googleusercontent\.com$',
    ).hasMatch(value)) {
      throw const FormatException('ID client OAuth web non valido');
    }
    await (await SharedPreferences.getInstance()).setString(_key, value);
  }
}

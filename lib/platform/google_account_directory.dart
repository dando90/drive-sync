import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../ports/secret_vault.dart';

/// A lookup hint only. The OAuth token must still be checked against the
/// stable account ID before it is used for any Drive operation.
class GoogleAccountDirectory {
  GoogleAccountDirectory(this.vault);
  final SecretVault vault;

  String _key(String accountId) {
    if (accountId.isEmpty) throw const FormatException('Account non valido');
    return 'drivesync.google-account.${sha256.convert(utf8.encode(accountId))}';
  }

  bool _validEmail(String value) =>
      value.isNotEmpty &&
      value.length <= 320 &&
      value == value.trim() &&
      !value.contains(RegExp(r'[\x00-\x20\x7f]')) &&
      value.contains('@');

  Future<void> remember(String accountId, String email) async {
    if (!_validEmail(email)) throw const FormatException('Account non valido');
    await vault.write(_key(accountId), email);
  }

  Future<String?> find(String accountId) async {
    final email = await vault.read(_key(accountId));
    if (email == null) return null;
    if (!_validEmail(email)) throw const FormatException('Account non valido');
    return email;
  }
}

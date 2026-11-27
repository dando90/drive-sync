import 'dart:convert';

import 'package:crypto/crypto.dart';
import '../ports/secret_vault.dart';

export '../ports/secret_vault.dart';

import 'resumable_upload.dart';

/// Session URIs are sensitive bearer-like capabilities. The caller's key must
/// bind account, source fingerprint and destination to this specific transfer.
class SecureUploadSessions implements UploadSessionStore {
  SecureUploadSessions({required SecretVault vault}) : _vault = vault;
  final SecretVault _vault;
  String _key(String identity) {
    if (identity.isEmpty) throw ArgumentError('Identità trasferimento vuota');
    return 'drivesync.upload.${sha256.convert(utf8.encode(identity))}';
  }

  @override
  Future<Uri?> load(String key) async {
    final value = await _vault.read(_key(key));
    if (value == null) return null;
    final uri = Uri.tryParse(value);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw const FormatException('Sessione salvata non valida');
    }
    return uri;
  }

  @override
  Future<void> save(String key, Uri session) =>
      _vault.write(_key(key), session.toString());

  @override
  Future<void> remove(String key) => _vault.delete(_key(key));
}

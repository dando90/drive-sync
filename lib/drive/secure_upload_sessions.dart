import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'resumable_upload.dart';

abstract interface class SecretVault {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class PlatformSecretVault implements SecretVault {
  PlatformSecretVault({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();
  final FlutterSecureStorage _storage;
  @override
  Future<String?> read(String key) => _storage.read(key: key);
  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// Session URIs are sensitive bearer-like capabilities. The caller's key must
/// bind account, source fingerprint and destination to this specific transfer.
class SecureUploadSessions implements UploadSessionStore {
  SecureUploadSessions({SecretVault? vault})
    : _vault = vault ?? PlatformSecretVault();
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

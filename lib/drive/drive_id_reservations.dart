import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../ports/secret_vault.dart';

/// Reserves a stable Drive ID before creating a file, so retries use the same ID.
/// Callers must release an ID only after verifying the remote file and
/// persisting the successful sync baseline.
class DriveIdReservations {
  DriveIdReservations({
    required this.client,
    required this.headers,
    required this.vault,
  });
  final http.Client client;
  final Future<Map<String, String>> Function() headers;
  final SecretVault vault;
  final Map<String, Future<String>> _pending = {};

  String _key(String identity) {
    if (identity.isEmpty) throw ArgumentError('Identità trasferimento vuota');
    return 'drivesync.fileid.${sha256.convert(utf8.encode(identity))}';
  }

  /// Reads an existing reservation without allocating an ID or making a request.
  Future<String?> findReserved(String identity) async {
    final saved = await vault.read(_key(identity));
    if (saved != null && !_valid(saved)) {
      throw const FormatException('ID Drive salvato non valido');
    }
    return saved;
  }

  Future<String> reserve(
    String identity, {
    required bool Function() networkPermitted,
  }) async {
    final key = _key(identity);
    final previous = _pending[key];
    if (previous != null) return previous;
    final operation = _reserve(key, networkPermitted);
    _pending[key] = operation;
    try {
      return await operation;
    } finally {
      if (identical(_pending[key], operation)) _pending.remove(key);
    }
  }

  Future<String> _reserve(String key, bool Function() networkPermitted) async {
    final saved = await vault.read(key);
    if (saved != null) {
      if (!_valid(saved)) {
        throw const FormatException('ID Drive salvato non valido');
      }
      return saved;
    }
    if (!networkPermitted()) throw StateError('Rete non consentita');
    final uri = Uri.https('www.googleapis.com', '/drive/v3/files/generateIds', {
      'count': '1',
      'space': 'drive',
      'type': 'files',
    });
    final requestHeaders = await headers();
    if (!networkPermitted()) throw StateError('Rete non consentita');
    final response = await client.get(uri, headers: requestHeaders);
    if (response.statusCode != 200) {
      throw StateError(
        'Prenotazione ID Drive fallita (HTTP ${response.statusCode})',
      );
    }
    final json = jsonDecode(response.body);
    if (json is! Map<String, dynamic> ||
        json['ids'] is! List ||
        (json['ids'] as List).length != 1) {
      throw const FormatException('Risposta ID Drive non valida');
    }
    final id = (json['ids'] as List).single;
    if (id is! String || !_valid(id)) {
      throw const FormatException('ID Drive non valido');
    }
    await vault.write(key, id);
    return id;
  }

  Future<void> release(String identity) => vault.delete(_key(identity));

  bool _valid(String id) => RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id);
}

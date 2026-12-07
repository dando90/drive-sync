import 'dart:convert';

import 'package:http/http.dart' as http;

import 'drive_inventory.dart';
import 'drive_list_page.dart';

class DriveNameMatch {
  const DriveNameMatch({required this.id, required this.mimeType});
  final String id;
  final String mimeType;
}

/// Complete Drive lookups; partial results and ambiguous metadata are errors.
class DriveLookup {
  DriveLookup({
    required this.client,
    required this.headers,
    required this.networkPermitted,
  });
  final http.Client client;
  final Future<Map<String, String>> Function() headers;
  final bool Function() networkPermitted;

  void _checkNetwork() {
    if (!networkPermitted()) throw StateError('Rete non consentita');
  }

  Future<http.Response> _get(Uri uri) async {
    _checkNetwork();
    final requestHeaders = await headers();
    _checkNetwork();
    final response = await client.get(uri, headers: requestHeaders);
    _checkNetwork();
    return response;
  }

  String _id(String id) {
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id)) {
      throw const FormatException('ID Drive non valido');
    }
    return id;
  }

  /// Drive's `root` alias is account-relative; resolve it before comparing
  /// returned parent IDs or persisting a transfer identity.
  Future<String> canonicalFolderId(String folderId) async {
    _id(folderId);
    if (folderId != 'root') return folderId;
    _checkNetwork();
    final uri = Uri.https('www.googleapis.com', '/drive/v3/files/root', {
      'fields': 'id',
    });
    final response = await _get(uri);
    _checkNetwork();
    if (response.statusCode != 200) {
      throw StateError(
        'Verifica radice Drive fallita (HTTP ${response.statusCode})',
      );
    }
    final data = jsonDecode(response.body);
    if (data is! Map<String, dynamic> || data['id'] is! String) {
      throw const FormatException('ID radice Drive non valido');
    }
    return _id(data['id'] as String);
  }

  Future<List<DriveNameMatch>> findByName(String parentId, String name) async {
    _id(parentId);
    if (name.isEmpty ||
        name == '.' ||
        name == '..' ||
        name.contains('/') ||
        name.contains(r'\')) {
      throw const FormatException('Nome file non valido');
    }
    final escaped = name.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
    final matches = <DriveNameMatch>[];
    final ids = <String>{};
    final tokens = <String>{};
    String? token;
    do {
      _checkNetwork();
      final uri = Uri.https('www.googleapis.com', '/drive/v3/files', {
        'q': "'$parentId' in parents and name = '$escaped' and trashed = false",
        'fields': 'nextPageToken,incompleteSearch,files(id,name,mimeType)',
        'pageSize': '1000',
        if (token != null) 'pageToken': token,
      });
      final response = await _get(uri);
      if (response.statusCode != 200) {
        throw StateError('Ricerca Drive fallita (HTTP ${response.statusCode})');
      }
      final data = jsonDecode(response.body);
      if (data is! Map<String, dynamic> || data['files'] is! List) {
        throw const FormatException('Risposta Drive non valida');
      }
      requireCompleteDriveSearch(data);
      for (final item in data['files'] as List) {
        if (item is! Map<String, dynamic> ||
            item['id'] is! String ||
            item['name'] != name ||
            item['mimeType'] is! String) {
          throw const FormatException('Risultato Drive non valido');
        }
        final id = _id(item['id'] as String);
        if (!ids.add(id)) {
          throw const FormatException('Risultato Drive duplicato');
        }
        matches.add(
          DriveNameMatch(id: id, mimeType: item['mimeType'] as String),
        );
      }
      final next = data['nextPageToken'];
      if (next != null &&
          (next is! String || next.isEmpty || !tokens.add(next))) {
        throw const FormatException('Paginazione Drive non valida');
      }
      token = next as String?;
    } while (token != null);
    _checkNetwork();
    return List.unmodifiable(matches);
  }

  Future<DriveBinaryFile> verifyIdentity({
    required String fileId,
    required String parentId,
    required String name,
  }) async {
    _id(fileId);
    _id(parentId);
    _checkNetwork();
    final uri = Uri.https('www.googleapis.com', '/drive/v3/files/$fileId', {
      'fields':
          'id,name,mimeType,parents,size,modifiedTime,sha256Checksum,trashed',
    });
    final response = await _get(uri);
    if (response.statusCode != 200) {
      throw StateError(
        'Verifica file Drive fallita (HTTP ${response.statusCode})',
      );
    }
    _checkNetwork();
    final data = jsonDecode(response.body);
    if (data is! Map<String, dynamic> ||
        data['id'] != fileId ||
        data['name'] != name ||
        data['mimeType'] is! String ||
        (data['mimeType'] as String).startsWith(
          'application/vnd.google-apps.',
        ) ||
        data['trashed'] != false ||
        data['parents'] is! List ||
        !(data['parents'] as List).contains(parentId) ||
        data['size'] is! String ||
        data['modifiedTime'] is! String ||
        (data['sha256Checksum'] != null && data['sha256Checksum'] is! String)) {
      throw const FormatException('Identità o metadati file Drive non validi');
    }
    final size = int.tryParse(data['size'] as String);
    final time = DateTime.tryParse(data['modifiedTime'] as String);
    if (size == null || size < 0 || time == null) {
      throw const FormatException('Metadati file Drive non validi');
    }
    return DriveBinaryFile(
      id: fileId,
      path: name,
      modifiedAt: time,
      size: size,
      sha256: data['sha256Checksum'] as String?,
    );
  }

  Future<void> verifyFolderIdentity({
    required String folderId,
    required String parentId,
    required String name,
  }) async {
    _id(folderId);
    _id(parentId);
    _checkNetwork();
    final uri = Uri.https('www.googleapis.com', '/drive/v3/files/$folderId', {
      'fields': 'id,name,mimeType,parents,trashed',
    });
    final response = await _get(uri);
    _checkNetwork();
    if (response.statusCode != 200) {
      throw StateError(
        'Verifica cartella Drive fallita (HTTP ${response.statusCode})',
      );
    }
    final data = jsonDecode(response.body);
    if (data is! Map<String, dynamic> ||
        data['id'] != folderId ||
        data['name'] != name ||
        data['mimeType'] != 'application/vnd.google-apps.folder' ||
        data['trashed'] != false ||
        data['parents'] is! List ||
        !(data['parents'] as List).contains(parentId)) {
      throw const FormatException('Identità cartella Drive non valida');
    }
  }
}

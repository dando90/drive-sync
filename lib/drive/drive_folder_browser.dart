import 'dart:convert';

import 'package:http/http.dart' as http;

import 'drive_list_page.dart';

class DriveFolder {
  const DriveFolder({required this.id, required this.name});
  final String id;
  final String name;
}

/// Lists a complete page sequence or throws: a partial result is never safe to
/// treat as a complete snapshot for synchronization.
class DriveFolderBrowser {
  DriveFolderBrowser({required this.client, required this.headers});
  final http.Client client;
  final Future<Map<String, String>> Function() headers;

  Future<List<DriveFolder>> listChildren(String parentId) async {
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(parentId)) {
      throw const FormatException('ID cartella Drive non valido');
    }
    final result = <DriveFolder>[];
    final seenIds = <String>{};
    String? token;
    final seenTokens = <String>{};
    final safeParent = parentId.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
    do {
      final uri = Uri.https('www.googleapis.com', '/drive/v3/files', {
        'q':
            "'$safeParent' in parents and mimeType = 'application/vnd.google-apps.folder' and trashed = false",
        'fields': 'nextPageToken,incompleteSearch,files(id,name)',
        'pageSize': '1000',
        if (token != null) 'pageToken': token,
      });
      final response = await client.get(uri, headers: await headers());
      if (response.statusCode != 200) {
        throw StateError(
          'Impossibile elencare Drive (HTTP ${response.statusCode})',
        );
      }
      final json = jsonDecode(response.body) as Map<String, dynamic>;
      requireCompleteDriveSearch(json);
      final files = json['files'];
      if (files is! List) {
        throw const FormatException('Risposta Drive non valida');
      }
      for (final item in files) {
        if (item is! Map<String, dynamic> ||
            item['id'] is! String ||
            (item['id'] as String).isEmpty ||
            !seenIds.add(item['id'] as String) ||
            item['name'] is! String ||
            (item['name'] as String).isEmpty) {
          throw const FormatException('Cartella Drive non valida');
        }
        result.add(
          DriveFolder(id: item['id'] as String, name: item['name'] as String),
        );
      }
      final next = json['nextPageToken'];
      if (next != null &&
          (next is! String || next.isEmpty || !seenTokens.add(next))) {
        throw const FormatException('Paginazione Drive non valida');
      }
      token = next as String?;
    } while (token != null);
    final response = await client.get(
      Uri.https('www.googleapis.com', '/drive/v3/files/$parentId', {
        'fields': 'id,mimeType,trashed',
      }),
      headers: await headers(),
    );
    if (response.statusCode != 200) {
      throw StateError(
        'Cartella Drive non disponibile (HTTP ${response.statusCode})',
      );
    }
    final parent = jsonDecode(response.body);
    if (parent is! Map<String, dynamic> ||
        parent['id'] is! String ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(parent['id'] as String) ||
        (parentId != 'root' && parent['id'] != parentId) ||
        parent['mimeType'] != 'application/vnd.google-apps.folder' ||
        parent['trashed'] != false) {
      throw const FormatException('Cartella Drive non verificabile');
    }
    return result;
  }
}

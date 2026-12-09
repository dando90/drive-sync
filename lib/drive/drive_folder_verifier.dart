import 'dart:convert';

import 'package:http/http.dart' as http;

/// A successful children query alone does not prove that the folder exists.
class DriveFolderVerifier {
  DriveFolderVerifier({
    required this.client,
    required this.headers,
    this.permitted,
  });
  final http.Client client;
  final Future<Map<String, String>> Function() headers;
  final bool Function()? permitted;

  Future<String> verify(
    String id, {
    String? expectedParent,
    String? expectedName,
  }) async {
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id)) {
      throw const FormatException('ID cartella Drive non valido');
    }
    void check() {
      if (permitted != null && !permitted!()) {
        throw StateError('Rete non consentita');
      }
    }

    check();
    final requestHeaders = await headers();
    check();
    final response = await client.get(
      Uri.https('www.googleapis.com', '/drive/v3/files/$id', {
        'fields': 'id,name,mimeType,parents,trashed',
      }),
      headers: requestHeaders,
    );
    check();
    if (response.statusCode != 200) {
      throw StateError(
        'Cartella Drive non disponibile (HTTP ${response.statusCode})',
      );
    }
    final data = jsonDecode(response.body);
    if (data is! Map<String, dynamic> ||
        data['id'] is! String ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(data['id'] as String) ||
        (id != 'root' && data['id'] != id) ||
        data['mimeType'] != 'application/vnd.google-apps.folder' ||
        data['trashed'] != false ||
        (expectedName != null && data['name'] != expectedName) ||
        (expectedParent != null &&
            (data['parents'] is! List ||
                !(data['parents'] as List).contains(expectedParent)))) {
      throw const FormatException('Cartella Drive non verificabile');
    }
    return data['id'] as String;
  }
}

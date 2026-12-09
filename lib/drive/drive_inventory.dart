import 'dart:convert';

import 'package:http/http.dart' as http;

import 'drive_list_page.dart';

class DriveBinaryFile {
  const DriveBinaryFile({
    required this.id,
    required this.path,
    required this.modifiedAt,
    required this.size,
    required this.sha256,
  });
  final String id;
  final String path;
  final DateTime modifiedAt;
  final int size;
  final String? sha256;
}

class DriveInventoryResult {
  const DriveInventoryResult({
    required this.files,
    required this.unsupported,
    this.directories = const [],
  });
  final List<DriveBinaryFile> files;
  final List<String> unsupported;
  final List<String> directories;
}

/// Complete, recursive inventory. Errors and ambiguous names abort the scan;
/// callers must never use a partial listing to infer deletions.
class DriveInventory {
  DriveInventory({
    required this.client,
    required this.headers,
    required this.networkPermitted,
  });
  final http.Client client;
  final Future<Map<String, String>> Function() headers;
  final bool Function() networkPermitted;
  static const _folderType = 'application/vnd.google-apps.folder';
  static const _nativePrefix = 'application/vnd.google-apps.';

  Future<DriveInventoryResult> scan(String rootId) async {
    final files = <DriveBinaryFile>[];
    final unsupported = <String>[];
    final directories = <String>[];
    final visited = <String>{};
    final seenIds = <String>{};
    final canonicalRoot = await _verifyFolder(rootId);
    final pending = <(String, String, String?, String?)>[
      (canonicalRoot, '', null, null),
    ];
    final scannedFolders = <(String, String?, String?)>[];
    while (pending.isNotEmpty) {
      final (parent, prefix, expectedParent, expectedName) = pending
          .removeLast();
      if (!visited.add(parent)) {
        throw StateError('Cartella Drive ripetuta o ciclo rilevato');
      }
      final names = <String>{};
      final seenTokens = <String>{};
      String? token;
      do {
        if (!networkPermitted()) throw StateError('Rete non consentita');
        final escaped = parent.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
        final uri = Uri.https('www.googleapis.com', '/drive/v3/files', {
          'q': "'$escaped' in parents and trashed = false",
          'fields':
              'nextPageToken,incompleteSearch,files(id,name,mimeType,modifiedTime,size,sha256Checksum)',
          'pageSize': '1000',
          if (token != null) 'pageToken': token,
        });
        final requestHeaders = await headers();
        if (!networkPermitted()) throw StateError('Rete non consentita');
        final response = await client.get(uri, headers: requestHeaders);
        if (!networkPermitted()) throw StateError('Rete non consentita');
        if (response.statusCode != 200) {
          throw StateError(
            'Scansione Drive fallita (HTTP ${response.statusCode})',
          );
        }
        final data = jsonDecode(response.body);
        if (data is! Map<String, dynamic> || data['files'] is! List) {
          throw const FormatException('Risposta Drive non valida');
        }
        requireCompleteDriveSearch(data);
        for (final value in data['files'] as List) {
          if (value is! Map<String, dynamic> ||
              value['id'] is! String ||
              value['name'] is! String ||
              value['mimeType'] is! String) {
            throw const FormatException('Metadati Drive non validi');
          }
          final id = value['id'] as String;
          final name = value['name'] as String;
          final mime = value['mimeType'] as String;
          if (id.isEmpty ||
              name.isEmpty ||
              name == '.' ||
              name == '..' ||
              name.contains('/') ||
              name.contains(r'\')) {
            throw const FormatException(
              'Nome o identificativo Drive non valido',
            );
          }
          if (!seenIds.add(id)) {
            throw StateError('Elemento Drive ripetuto nella scansione');
          }
          if (!names.add(name)) {
            throw StateError(
              'Nomi duplicati nella cartella Drive: $prefix$name',
            );
          }
          final path = '$prefix$name';
          if (mime == _folderType) {
            directories.add(path);
            pending.add((id, '$path/', parent, name));
          } else if (mime.startsWith(_nativePrefix)) {
            unsupported.add(path);
          } else {
            final modified = value['modifiedTime'];
            final size = value['size'];
            final hash = value['sha256Checksum'];
            if (modified is! String ||
                size is! String ||
                (hash != null && hash is! String)) {
              throw const FormatException('Metadati file Drive incompleti');
            }
            final parsedSize = int.tryParse(size);
            final parsedDate = DateTime.tryParse(modified);
            if (parsedSize == null || parsedSize < 0 || parsedDate == null) {
              throw const FormatException('Metadati file Drive non validi');
            }
            files.add(
              DriveBinaryFile(
                id: id,
                path: path,
                modifiedAt: parsedDate,
                size: parsedSize,
                sha256: hash as String?,
              ),
            );
          }
        }
        final next = data['nextPageToken'];
        if (next != null &&
            (next is! String || next.isEmpty || !seenTokens.add(next))) {
          throw const FormatException('Paginazione Drive non valida');
        }
        token = next as String?;
      } while (token != null);
      scannedFolders.add((parent, expectedParent, expectedName));
    }
    for (final (folder, expectedParent, expectedName)
        in scannedFolders.reversed) {
      await _verifyFolder(
        folder,
        expectedParent: expectedParent,
        expectedName: expectedName,
      );
    }
    if (!networkPermitted()) throw StateError('Rete non consentita');
    return DriveInventoryResult(
      files: List.unmodifiable(files),
      unsupported: List.unmodifiable(unsupported),
      directories: List.unmodifiable(directories),
    );
  }

  /// A successful empty children query alone does not establish that the
  /// selected folder still exists, is accessible or remains at the same path.
  Future<String> _verifyFolder(
    String id, {
    String? expectedParent,
    String? expectedName,
  }) async {
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id)) {
      throw const FormatException('ID cartella Drive non valido');
    }
    if (!networkPermitted()) throw StateError('Rete non consentita');
    final requestHeaders = await headers();
    if (!networkPermitted()) throw StateError('Rete non consentita');
    final response = await client.get(
      Uri.https('www.googleapis.com', '/drive/v3/files/$id', {
        'fields': 'id,name,mimeType,parents,trashed',
      }),
      headers: requestHeaders,
    );
    if (!networkPermitted()) throw StateError('Rete non consentita');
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
        data['mimeType'] != _folderType ||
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

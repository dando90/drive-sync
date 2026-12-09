import 'dart:convert';

import 'package:http/http.dart' as http;

import '../sync/upload_source.dart';

export '../sync/upload_source.dart';

/// Implementations must store sessions securely and associate them with both
/// the source fingerprint and the destination, not just the path.
abstract interface class UploadSessionStore {
  Future<Uri?> load(String key);
  Future<void> save(String key, Uri session);
  Future<void> remove(String key);
}

/// No session URL is included: callers must reconcile the reserved file ID.
class ExpiredUploadSession extends StateError {
  ExpiredUploadSession() : super('Sessione Drive scaduta');
}

/// Drive upload protocol for new files. Existing-file replacement must remain
/// disabled until a provider-enforced version precondition is implemented.
class ResumableDriveUpload {
  ResumableDriveUpload({
    required this.client,
    required this.headers,
    required this.sessions,
  });
  final http.Client client;
  final Future<Map<String, String>> Function() headers;
  final UploadSessionStore sessions;
  static const chunkSize = 256 * 1024;

  Future<String> upload({
    required String key,
    required String name,
    required String parentId,
    required UploadSource source,
    String? existingFileId,
    String? newFileId,
    bool Function()? networkPermitted,
    void Function(int sent, int total)? onProgress,
  }) async {
    if (existingFileId != null) {
      throw UnsupportedError('Aggiornamento file esistenti non ancora sicuro');
    }
    if (existingFileId == null && newFileId == null) {
      throw ArgumentError('Serve un ID Drive prenotato per i nuovi file');
    }
    if (existingFileId != null && newFileId != null) {
      throw ArgumentError('Indicare un solo identificativo file');
    }
    for (final id in [existingFileId, newFileId]) {
      if (id != null && !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id)) {
        throw const FormatException('ID file Drive non valido');
      }
    }
    if (source.length < 0) {
      throw const FormatException('Dimensione file non valida');
    }
    void checkNetwork() {
      if (networkPermitted != null && !networkPermitted()) {
        throw StateError('Rete non consentita');
      }
    }

    checkNetwork();
    var session = await sessions.load(key);
    if (session != null) _validateSession(session);

    while (true) {
      checkNetwork();
      var newSession = false;
      if (session == null) {
        final uri = Uri.https(
          'www.googleapis.com',
          '/upload/drive/v3/files${existingFileId == null ? '' : '/$existingFileId'}',
          {'uploadType': 'resumable', 'fields': 'id'},
        );
        final requestHeaders = {
          ...await headers(),
          'Content-Type': 'application/json; charset=UTF-8',
          'X-Upload-Content-Length': '${source.length}',
          'X-Upload-Content-Type': 'application/octet-stream',
        };
        checkNetwork();
        final metadata = jsonEncode({
          'name': name,
          if (existingFileId == null) 'parents': [parentId],
          if (newFileId != null) 'id': newFileId,
        });
        final response = existingFileId == null
            ? await client.post(uri, headers: requestHeaders, body: metadata)
            : await client.patch(uri, headers: requestHeaders, body: metadata);
        if (response.statusCode != 200 ||
            response.headers['location'] == null) {
          throw StateError(
            'Avvio upload fallito (HTTP ${response.statusCode})',
          );
        }
        session = Uri.parse(response.headers['location']!);
        _validateSession(session);
        await sessions.save(key, session);
        newSession = true;
      }
      checkNetwork();
      if (source.length == 0) {
        final requestHeaders = {...await headers(), 'Content-Length': '0'};
        checkNetwork();
        final response = await client.put(session, headers: requestHeaders);
        if (response.statusCode == 404 || response.statusCode == 410) {
          throw ExpiredUploadSession();
        }
        if (response.statusCode != 200 && response.statusCode != 201) {
          throw StateError(
            'Trasferimento interrotto (HTTP ${response.statusCode})',
          );
        }
        final id = _fileId(response.body);
        if (id != (existingFileId ?? newFileId)) {
          throw StateError(
            'Drive ha restituito un ID diverso da quello atteso',
          );
        }
        await sessions.remove(key);
        onProgress?.call(0, 0);
        return id;
      }
      var offset = 0;
      if (!newSession) {
        final requestHeaders = {
          ...await headers(),
          'Content-Length': '0',
          'Content-Range': 'bytes */${source.length}',
        };
        checkNetwork();
        final status = await client.put(session, headers: requestHeaders);
        if (status.statusCode == 404 || status.statusCode == 410) {
          // The server may have committed the file before the response was lost.
          // Do not create another file until the caller reconciles the result.
          throw ExpiredUploadSession();
        }
        if (status.statusCode == 200 || status.statusCode == 201) {
          final id = _fileId(status.body);
          if ((existingFileId ?? newFileId) != null &&
              id != (existingFileId ?? newFileId)) {
            throw StateError(
              'Drive ha restituito un ID diverso da quello atteso',
            );
          }
          await sessions.remove(key);
          onProgress?.call(source.length, source.length);
          return id;
        }
        if (status.statusCode != 308) {
          throw StateError('Stato upload fallito (HTTP ${status.statusCode})');
        }
        offset = _nextOffset(status.headers['range'], source.length);
      }
      onProgress?.call(offset, source.length);
      while (offset < source.length) {
        final count = (source.length - offset).clamp(0, chunkSize);
        final bytes = await source.read(offset, count);
        if (bytes.length != count) {
          throw StateError(
            'Il file sorgente è cambiato durante il trasferimento',
          );
        }
        final end = offset + count - 1;
        checkNetwork();
        final requestHeaders = {
          ...await headers(),
          'Content-Type': 'application/octet-stream',
          'Content-Length': '$count',
          'Content-Range': 'bytes $offset-$end/${source.length}',
        };
        checkNetwork();
        final part = await client.put(
          session,
          headers: requestHeaders,
          body: bytes,
        );
        if (part.statusCode == 200 || part.statusCode == 201) {
          if (end + 1 != source.length) {
            // A success response for a non-final block cannot prove that the
            // full source was received. Keep the session for reconciliation.
            throw StateError('Drive ha confermato un file incompleto');
          }
          final id = _fileId(part.body);
          if ((existingFileId ?? newFileId) != null &&
              id != (existingFileId ?? newFileId)) {
            throw StateError(
              'Drive ha restituito un ID diverso da quello atteso',
            );
          }
          await sessions.remove(key);
          onProgress?.call(source.length, source.length);
          return id;
        }
        if (part.statusCode == 404 || part.statusCode == 410) {
          throw ExpiredUploadSession();
        }
        if (part.statusCode != 308) {
          throw StateError(
            'Trasferimento interrotto (HTTP ${part.statusCode})',
          );
        }
        final next = _nextOffset(part.headers['range'], source.length);
        if (next <= offset || next > end + 1) {
          throw StateError('Risposta di avanzamento Drive non valida');
        }
        offset = next;
        onProgress?.call(offset, source.length);
      }
      throw StateError('Drive non ha confermato il completamento');
    }
  }

  void _validateSession(Uri uri) {
    final host = uri.host.toLowerCase();
    if (uri.scheme != 'https' ||
        (host != 'googleapis.com' && !host.endsWith('.googleapis.com')) ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort && uri.port != 443) {
      throw const FormatException('URL sessione Drive non valido');
    }
  }

  int _nextOffset(String? range, int total) {
    if (range == null) return 0;
    final match = RegExp(r'^bytes=0-(\d+)$').firstMatch(range);
    if (match == null) {
      throw const FormatException('Intervallo Drive non valido');
    }
    final next = int.parse(match.group(1)!) + 1;
    if (next > total) {
      throw const FormatException('Intervallo Drive fuori limite');
    }
    return next;
  }

  String _fileId(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic> ||
        decoded['id'] is! String ||
        (decoded['id'] as String).isEmpty) {
      throw const FormatException('Risposta Drive priva di identificativo');
    }
    return decoded['id'] as String;
  }
}

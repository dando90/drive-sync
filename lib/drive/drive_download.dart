import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// A private durable staging file. Implementations must atomically expose the
/// file only after verifying its length and SHA-256 in [verifyAndCommit].
abstract interface class DownloadStage {
  Future<int> length();
  Future<void> append(Uint8List data);
  Future<void> verifyAndCommit({required int length, required String sha256});
}

/// Unconnected protocol component: retains a partial staging file on failure.
class DriveDownload {
  DriveDownload({required this.client, required this.headers});
  final http.Client client;
  final Future<Map<String, String>> Function() headers;

  Future<void> download({
    required String fileId,
    required int expectedSize,
    required String sha256,
    required DownloadStage stage,
    required bool Function() networkPermitted,
    required Future<void> Function() verifyRemote,
  }) async {
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(fileId) ||
        expectedSize < 0 ||
        !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(sha256)) {
      throw const FormatException('Metadati download non validi');
    }
    final offset = await stage.length();
    if (offset < 0 || offset > expectedSize) {
      throw StateError('File temporaneo non valido');
    }
    Future<void> verifyAndCommit() async {
      if (!networkPermitted()) throw StateError('Rete non consentita');
      await verifyRemote();
      if (!networkPermitted()) throw StateError('Rete non consentita');
      await stage.verifyAndCommit(
        length: expectedSize,
        sha256: sha256.toLowerCase(),
      );
    }

    if (offset == expectedSize && expectedSize > 0) {
      await verifyAndCommit();
      return;
    }
    if (!networkPermitted()) throw StateError('Rete non consentita');
    final request = http.Request(
      'GET',
      Uri.https('www.googleapis.com', '/drive/v3/files/$fileId', {
        'alt': 'media',
      }),
    );
    request.headers.addAll(await headers());
    // Authentication can take time and the policy may change while waiting.
    if (!networkPermitted()) throw StateError('Rete non consentita');
    if (offset > 0) request.headers['Range'] = 'bytes=$offset-';
    final response = await client.send(request);
    if (!networkPermitted()) {
      await response.stream.listen(null).cancel();
      throw StateError('Rete non consentita');
    }
    if (offset > 0) {
      final range = response.headers['content-range'];
      final match = range == null
          ? null
          : RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(range);
      if (response.statusCode != 206 ||
          match == null ||
          int.tryParse(match[1]!) != offset ||
          int.tryParse(match[2]!) != expectedSize - 1 ||
          int.tryParse(match[3]!) != expectedSize) {
        await response.stream.listen(null).cancel();
        throw StateError('Risposta ripresa download non valida');
      }
    } else if (response.statusCode != 200) {
      await response.stream.listen(null).cancel();
      throw StateError('Download Drive fallito (HTTP ${response.statusCode})');
    }
    var received = offset;
    await for (final chunk in response.stream) {
      if (!networkPermitted()) throw StateError('Rete non consentita');
      if (received + chunk.length > expectedSize) {
        throw StateError('Dimensione download inattesa');
      }
      await stage.append(Uint8List.fromList(chunk));
      received += chunk.length;
    }
    if (received != expectedSize) throw StateError('Download interrotto');
    await verifyAndCommit();
  }
}

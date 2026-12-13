import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// A durable private download sink. It must not expose partial contents to the
/// destination; a caller holds the run guard while using it.
abstract interface class DownloadSink {
  Future<int> length();
  Future<void> append(Uint8List data);
}

/// A completed private buffer, verified without publishing a destination file.
abstract interface class DownloadBuffer implements DownloadSink {
  Future<void> verifyComplete({required int length, required String sha256});
}

/// A stage whose publisher guarantees atomic conditional publication.
abstract interface class DownloadStage implements DownloadSink {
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
    void Function(int received, int total)? onProgress,
  }) => _transfer(
    fileId: fileId,
    expectedSize: expectedSize,
    sha256: sha256,
    sink: stage,
    networkPermitted: networkPermitted,
    verifyRemote: verifyRemote,
    onProgress: onProgress,
    complete: stage.verifyAndCommit,
  );

  /// Downloads and validates only the private buffer. Publication and durable
  /// recovery must be coordinated separately; no destination is touched here.
  Future<void> downloadToBuffer({
    required String fileId,
    required int expectedSize,
    required String sha256,
    required DownloadBuffer buffer,
    required bool Function() networkPermitted,
    required Future<void> Function() verifyRemote,
    void Function(int received, int total)? onProgress,
  }) => _transfer(
    fileId: fileId,
    expectedSize: expectedSize,
    sha256: sha256,
    sink: buffer,
    networkPermitted: networkPermitted,
    verifyRemote: verifyRemote,
    onProgress: onProgress,
    complete: buffer.verifyComplete,
  );

  Future<void> _transfer({
    required String fileId,
    required int expectedSize,
    required String sha256,
    required DownloadSink sink,
    required bool Function() networkPermitted,
    required Future<void> Function() verifyRemote,
    required void Function(int received, int total)? onProgress,
    required Future<void> Function({
      required int length,
      required String sha256,
    })
    complete,
  }) async {
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(fileId) ||
        expectedSize < 0 ||
        !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(sha256)) {
      throw const FormatException('Metadati download non validi');
    }
    final offset = await sink.length();
    if (offset < 0 || offset > expectedSize) {
      throw StateError('File temporaneo non valido');
    }
    if (!networkPermitted()) throw StateError('Rete non consentita');
    onProgress?.call(offset, expectedSize);
    Future<void> verifyAndCommit() async {
      if (!networkPermitted()) throw StateError('Rete non consentita');
      await verifyRemote();
      if (!networkPermitted()) throw StateError('Rete non consentita');
      await complete(length: expectedSize, sha256: sha256.toLowerCase());
    }

    if (offset == expectedSize && expectedSize > 0) {
      await verifyAndCommit();
      return;
    }
    var received = offset;
    do {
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
      if (received > 0) request.headers['Range'] = 'bytes=$received-';
      final response = await client.send(request);
      if (!networkPermitted()) {
        await response.stream.listen(null).cancel();
        throw StateError('Rete non consentita');
      }
      var responseEnd = expectedSize;
      if (received > 0) {
        final range = response.headers['content-range'];
        final match = range == null
            ? null
            : RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(range);
        final start = match == null ? null : int.tryParse(match[1]!);
        final end = match == null ? null : int.tryParse(match[2]!);
        final total = match == null ? null : int.tryParse(match[3]!);
        if (response.statusCode != 206 ||
            match == null ||
            start != received ||
            end == null ||
            end < received ||
            end >= expectedSize ||
            total != expectedSize) {
          await response.stream.listen(null).cancel();
          throw StateError('Risposta ripresa download non valida');
        }
        responseEnd = end + 1;
      } else if (response.statusCode != 200) {
        await response.stream.listen(null).cancel();
        throw StateError(
          'Download Drive fallito (HTTP ${response.statusCode})',
        );
      }
      await for (final chunk in response.stream) {
        if (!networkPermitted()) throw StateError('Rete non consentita');
        if (received + chunk.length > responseEnd) {
          throw StateError('Dimensione download inattesa');
        }
        await sink.append(Uint8List.fromList(chunk));
        received += chunk.length;
        if (!networkPermitted()) throw StateError('Rete non consentita');
        onProgress?.call(received, expectedSize);
      }
      if (received != responseEnd) throw StateError('Download interrotto');
    } while (received < expectedSize);
    await verifyAndCommit();
  }
}

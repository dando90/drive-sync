import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'drive_inventory.dart';

/// Resolves comparable SHA-256 fingerprints without buffering whole files.
/// If Drive lacks a checksum, reads the file and verifies metadata afterwards.
class DriveChecksumResolver {
  DriveChecksumResolver({required this.client, required this.headers});
  final http.Client client;
  final Future<Map<String, String>> Function() headers;

  Future<String> resolve(
    DriveBinaryFile file, {
    required bool Function() networkPermitted,
  }) async {
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(file.id)) {
      throw const FormatException('ID file Drive non valido');
    }
    final supplied = file.sha256;
    if (supplied != null) {
      if (!RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(supplied)) {
        throw const FormatException('Checksum Drive non valido');
      }
      return supplied.toLowerCase();
    }
    if (!networkPermitted()) throw StateError('Rete non consentita');
    final request = http.Request(
      'GET',
      Uri.https('www.googleapis.com', '/drive/v3/files/${file.id}', {
        'alt': 'media',
      }),
    );
    request.headers.addAll(await headers());
    if (!networkPermitted()) throw StateError('Rete non consentita');
    final response = await client.send(request);
    if (!networkPermitted()) {
      await response.stream.listen(null).cancel();
      throw StateError('Rete non consentita');
    }
    if (response.statusCode != 200) {
      await response.stream.listen(null).cancel();
      throw StateError('Lettura Drive fallita (HTTP ${response.statusCode})');
    }
    var count = 0;
    final checked = response.stream.transform(
      StreamTransformer<List<int>, List<int>>.fromHandlers(
        handleData: (chunk, sink) {
          if (!networkPermitted()) {
            sink.addError(StateError('Rete non consentita'));
            return;
          }
          count += chunk.length;
          if (count > file.size) {
            sink.addError(StateError('Dimensione Drive cambiata'));
            return;
          }
          sink.add(chunk);
        },
      ),
    );
    final digest = (await sha256.bind(checked).single).toString();
    if (count != file.size) throw StateError('Lettura Drive incompleta');
    if (!networkPermitted()) throw StateError('Rete non consentita');
    final metadataUri = Uri.https(
      'www.googleapis.com',
      '/drive/v3/files/${file.id}',
      {'fields': 'size,modifiedTime,sha256Checksum'},
    );
    final metadataHeaders = await headers();
    if (!networkPermitted()) throw StateError('Rete non consentita');
    final responseMetadata = await client.get(
      metadataUri,
      headers: metadataHeaders,
    );
    if (!networkPermitted()) throw StateError('Rete non consentita');
    if (responseMetadata.statusCode != 200) {
      throw StateError(
        'Verifica Drive fallita (HTTP ${responseMetadata.statusCode})',
      );
    }
    final metadata = jsonDecode(responseMetadata.body);
    if (metadata is! Map<String, dynamic> ||
        metadata['size'] is! String ||
        metadata['modifiedTime'] is! String) {
      throw const FormatException('Metadati Drive non validi');
    }
    final time = DateTime.tryParse(metadata['modifiedTime'] as String);
    final returnedHash = metadata['sha256Checksum'];
    if (int.tryParse(metadata['size'] as String) != file.size ||
        time == null ||
        !time.isAtSameMomentAs(file.modifiedAt) ||
        (returnedHash != null &&
            (returnedHash is! String ||
                returnedHash.toLowerCase() != digest))) {
      throw StateError('File Drive modificato durante la scansione');
    }
    return digest;
  }
}

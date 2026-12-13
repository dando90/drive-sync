import 'package:flutter/services.dart';

/// A lost or rejected response can still mean creation succeeded. The caller
/// retains the durable intent and never retries this operation automatically.
class AndroidExperimentalJournalDirectoryCreate {
  AndroidExperimentalJournalDirectoryCreate({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('it.drivesync/folders');
  final MethodChannel _channel;

  Future<String> create({
    required String token,
    required String pairId,
    required String path,
    required String operationId,
    required String expectedRoot,
  }) async {
    final root = Uri.tryParse(expectedRoot);
    if (token.isEmpty ||
        pairId.isEmpty ||
        root?.scheme != 'content' ||
        root?.authority != 'com.android.externalstorage.documents' ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(operationId) ||
        path.contains(r'\') ||
        path
            .split('/')
            .any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Operazione cartella non valida');
    }
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'experimentalJournalDirectoryCreate',
      {
        'token': token,
        'pairId': pairId,
        'path': path,
        'operationId': operationId,
      },
    );
    final uri = result?['uri'];
    final parsed = uri is String ? Uri.tryParse(uri) : null;
    if (result?['rootUri'] != expectedRoot ||
        result?['path'] != path ||
        parsed?.scheme != 'content' ||
        parsed?.authority != root?.authority) {
      throw StateError('Creazione cartella non verificata');
    }
    return uri as String;
  }
}

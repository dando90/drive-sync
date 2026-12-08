import 'package:flutter/services.dart';

/// Debug-only bridge; a failure may mean a file was created. Never retry this
/// operation automatically and never log the opaque lease token.
class AndroidExperimentalJournalCreate {
  AndroidExperimentalJournalCreate({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('it.drivesync/folders');
  final MethodChannel _channel;

  Future<({String uri, int modifiedMillis})> create({
    required String token,
    required String pairId,
    required String path,
    required String operationId,
    required String expectedRoot,
    required int expectedSize,
  }) async {
    final root = Uri.tryParse(expectedRoot);
    if (token.isEmpty ||
        pairId.isEmpty ||
        expectedSize < 0 ||
        root?.scheme != 'content' ||
        root?.authority != 'com.android.externalstorage.documents' ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(operationId) ||
        path.contains(r'\') ||
        path
            .split('/')
            .any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Operazione download non valida');
    }
    final result = await _channel
        .invokeMapMethod<String, dynamic>('experimentalJournalCreate', {
          'token': token,
          'pairId': pairId,
          'path': path,
          'operationId': operationId,
          'expectedSize': expectedSize,
        });
    final uri = result?['uri'];
    final parsed = uri is String ? Uri.tryParse(uri) : null;
    final modified = result?['modifiedMillis'];
    if (result?['rootUri'] != expectedRoot ||
        result?['path'] != path ||
        result?['type'] != 'file' ||
        result?['size'] != 0 ||
        result?['sha256'] !=
            'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855' ||
        parsed?.scheme != 'content' ||
        parsed?.authority != root?.authority ||
        modified is! int ||
        modified <= 0) {
      throw StateError('Creazione locale non verificata');
    }
    return (uri: uri as String, modifiedMillis: modified);
  }
}

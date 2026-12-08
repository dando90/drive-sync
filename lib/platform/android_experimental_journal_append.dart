import 'package:flutter/services.dart';

/// Debug-only bridge; callers must retain the matching Android run lease and
/// durable journal intent. This does not guarantee atomic SAF publication and
/// is not wired to real downloads. Never log the opaque lease token.
class AndroidExperimentalJournalAppend {
  AndroidExperimentalJournalAppend({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('it.drivesync/folders');
  final MethodChannel _channel;

  Future<int> append({
    required String token,
    required String pairId,
    required String path,
    required String operationId,
    required int offset,
    required int expectedSize,
  }) async {
    if (token.isEmpty ||
        pairId.isEmpty ||
        offset < 0 ||
        expectedSize < offset ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(operationId) ||
        path.contains(r'\') ||
        path.split('/').any((p) => p.isEmpty || p == '.' || p == '..')) {
      throw const FormatException('Operazione download non valida');
    }
    final next = await _channel.invokeMethod<int>('experimentalJournalAppend', {
      'token': token,
      'pairId': pairId,
      'path': path,
      'operationId': operationId,
      'offset': offset,
      'expectedSize': expectedSize,
    });
    if (next == null ||
        next < offset ||
        next > expectedSize ||
        (offset < expectedSize && next == offset) ||
        next - offset > 256 * 1024) {
      throw StateError('Risultato scrittura non valido');
    }
    return next;
  }
}

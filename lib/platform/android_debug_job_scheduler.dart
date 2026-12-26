import 'package:flutter/services.dart';

/// A debug-only, explicitly requested one-shot Android job.
class AndroidDebugJobScheduler {
  AndroidDebugJobScheduler({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('it.drivesync/debug_job');
  final MethodChannel _channel;

  Future<bool> schedule(
    String pairId, {
    bool experimentalDownload = false,
    bool experimentalEmptyDirectories = false,
  }) async {
    if (pairId.isEmpty || pairId.length > 128) {
      throw const FormatException('Coppia non valida');
    }
    final result = await _channel.invokeMethod<bool>(
      'schedule',
      experimentalDownload || experimentalEmptyDirectories
          ? {
              'pairId': pairId,
              if (experimentalDownload) 'experimentalDownload': true,
              if (experimentalEmptyDirectories)
                'experimentalEmptyDirectories': true,
            }
          : pairId,
    );
    if (result == null) throw StateError('Pianificazione non disponibile');
    return result;
  }

  Future<void> cancel() => _channel.invokeMethod<void>('cancel');

  Future<bool> pending(String pairId) async {
    if (pairId.isEmpty || pairId.length > 128) {
      throw const FormatException('Coppia non valida');
    }
    final result = await _channel.invokeMethod<bool>('pending', pairId);
    if (result == null) throw StateError('Stato non disponibile');
    return result;
  }
}

import 'package:flutter/services.dart';

import '../sync/run_guard.dart';

/// Android guard for the foreground prototype. Cooperating app processes must
/// use the same private lock file; non-cooperating apps are not constrained.
/// An abandoned owner in a surviving process is never expired by time.
class AndroidForegroundGuard implements SyncRunGuard {
  AndroidForegroundGuard({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('it.drivesync/run_guard');
  final MethodChannel _channel;

  @override
  Future<SyncRunLease?> tryAcquire(String pairId) async {
    if (pairId.isEmpty) throw ArgumentError('ID coppia vuoto');
    final token = await _channel.invokeMethod<String>('acquire');
    return token == null ? null : _AndroidLease(_channel, token);
  }
}

class _AndroidLease implements SyncRunLease {
  _AndroidLease(this._channel, this._token);
  final MethodChannel _channel;
  final String _token;
  bool _released = false;

  @override
  Future<void> release() async {
    if (_released) return;
    final ok = await _channel.invokeMethod<bool>('release', {'token': _token});
    if (ok != true) throw StateError('Rilascio blocco non riuscito');
    _released = true;
  }
}

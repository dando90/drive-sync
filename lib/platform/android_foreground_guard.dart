import 'package:flutter/services.dart';

import '../sync/run_guard.dart';
import 'android_experimental_journal_append.dart';
import 'android_experimental_journal_create.dart';
import 'android_experimental_journal_directory_create.dart';

AndroidRunLease requireAndroidRunLease(SyncRunLease lease) {
  final active = activePlatformLease(lease);
  if (active is! AndroidRunLease) {
    throw StateError('Blocco Android non disponibile');
  }
  return active;
}

/// Android guard for engines with the runtime plugin. Cooperating processes must
/// use the same private lock file; non-cooperating apps are not constrained.
/// An abandoned owner in a surviving process is never expired by time.
class AndroidForegroundGuard implements SyncRunGuard {
  AndroidForegroundGuard({
    MethodChannel? channel,
    AndroidExperimentalJournalAppend? experimentalAppend,
    AndroidExperimentalJournalCreate? experimentalCreate,
    AndroidExperimentalJournalDirectoryCreate? experimentalDirectoryCreate,
  }) : _channel = channel ?? const MethodChannel('it.drivesync/run_guard'),
       _experimentalAppend =
           experimentalAppend ?? AndroidExperimentalJournalAppend(),
       _experimentalCreate =
           experimentalCreate ?? AndroidExperimentalJournalCreate(),
       _experimentalDirectoryCreate =
           experimentalDirectoryCreate ??
           AndroidExperimentalJournalDirectoryCreate();
  final MethodChannel _channel;
  final AndroidExperimentalJournalAppend _experimentalAppend;
  final AndroidExperimentalJournalCreate _experimentalCreate;
  final AndroidExperimentalJournalDirectoryCreate _experimentalDirectoryCreate;

  @override
  Future<AndroidRunLease?> tryAcquire(String pairId) async {
    if (pairId.isEmpty) throw ArgumentError('ID coppia vuoto');
    final token = await _channel.invokeMethod<String>('acquire');
    return token == null
        ? null
        : AndroidRunLease._(
            _channel,
            token,
            pairId,
            _experimentalAppend,
            _experimentalCreate,
            _experimentalDirectoryCreate,
          );
  }
}

class AndroidRunLease implements SyncRunLease {
  AndroidRunLease._(
    this._channel,
    this._token,
    this._pairId,
    this._experimentalAppend,
    this._experimentalCreate,
    this._experimentalDirectoryCreate,
  );
  final MethodChannel _channel;
  final String _token;
  final String _pairId;
  final AndroidExperimentalJournalAppend _experimentalAppend;
  final AndroidExperimentalJournalCreate _experimentalCreate;
  final AndroidExperimentalJournalDirectoryCreate _experimentalDirectoryCreate;
  bool _released = false;

  /// Failure is uncertain and must never be automatically retried.
  Future<String> createDirectoryExperimental({
    required String path,
    required String operationId,
    required String expectedRoot,
  }) {
    if (_released) throw StateError('Blocco già rilasciato');
    return _experimentalDirectoryCreate.create(
      token: _token,
      pairId: _pairId,
      path: path,
      operationId: operationId,
      expectedRoot: expectedRoot,
    );
  }

  /// Failure is an uncertain outcome. Never automatically invoke it again.
  Future<({String uri, int modifiedMillis})> createExperimental({
    required String path,
    required String operationId,
    required String expectedRoot,
    required int expectedSize,
  }) {
    if (_released) throw StateError('Blocco già rilasciato');
    return _experimentalCreate.create(
      token: _token,
      pairId: _pairId,
      path: path,
      operationId: operationId,
      expectedRoot: expectedRoot,
      expectedSize: expectedSize,
    );
  }

  /// Experimental debug-only native bridge; the token stays private and the
  /// native layer pins the lease and rechecks the durable intent before use.
  Future<int> appendExperimental({
    required String path,
    required String operationId,
    required int offset,
    required int expectedSize,
  }) {
    if (_released) throw StateError('Blocco già rilasciato');
    return _experimentalAppend.append(
      token: _token,
      pairId: _pairId,
      path: path,
      operationId: operationId,
      offset: offset,
      expectedSize: expectedSize,
    );
  }

  /// Experimental block loop. On interruption the caller must inspect the
  /// durable intent and destination again; the last call may have written
  /// bytes even when no response was returned. Not wired to real downloads.
  Future<void> appendAllExperimental({
    required String path,
    required String operationId,
    required int offset,
    required int expectedSize,
    required bool Function() permitted,
  }) async {
    if (offset < 0 || expectedSize < offset) {
      throw const FormatException('Posizione download non valida');
    }
    var position = offset;
    do {
      if (!permitted()) throw StateError('Trasferimento non consentito');
      position = await appendExperimental(
        path: path,
        operationId: operationId,
        offset: position,
        expectedSize: expectedSize,
      );
      if (!permitted()) throw StateError('Trasferimento non consentito');
    } while (position < expectedSize);
  }

  @override
  Future<void> release() async {
    if (_released) return;
    final ok = await _channel.invokeMethod<bool>('release', {'token': _token});
    if (ok != true) throw StateError('Rilascio blocco non riuscito');
    _released = true;
  }
}

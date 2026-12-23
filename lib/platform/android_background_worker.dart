import 'dart:async';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../config/settings_repository.dart';
import '../config/background_run_repository.dart';
import '../drive/background_drive_job.dart';
import '../sync/background_sync_runner.dart';
import '../sync/network_gate.dart';
import 'android_foreground_guard.dart';
import 'android_local_folders.dart';
import 'android_silent_google_grant.dart';
import 'google_account_directory.dart';
import 'network_monitor.dart';
import 'platform_secret_vault.dart';
import 'sqlite_sync_history.dart';

/// Per-engine channel protocol. Exactly one run can be active; stop signals
/// cancellation without waiting for a potentially in-flight native operation.
class AndroidBackgroundWorker {
  AndroidBackgroundWorker({
    MethodChannel? channel,
    Future<BackgroundRunStatus> Function(String, Future<void>)? run,
  }) : _channel =
           channel ?? const MethodChannel('it.drivesync/background_worker'),
       _run = run ?? _runRecorded;

  final MethodChannel _channel;
  final Future<BackgroundRunStatus> Function(String, Future<void>) _run;
  Completer<void>? _stop;

  void register() => _channel.setMethodCallHandler(_handle);

  Future<void> announceReady() => _channel.invokeMethod<void>('ready');

  Future<Object?> _handle(MethodCall call) async {
    if (call.method == 'stop') {
      final stop = _stop;
      if (stop != null && !stop.isCompleted) stop.complete();
      return null;
    }
    if (call.method != 'run') throw MissingPluginException();
    final id = call.arguments;
    if (id is! String || id.isEmpty || id.length > 128) {
      throw PlatformException(code: 'invalid_pair');
    }
    if (_stop != null) return BackgroundRunStatus.busy.name;
    final stop = Completer<void>();
    _stop = stop;
    try {
      return (await _run(id, stop.future)).name;
    } catch (_) {
      return stop.isCompleted
          ? BackgroundRunStatus.interrupted.name
          : BackgroundRunStatus.failed.name;
    } finally {
      if (!stop.isCompleted) stop.complete();
      if (identical(_stop, stop)) _stop = null;
    }
  }

  static Future<BackgroundRunStatus> _runRecorded(
    String pairId,
    Future<void> stop,
  ) async {
    final repository = BackgroundRunRepository();
    final started = DateTime.now().toUtc();
    try {
      await repository.save(pairId, BackgroundRunSummary(startedAt: started));
    } catch (_) {
      // Display-only state must never change synchronization decisions.
    }
    BackgroundRunStatus result;
    try {
      result = await _runOnAndroid(pairId, stop);
    } catch (_) {
      result = BackgroundRunStatus.failed;
    }
    try {
      await repository.save(
        pairId,
        BackgroundRunSummary(
          startedAt: started,
          finishedAt: DateTime.now().toUtc(),
          status: result,
        ),
      );
    } catch (_) {
      // The record may remain uncertain after an interruption.
    }
    return result;
  }

  static Future<BackgroundRunStatus> _runOnAndroid(
    String pairId,
    Future<void> stop,
  ) async {
    var stopped = false;
    stop.then((_) => stopped = true);
    final gate = NetworkGate(AndroidNetworkMonitor().watch());
    try {
      final ready = await Future.any([
        gate.waitUntilClassified().then((_) => true),
        stop.then((_) => false),
        Future<bool>.delayed(const Duration(seconds: 10), () => false),
      ]);
      if (!ready || stopped) {
        return stopped
            ? BackgroundRunStatus.interrupted
            : BackgroundRunStatus.networkDenied;
      }
      final vault = PlatformSecretVault();
      final job = BackgroundDriveJob(
        loadSettings: SettingsRepository().load,
        gate: gate,
        guard: AndroidForegroundGuard(),
        grants: AndroidSilentGoogleGrantSource(
          directory: GoogleAccountDirectory(vault),
        ),
        local: AndroidLocalFolders.background(),
        openHistory: SqliteSyncHistory.open,
        vault: vault,
        clientFactory: http.Client.new,
      );
      return await job.run(
        pairId,
        cancelled: () => stopped,
        cancellationSignal: stop,
      );
    } finally {
      await gate.dispose();
    }
  }
}

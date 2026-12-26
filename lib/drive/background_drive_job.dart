import 'package:http/http.dart' as http;

import '../config/sync_settings.dart';
import '../ports/local_folders.dart';
import '../ports/experimental_download.dart';
import '../ports/secret_vault.dart';
import '../sync/background_sync_runner.dart';
import '../sync/network_gate.dart';
import '../sync/policy_http_client.dart';
import '../sync/run_guard.dart';
import '../sync/storage.dart';
import '../sync/sync_planner.dart';
import 'background_google_authorization.dart';
import 'background_new_files.dart';

/// Composes one background run. It does not schedule itself or expose an
/// Android worker. The caller owns [gate] and must supply abortable clients.
class BackgroundDriveJob {
  BackgroundDriveJob({
    required this.loadSettings,
    required this.gate,
    required this.guard,
    required this.grants,
    required this.local,
    required this.openHistory,
    required this.vault,
    required this.clientFactory,
    this.experimentalDownloadForGuard,
    this.experimentalEmptyDirectories = false,
  });
  final Future<SyncSettings> Function() loadSettings;
  final NetworkGate gate;
  final SyncRunGuard guard;
  final SilentGoogleGrantSource grants;
  final LocalFolders local;
  final Future<HistoryStore> Function() openHistory;
  final SecretVault vault;
  final http.Client Function() clientFactory;
  final ExperimentalDownload Function(SyncRunGuard guard)?
  experimentalDownloadForGuard;
  final bool experimentalEmptyDirectories;

  Future<BackgroundRunStatus> run(
    String pairId, {
    required bool Function() cancelled,
    Future<void>? cancellationSignal,
    void Function(int completed, int total)? onProgress,
  }) async {
    if (pairId.isEmpty) throw ArgumentError.value(pairId, 'pairId');
    var stopped = false;
    cancellationSignal?.then(
      (_) => stopped = true,
      onError: (Object _, StackTrace __) => stopped = true,
    );
    bool isCancelled() => stopped || cancelled();
    PolicyHttpClient? identityClient;
    try {
      final settings = await loadSettings();
      final pairs = settings.pairs.where((p) => p.id == pairId).toList();
      if (pairs.length != 1) return BackgroundRunStatus.pairMissing;
      final policy = effectivePolicy(
        settings.defaultNetwork,
        pairs.single.networkPolicy,
      );
      if (isCancelled()) return BackgroundRunStatus.interrupted;
      if (!networkAllowed(policy, gate.current)) {
        return BackgroundRunStatus.networkDenied;
      }
      identityClient = PolicyHttpClient(
        clientFactory(),
        gate,
        policy,
        null,
        abortSignal: cancellationSignal,
      );
      final authorization = BackgroundGoogleAuthorization(
        source: grants,
        client: identityClient,
        networkPermitted: () => networkAllowed(policy, gate.current),
      );
      final runner = BackgroundSyncRunner(
        loadSettings: loadSettings,
        network: () => gate.current,
        networkChanges: gate.changes,
        guard: guard,
        authorization: authorization,
        execute: (pair, account, permitted, scoped) async {
          if (account is! BackgroundDriveAccountLease) {
            throw StateError('Account non verificato');
          }
          final client = BackgroundDriveCredentialClient(
            PolicyHttpClient(
              clientFactory(),
              gate,
              policy,
              null,
              abortSignal: cancellationSignal,
            ),
            account,
          );
          HistoryStore? history;
          try {
            if (!permitted()) throw StateError('Operazione interrotta');
            history = await openHistory();
            await BackgroundNewFiles(
              local: local,
              history: history,
              vault: vault,
              guard: scoped,
              openRecoveryHistory: openHistory,
              client: client,
              auth: BackgroundDriveAuth(account),
              experimentalDownload: experimentalDownloadForGuard?.call(scoped),
              experimentalEmptyDirectories: experimentalEmptyDirectories,
            ).run(pair: pair, permitted: permitted, onProgress: onProgress);
          } finally {
            client.close();
            await history?.close();
          }
        },
      );
      return await runner.run(
        pairId,
        cancelled: isCancelled,
        expectedNetworkPolicy: policy,
      );
    } catch (_) {
      return isCancelled()
          ? BackgroundRunStatus.interrupted
          : BackgroundRunStatus.failed;
    } finally {
      identityClient?.close();
    }
  }
}

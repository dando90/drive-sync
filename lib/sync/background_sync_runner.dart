import '../config/sync_settings.dart';
import 'run_guard.dart';
import 'sync_planner.dart';

/// A background-only credential lease. Implementations must not launch UI and
/// must bind the credential to the verified account ID, not merely an email.
abstract interface class BackgroundAccountLease {
  String get accountId;
  bool get valid;
  Future<void> close();
}

abstract interface class BackgroundAuthorization {
  /// Returns null if the correct account cannot be authorized without UI.
  Future<BackgroundAccountLease?> tryAcquire(String expectedAccountId);
}

enum BackgroundRunStatus {
  completed,
  pairMissing,
  networkDenied,
  authorizationRequired,
  busy,
  configurationChanged,
  interrupted,
  failed,
}

/// Coordinates one scheduled run without depending on Android or a provider.
/// This is not a scheduler and is not wired to the application. The executor
/// must use an abortable client that reacts to [permitted] becoming false; the
/// check alone cannot terminate an in-flight request.
class BackgroundSyncRunner {
  BackgroundSyncRunner({
    required this.loadSettings,
    required this.network,
    required this.guard,
    required this.authorization,
    required this.execute,
  });

  final Future<SyncSettings> Function() loadSettings;
  final NetworkKind Function() network;
  final SyncRunGuard guard;
  final BackgroundAuthorization authorization;
  final Future<void> Function(
    FolderPair pair,
    BackgroundAccountLease account,
    bool Function() permitted,
  )
  execute;

  Future<BackgroundRunStatus> run(
    String pairId, {
    required bool Function() cancelled,
  }) async {
    if (pairId.isEmpty) throw ArgumentError.value(pairId, 'pairId');
    try {
      final settings = await loadSettings();
      final matches = settings.pairs
          .where((pair) => pair.id == pairId)
          .toList();
      if (matches.length != 1) return BackgroundRunStatus.pairMissing;
      final pair = matches.single;
      final expectedAccount = pair.driveAccountId;
      if (expectedAccount == null || expectedAccount.isEmpty) {
        return BackgroundRunStatus.authorizationRequired;
      }
      final policy = effectivePolicy(
        settings.defaultNetwork,
        pair.networkPolicy,
      );
      if (cancelled()) return BackgroundRunStatus.interrupted;
      if (!networkAllowed(policy, network())) {
        return BackgroundRunStatus.networkDenied;
      }
      final lease = await guard.tryAcquire(pair.id);
      if (lease == null) return BackgroundRunStatus.busy;
      try {
        if (cancelled()) return BackgroundRunStatus.interrupted;
        if (!networkAllowed(policy, network())) {
          return BackgroundRunStatus.networkDenied;
        }
        final account = await authorization.tryAcquire(expectedAccount);
        if (account == null) return BackgroundRunStatus.authorizationRequired;
        try {
          if (account.accountId != expectedAccount || !account.valid) {
            return BackgroundRunStatus.authorizationRequired;
          }
          final current = await loadSettings();
          final active = current.pairs
              .where((entry) => entry.id == pair.id)
              .toList();
          if (active.length != 1 ||
              !_samePair(pair, active.single) ||
              effectivePolicy(
                    current.defaultNetwork,
                    active.single.networkPolicy,
                  ) !=
                  policy) {
            return BackgroundRunStatus.configurationChanged;
          }
          var invalidated = false;
          bool permitted() {
            if (cancelled() ||
                !account.valid ||
                account.accountId != expectedAccount ||
                !networkAllowed(policy, network())) {
              invalidated = true;
            }
            return !invalidated;
          }

          if (!permitted()) return BackgroundRunStatus.interrupted;
          await execute(pair, account, permitted);
          return permitted()
              ? BackgroundRunStatus.completed
              : BackgroundRunStatus.interrupted;
        } finally {
          await account.close();
        }
      } finally {
        await lease.release();
      }
    } catch (_) {
      // Do not leak credentials, request details or provider errors to status.
      return cancelled()
          ? BackgroundRunStatus.interrupted
          : BackgroundRunStatus.failed;
    }
  }

  bool _samePair(FolderPair a, FolderPair b) =>
      a.id == b.id &&
      a.localTreeUri == b.localTreeUri &&
      a.driveFolderId == b.driveFolderId &&
      a.driveAccountId == b.driveAccountId &&
      a.direction == b.direction &&
      a.networkPolicy == b.networkPolicy;
}

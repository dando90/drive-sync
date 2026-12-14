import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/sync/background_sync_runner.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';

import 'new_file_upload_test.dart' show MemoryGuard;

class TestAccount implements BackgroundAccountLease {
  TestAccount(this.accountId);
  @override
  String accountId;
  @override
  bool valid = true;
  bool closed = false;
  @override
  Future<void> close() async => closed = true;
}

class TestAuthorization implements BackgroundAuthorization {
  TestAccount? account;
  int calls = 0;
  @override
  Future<BackgroundAccountLease?> tryAcquire(String expectedAccountId) async {
    calls++;
    return account;
  }
}

void main() {
  const pair = FolderPair(
    id: 'pair',
    localTreeUri: 'local',
    driveFolderId: 'drive',
    driveAccountId: 'account',
    direction: SyncDirection.bidirectional,
  );
  late SyncSettings settings;
  late NetworkKind network;
  late MemoryGuard guard;
  late TestAuthorization auth;
  late BackgroundSyncRunner runner;
  late int executions;
  var stopped = false;
  setUp(() {
    settings = const SyncSettings(
      defaultNetwork: NetworkPolicy.wifiOnly,
      pairs: [pair],
    );
    network = NetworkKind.wifi;
    guard = MemoryGuard();
    auth = TestAuthorization()..account = TestAccount('account');
    executions = 0;
    stopped = false;
    runner = BackgroundSyncRunner(
      loadSettings: () async => settings,
      network: () => network,
      guard: guard,
      authorization: auth,
      execute: (_, __, allowed) async {
        expect(guard.held, isTrue);
        expect(allowed(), isTrue);
        executions++;
      },
    );
  });
  Future<BackgroundRunStatus> run() =>
      runner.run('pair', cancelled: () => stopped);

  test('runs under the lease and closes authorization', () async {
    final account = auth.account!;
    expect(await run(), BackgroundRunStatus.completed);
    expect(executions, 1);
    expect(account.closed, isTrue);
    expect(guard.held, isFalse);
  });
  test('denies mobile and unknown before any authorization', () async {
    network = NetworkKind.mobile;
    expect(await run(), BackgroundRunStatus.networkDenied);
    network = NetworkKind.unknown;
    expect(await run(), BackgroundRunStatus.networkDenied);
    expect(auth.calls, 0);
    expect(executions, 0);
  });
  test('uses the pair network override', () async {
    settings = const SyncSettings(
      defaultNetwork: NetworkPolicy.wifiOnly,
      pairs: [
        FolderPair(
          id: 'pair',
          localTreeUri: 'local',
          driveFolderId: 'drive',
          driveAccountId: 'account',
          direction: SyncDirection.bidirectional,
          networkPolicy: NetworkPolicy.mobile,
        ),
      ],
    );
    network = NetworkKind.mobile;
    expect(await run(), BackgroundRunStatus.completed);
    network = NetworkKind.roaming;
    expect(await run(), BackgroundRunStatus.networkDenied);
  });
  test('rejects missing authorization or another account', () async {
    auth.account = null;
    expect(await run(), BackgroundRunStatus.authorizationRequired);
    final wrong = TestAccount('other');
    auth.account = wrong;
    expect(await run(), BackgroundRunStatus.authorizationRequired);
    expect(wrong.closed, isTrue);
    expect(guard.held, isFalse);
    expect(executions, 0);
  });
  test(
    'does not execute after configuration changed during authorization',
    () async {
      var reads = 0;
      runner = BackgroundSyncRunner(
        loadSettings: () async {
          if (reads++ == 0) return settings;
          return const SyncSettings(
            defaultNetwork: NetworkPolicy.wifiOnly,
            pairs: [],
          );
        },
        network: () => network,
        guard: guard,
        authorization: auth,
        execute: (_, __, ___) async => executions++,
      );
      expect(await run(), BackgroundRunStatus.configurationChanged);
      expect(executions, 0);
      expect(guard.held, isFalse);
    },
  );
  test('invalidates permission when network changes mid-run', () async {
    runner = BackgroundSyncRunner(
      loadSettings: () async => settings,
      network: () => network,
      guard: guard,
      authorization: auth,
      execute: (_, __, allowed) async {
        expect(allowed(), isTrue);
        network = NetworkKind.roaming;
        expect(allowed(), isFalse);
        network = NetworkKind.wifi;
        expect(allowed(), isFalse);
      },
    );
    expect(await run(), BackgroundRunStatus.interrupted);
    expect(guard.held, isFalse);
  });
  test('reports cancellation and a missing pair without executing', () async {
    stopped = true;
    expect(await run(), BackgroundRunStatus.interrupted);
    stopped = false;
    settings = const SyncSettings(
      defaultNetwork: NetworkPolicy.wifiOnly,
      pairs: [],
    );
    expect(await run(), BackgroundRunStatus.pairMissing);
    expect(executions, 0);
  });
}

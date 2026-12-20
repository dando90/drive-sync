import 'dart:async';

import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/drive/drive_checksum_resolver.dart';
import 'package:drivesync/drive/drive_id_reservations.dart';
import 'package:drivesync/drive/drive_lookup.dart';
import 'package:drivesync/drive/new_file_upload.dart';
import 'package:drivesync/drive/resumable_upload.dart';
import 'package:drivesync/drive/secure_upload_sessions.dart';
import 'package:drivesync/sync/background_sync_runner.dart';
import 'package:drivesync/sync/run_guard.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';

import 'new_file_upload_test.dart'
    show
        MemoryGuard,
        MemoryHistory,
        MemoryUploadIntents,
        MemoryVault,
        Remote,
        Source,
        version;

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
  Future<BackgroundAccountLease?> tryAcquire(
    String expectedAccountId, {
    required bool Function() permitted,
  }) async {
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
  late StreamController<NetworkKind> networkEvents;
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
    networkEvents = StreamController<NetworkKind>.broadcast(sync: true);
    guard = MemoryGuard();
    auth = TestAuthorization()..account = TestAccount('account');
    executions = 0;
    stopped = false;
    runner = BackgroundSyncRunner(
      loadSettings: () async => settings,
      network: () => network,
      networkChanges: networkEvents.stream,
      guard: guard,
      authorization: auth,
      execute: (_, __, allowed, ___) async {
        expect(guard.held, isTrue);
        expect(allowed(), isTrue);
        executions++;
      },
    );
  });
  tearDown(() => networkEvents.close());
  Future<BackgroundRunStatus> run() =>
      runner.run('pair', cancelled: () => stopped);

  test('runs under the lease and closes authorization', () async {
    final account = auth.account!;
    expect(await run(), BackgroundRunStatus.completed);
    expect(executions, 1);
    expect(account.closed, isTrue);
    expect(guard.held, isFalse);
  });
  test('runs a new-file upload using the already-held lock', () async {
    final remote = Remote();
    final history = MemoryHistory();
    final vault = MemoryVault();
    Future<Map<String, String>> headers() async => {};
    runner = BackgroundSyncRunner(
      loadSettings: () async => settings,
      network: () => network,
      networkChanges: networkEvents.stream,
      guard: guard,
      authorization: auth,
      execute: (_, __, allowed, operationGuard) async {
        final upload = NewFileUpload(
          guard: operationGuard,
          history: history,
          intents: MemoryUploadIntents(),
          lookup: DriveLookup(
            client: remote.client,
            headers: headers,
            networkPermitted: allowed,
          ),
          ids: DriveIdReservations(
            client: remote.client,
            headers: headers,
            vault: vault,
          ),
          uploader: ResumableDriveUpload(
            client: remote.client,
            headers: headers,
            sessions: SecureUploadSessions(vault: vault),
          ),
          checksum: DriveChecksumResolver(
            client: remote.client,
            headers: headers,
          ),
        );
        await upload.run(
          pairId: 'pair',
          expectedAccountId: 'account',
          currentAccountId: () => 'account',
          parentId: 'parent',
          relativePath: 'file.txt',
          expectedLocal: version,
          source: Source(),
          verifyLocal: () async => version,
          networkPermitted: allowed,
        );
        expect(guard.held, isTrue);
      },
    );
    expect(await run(), BackgroundRunStatus.completed);
    expect(history.values['file.txt']!.local!.fingerprint, version.fingerprint);
    expect(remote.createRequests, 1);
    expect(guard.held, isFalse);
  });

  test('waits for a borrowed lease before releasing the owning lock', () async {
    final acquired = Completer<void>();
    final allowRelease = Completer<void>();
    late Future<void> child;
    late SyncRunGuard savedScope;
    runner = BackgroundSyncRunner(
      loadSettings: () async => settings,
      network: () => network,
      networkChanges: networkEvents.stream,
      guard: guard,
      authorization: auth,
      execute: (_, __, ___, scoped) async {
        savedScope = scoped;
        final loan = (await scoped.tryAcquire('pair'))!;
        expect(await scoped.tryAcquire('other'), isNull);
        expect(await scoped.tryAcquire('pair'), isNull);
        child = () async {
          await allowRelease.future;
          await loan.release();
        }();
        acquired.complete();
      },
    );
    final running = run();
    await acquired.future;
    await Future<void>.delayed(Duration.zero);
    expect(guard.held, isTrue);
    expect(auth.account!.closed, isFalse);
    allowRelease.complete();
    await child;
    expect(await running, BackgroundRunStatus.completed);
    expect(guard.held, isFalse);
    expect(auth.account!.closed, isTrue);
    expect(await savedScope.tryAcquire('pair'), isNull);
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
        networkChanges: networkEvents.stream,
        guard: guard,
        authorization: auth,
        execute: (_, __, ___, ____) async => executions++,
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
      networkChanges: networkEvents.stream,
      guard: guard,
      authorization: auth,
      execute: (_, __, allowed, ___) async {
        expect(allowed(), isTrue);
        network = NetworkKind.roaming;
        networkEvents.add(NetworkKind.roaming);
        network = NetworkKind.wifi;
        networkEvents.add(NetworkKind.wifi);
        expect(allowed(), isFalse);
      },
    );
    expect(await run(), BackgroundRunStatus.interrupted);
    expect(guard.held, isFalse);
  });
  test('network monitoring failure invalidates the run', () async {
    runner = BackgroundSyncRunner(
      loadSettings: () async => settings,
      network: () => network,
      networkChanges: networkEvents.stream,
      guard: guard,
      authorization: auth,
      execute: (_, __, allowed, ___) async {
        networkEvents.addError(StateError('monitor unavailable'));
        expect(allowed(), isFalse);
      },
    );
    expect(await run(), BackgroundRunStatus.interrupted);
    expect(guard.held, isFalse);
  });
  test(
    'a request failing after a network change is reported as interrupted',
    () async {
      runner = BackgroundSyncRunner(
        loadSettings: () async => settings,
        network: () => network,
        networkChanges: networkEvents.stream,
        guard: guard,
        authorization: auth,
        execute: (_, __, ___, ____) async {
          networkEvents.add(NetworkKind.mobile);
          throw StateError('request cancelled');
        },
      );
      expect(await run(), BackgroundRunStatus.interrupted);
      expect(guard.held, isFalse);
    },
  );
  test('network monitoring ending invalidates the run', () async {
    runner = BackgroundSyncRunner(
      loadSettings: () async => settings,
      network: () => network,
      networkChanges: networkEvents.stream,
      guard: guard,
      authorization: auth,
      execute: (_, __, allowed, ___) async {
        await networkEvents.close();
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

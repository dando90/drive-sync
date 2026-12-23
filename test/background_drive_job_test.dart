import 'dart:async';
import 'dart:convert';

import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/drive/background_drive_job.dart';
import 'package:drivesync/sync/background_sync_runner.dart';
import 'package:drivesync/sync/network_gate.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'background_google_authorization_test.dart'
    show TestGrant, TestSource, BlockingIdentityClient;
import 'background_new_uploads_test.dart' show Folders, History;
import 'new_file_upload_test.dart' show MemoryGuard, MemoryVault, Remote;

class TestClient extends http.BaseClient {
  TestClient(this.remote, this.subject);
  final Remote remote;
  final String Function() subject;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.host == 'accounts.google.com') {
      return http.StreamedResponse(
        Stream.value(
          utf8.encode(
            jsonEncode({
              'issuer': 'https://accounts.google.com',
              'userinfo_endpoint':
                  'https://openidconnect.googleapis.com/v1/userinfo',
            }),
          ),
        ),
        200,
      );
    }
    if (request.url.host == 'openidconnect.googleapis.com') {
      return http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode({'sub': subject()}))),
        200,
      );
    }
    return remote.client.send(request);
  }
}

void main() {
  const pair = FolderPair(
    id: 'pair',
    localTreeUri: 'local',
    driveFolderId: 'parent',
    driveAccountId: 'account',
    direction: SyncDirection.bidirectional,
  );
  const settings = SyncSettings(
    defaultNetwork: NetworkPolicy.wifiOnly,
    pairs: [pair],
  );
  late StreamController<NetworkKind> events;
  late NetworkGate gate;
  late History history;
  late Folders local;
  late Remote remote;
  late TestGrant grant;
  late TestSource source;
  late MemoryGuard guard;
  late String subject;
  late Future<SyncSettings> Function() load;
  late BackgroundDriveJob job;

  setUp(() {
    events = StreamController<NetworkKind>.broadcast(sync: true);
    gate = NetworkGate(events.stream);
    events.add(NetworkKind.wifi);
    history = History();
    local = Folders();
    remote = Remote();
    grant = TestGrant('test-token');
    source = TestSource(grant);
    guard = MemoryGuard();
    subject = 'account';
    load = () async => settings;
    job = BackgroundDriveJob(
      loadSettings: () => load(),
      gate: gate,
      guard: guard,
      grants: source,
      local: local,
      openHistory: () async => history,
      vault: MemoryVault(),
      clientFactory: () => TestClient(remote, () => subject),
    );
  });
  tearDown(() async {
    await gate.dispose();
    await events.close();
  });

  test('verifies identity, scans and uploads under the runner guard', () async {
    expect(
      await job.run('pair', cancelled: () => false),
      BackgroundRunStatus.completed,
    );
    expect(remote.createRequests, 1);
    expect(history.entries['file.txt'], isNotNull);
    expect(grant.closed, isTrue);
    expect(guard.held, isFalse);
  });

  test('wrong Google account never starts a transfer', () async {
    subject = 'different';
    expect(
      await job.run('pair', cancelled: () => false),
      BackgroundRunStatus.authorizationRequired,
    );
    expect(remote.createRequests, 0);
    expect(history.entries, isEmpty);
  });

  test(
    'policy change before acquiring the run does not use a stale client policy',
    () async {
      var calls = 0;
      load = () async => ++calls == 1
          ? settings
          : const SyncSettings(
              defaultNetwork: NetworkPolicy.roaming,
              pairs: [pair],
            );
      expect(
        await job.run('pair', cancelled: () => false),
        BackgroundRunStatus.configurationChanged,
      );
      expect(source.calls, 0);
      expect(remote.createRequests, 0);
    },
  );

  test('a disallowed network prevents authorization', () async {
    events.add(NetworkKind.mobile);
    expect(
      await job.run('pair', cancelled: () => false),
      BackgroundRunStatus.networkDenied,
    );
    expect(source.calls, 0);
    expect(remote.createRequests, 0);
  });

  test('unhandled empty directory is reported as an incomplete run', () async {
    local.emptyDirectory = true;
    expect(
      await job.run('pair', cancelled: () => false),
      BackgroundRunStatus.incomplete,
    );
    expect(remote.createRequests, 1);
    expect(guard.held, isFalse);
  });

  test('network transition aborts an in-flight identity request', () async {
    final blocking = BlockingIdentityClient();
    job = BackgroundDriveJob(
      loadSettings: () => load(),
      gate: gate,
      guard: guard,
      grants: source,
      local: local,
      openHistory: () async => history,
      vault: MemoryVault(),
      clientFactory: () => blocking,
    );
    final running = job.run('pair', cancelled: () => false);
    await blocking.started.future;
    events.add(NetworkKind.mobile);
    expect(await running, BackgroundRunStatus.interrupted);
    await blocking.aborted.future;
    expect(grant.closed, isTrue);
    expect(remote.createRequests, 0);
    expect(guard.held, isFalse);
  });

  test('worker cancellation aborts an in-flight identity request', () async {
    final blocking = BlockingIdentityClient();
    final stop = Completer<void>();
    job = BackgroundDriveJob(
      loadSettings: () => load(),
      gate: gate,
      guard: guard,
      grants: source,
      local: local,
      openHistory: () async => history,
      vault: MemoryVault(),
      clientFactory: () => blocking,
    );
    final running = job.run(
      'pair',
      cancelled: () => false,
      cancellationSignal: stop.future,
    );
    await blocking.started.future;
    stop.complete();
    expect(await running, BackgroundRunStatus.interrupted);
    await blocking.aborted.future;
    expect(grant.closed, isTrue);
    expect(remote.createRequests, 0);
    expect(guard.held, isFalse);
  });
}

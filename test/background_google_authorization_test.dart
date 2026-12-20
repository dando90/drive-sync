import 'dart:async';
import 'dart:convert';

import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/drive/background_google_authorization.dart';
import 'package:drivesync/drive/drive_checksum_resolver.dart';
import 'package:drivesync/drive/drive_id_reservations.dart';
import 'package:drivesync/drive/drive_lookup.dart';
import 'package:drivesync/drive/new_file_upload.dart';
import 'package:drivesync/drive/resumable_upload.dart';
import 'package:drivesync/drive/secure_upload_sessions.dart';
import 'package:drivesync/sync/background_sync_runner.dart';
import 'package:drivesync/sync/network_gate.dart';
import 'package:drivesync/sync/policy_http_client.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'new_file_upload_test.dart'
    show
        MemoryGuard,
        MemoryHistory,
        MemoryUploadIntents,
        MemoryVault,
        Remote,
        Source,
        version;

class TestGrant implements SilentGoogleGrant {
  TestGrant(this.token);
  final String? token;
  bool closed = false;
  bool invalidated = false;
  @override
  bool get valid => !closed && !invalidated;
  @override
  Future<String?> accessToken() async => token;
  @override
  Future<void> invalidate() async => invalidated = true;
  @override
  Future<void> close() async => closed = true;
}

class TestSource implements SilentGoogleGrantSource {
  TestSource(this.grant);
  final TestGrant? grant;
  int calls = 0;
  @override
  Future<SilentGoogleGrant?> tryAcquire(
    String expectedAccountId, {
    required bool Function() permitted,
  }) async {
    calls++;
    return grant;
  }
}

class DelayedSource implements SilentGoogleGrantSource {
  DelayedSource(this.grant);
  final TestGrant grant;
  final entered = Completer<void>();
  final resume = Completer<void>();
  @override
  Future<SilentGoogleGrant?> tryAcquire(
    String expectedAccountId, {
    required bool Function() permitted,
  }) async {
    entered.complete();
    await resume.future;
    return grant;
  }
}

class BlockingIdentityClient extends http.BaseClient {
  final started = Completer<void>();
  final aborted = Completer<void>();
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    started.complete();
    await (request as http.Abortable).abortTrigger;
    aborted.complete();
    throw http.RequestAbortedException(request.url);
  }
}

void main() {
  const discovery = {
    'issuer': 'https://accounts.google.com',
    'userinfo_endpoint': 'https://openidconnect.googleapis.com/v1/userinfo',
  };

  test('verifies subject before giving access and closes the grant', () async {
    final grant = TestGrant('test-token');
    final requests = <http.Request>[];
    final auth = BackgroundGoogleAuthorization(
      source: TestSource(grant),
      networkPermitted: () => true,
      client: MockClient((request) async {
        requests.add(request);
        if (request.url.host == 'accounts.google.com') {
          expect(request.headers['authorization'], isNull);
          return http.Response(jsonEncode(discovery), 200);
        }
        expect(request.url.host, 'openidconnect.googleapis.com');
        expect(request.headers['authorization'], 'Bearer test-token');
        expect(request.followRedirects, isFalse);
        return http.Response('{"sub":"account-id"}', 200);
      }),
    );
    final lease = await auth.tryAcquire('account-id', permitted: () => true);
    expect(lease, isNotNull);
    expect(lease!.accountId, 'account-id');
    expect(await lease.headers(), {'Authorization': 'Bearer test-token'});
    final driveAuth = BackgroundDriveAuth(lease);
    expect(driveAuth.accountId, 'account-id');
    expect(await driveAuth.headers(), {'Authorization': 'Bearer test-token'});
    await expectLater(
      driveAuth.signIn(webClientId: 'unused'),
      throwsUnsupportedError,
    );
    await expectLater(driveAuth.signOut(), throwsUnsupportedError);
    expect(requests, hasLength(2));
    await lease.close();
    expect(grant.closed, isTrue);
    expect(lease.valid, isFalse);
    expect(driveAuth.accountId, isNull);
    await expectLater(lease.headers(), throwsStateError);
  });

  test(
    'wrong subject and untrusted discovery endpoint never grant access',
    () async {
      for (final malicious in [false, true]) {
        final grant = TestGrant('test-token');
        var requests = 0;
        final auth = BackgroundGoogleAuthorization(
          source: TestSource(grant),
          networkPermitted: () => true,
          client: MockClient((request) async {
            requests++;
            if (request.url.host == 'accounts.google.com') {
              return http.Response(
                jsonEncode(
                  malicious
                      ? {
                          ...discovery,
                          'userinfo_endpoint':
                              'https://evil.example/v1/userinfo',
                        }
                      : discovery,
                ),
                200,
              );
            }
            return http.Response('{"sub":"different-account"}', 200);
          }),
        );
        expect(
          await auth.tryAcquire('account-id', permitted: () => true),
          isNull,
        );
        expect(grant.closed, isTrue);
        expect(requests, malicious ? 1 : 2);
      }
    },
  );

  test(
    'no grant or invalid token fails closed without a network request',
    () async {
      for (final grant in [null, TestGrant('invalid\r\ntoken')]) {
        final source = TestSource(grant);
        final auth = BackgroundGoogleAuthorization(
          source: source,
          networkPermitted: () => true,
          client: MockClient(
            (_) async => throw StateError('unexpected request'),
          ),
        );
        expect(
          await auth.tryAcquire('account-id', permitted: () => true),
          isNull,
        );
        expect(source.calls, 1);
        if (grant != null) expect(grant.closed, isTrue);
      }
    },
  );

  test('redirects and oversized discovery responses are rejected', () async {
    for (final response in [
      http.Response('', 302, headers: {'location': 'https://evil.example/'}),
      http.Response('x' * 65537, 200),
    ]) {
      final grant = TestGrant('test-token');
      var requests = 0;
      final auth = BackgroundGoogleAuthorization(
        source: TestSource(grant),
        networkPermitted: () => true,
        client: MockClient((request) async {
          requests++;
          expect(request.followRedirects, isFalse);
          return response;
        }),
      );
      expect(
        await auth.tryAcquire('account-id', permitted: () => true),
        isNull,
      );
      expect(requests, 1);
      expect(grant.closed, isTrue);
    }
  });

  test(
    'network becoming disallowed prevents identity use and closes the grant',
    () async {
      final grant = TestGrant('test-token');
      var allowed = true;
      final auth = BackgroundGoogleAuthorization(
        source: TestSource(grant),
        networkPermitted: () => allowed,
        client: MockClient((_) async {
          allowed = false;
          return http.Response(jsonEncode(discovery), 200);
        }),
      );
      expect(
        await auth.tryAcquire('account-id', permitted: () => true),
        isNull,
      );
      expect(grant.closed, isTrue);
    },
  );

  test('a 401 from identity validation invalidates the grant', () async {
    final grant = TestGrant('test-token');
    final auth = BackgroundGoogleAuthorization(
      source: TestSource(grant),
      networkPermitted: () => true,
      client: MockClient(
        (request) async => request.url.host == 'accounts.google.com'
            ? http.Response(jsonEncode(discovery), 200)
            : http.Response('', 401),
      ),
    );
    expect(await auth.tryAcquire('account-id', permitted: () => true), isNull);
    expect(grant.invalidated, isTrue);
    expect(grant.closed, isTrue);
  });

  test(
    'a Drive 401 invalidates the lease without replaying the request',
    () async {
      final grant = TestGrant('test-token');
      final auth = BackgroundGoogleAuthorization(
        source: TestSource(grant),
        networkPermitted: () => true,
        client: MockClient(
          (request) async => request.url.host == 'accounts.google.com'
              ? http.Response(jsonEncode(discovery), 200)
              : http.Response('{"sub":"account-id"}', 200),
        ),
      );
      final lease = (await auth.tryAcquire(
        'account-id',
        permitted: () => true,
      ))!;
      var requests = 0;
      final client = BackgroundDriveCredentialClient(
        MockClient((_) async {
          requests++;
          return http.Response('denied', 401);
        }),
        lease,
      );
      final response = await client.post(
        Uri.https('www.googleapis.com', '/upload'),
      );
      expect(response.statusCode, 401);
      expect(requests, 1);
      expect(lease.valid, isFalse);
      expect(grant.invalidated, isTrue);
      expect(grant.closed, isTrue);
      await expectLater(lease.headers(), throwsStateError);
      await expectLater(
        client.post(Uri.https('www.googleapis.com', '/again')),
        throwsStateError,
      );
      expect(requests, 1);
      client.close();
    },
  );

  test('a Drive 403 does not invalidate the token', () async {
    final grant = TestGrant('test-token');
    final auth = BackgroundGoogleAuthorization(
      source: TestSource(grant),
      networkPermitted: () => true,
      client: MockClient(
        (request) async => request.url.host == 'accounts.google.com'
            ? http.Response(jsonEncode(discovery), 200)
            : http.Response('{"sub":"account-id"}', 200),
      ),
    );
    final lease = (await auth.tryAcquire('account-id', permitted: () => true))!;
    final client = BackgroundDriveCredentialClient(
      MockClient((_) async => http.Response('', 403)),
      lease,
    );
    expect(
      (await client.get(Uri.https('www.googleapis.com', '/drive'))).statusCode,
      403,
    );
    expect(lease.valid, isTrue);
    expect(grant.invalidated, isFalse);
    await lease.close();
    client.close();
  });

  test(
    'a temporary forbidden network during token acquisition prevents identity requests',
    () async {
      final events = StreamController<NetworkKind>.broadcast(sync: true);
      addTearDown(events.close);
      var network = NetworkKind.wifi;
      final grant = TestGrant('test-token');
      final source = DelayedSource(grant);
      var requests = 0;
      final auth = BackgroundGoogleAuthorization(
        source: source,
        networkPermitted: () => true,
        client: MockClient((_) async {
          requests++;
          return http.Response('{}', 200);
        }),
      );
      final runner = BackgroundSyncRunner(
        loadSettings: () async => const SyncSettings(
          defaultNetwork: NetworkPolicy.wifiOnly,
          pairs: [
            FolderPair(
              id: 'pair',
              localTreeUri: 'local',
              driveFolderId: 'drive',
              driveAccountId: 'account-id',
              direction: SyncDirection.bidirectional,
            ),
          ],
        ),
        network: () => network,
        networkChanges: events.stream,
        guard: MemoryGuard(),
        authorization: auth,
        execute: (_, __, ___, ____) async => fail('unexpected execution'),
      );
      final running = runner.run('pair', cancelled: () => false);
      await source.entered.future;
      network = NetworkKind.mobile;
      events.add(network);
      network = NetworkKind.wifi;
      events.add(network);
      source.resume.complete();
      expect(await running, BackgroundRunStatus.interrupted);
      expect(requests, 0);
      expect(grant.closed, isTrue);
    },
  );

  test(
    'a transient forbidden network during discovery prevents sending the token',
    () async {
      final events = StreamController<NetworkKind>.broadcast(sync: true);
      addTearDown(events.close);
      var network = NetworkKind.wifi;
      final grant = TestGrant('test-token');
      var requests = 0;
      final auth = BackgroundGoogleAuthorization(
        source: TestSource(grant),
        networkPermitted: () => true,
        client: MockClient((_) async {
          requests++;
          network = NetworkKind.mobile;
          events.add(network);
          network = NetworkKind.wifi;
          events.add(network);
          return http.Response(jsonEncode(discovery), 200);
        }),
      );
      final runner = BackgroundSyncRunner(
        loadSettings: () async => const SyncSettings(
          defaultNetwork: NetworkPolicy.wifiOnly,
          pairs: [
            FolderPair(
              id: 'pair',
              localTreeUri: 'local',
              driveFolderId: 'drive',
              driveAccountId: 'account-id',
              direction: SyncDirection.bidirectional,
            ),
          ],
        ),
        network: () => network,
        networkChanges: events.stream,
        guard: MemoryGuard(),
        authorization: auth,
        execute: (_, __, ___, ____) async => fail('unexpected execution'),
      );
      expect(
        await runner.run('pair', cancelled: () => false),
        BackgroundRunStatus.interrupted,
      );
      expect(requests, 1);
      expect(grant.closed, isTrue);
    },
  );

  test('network change aborts an in-flight identity request', () async {
    final events = StreamController<NetworkKind>.broadcast(sync: true);
    final gate = NetworkGate(events.stream);
    final inner = BlockingIdentityClient();
    final client = PolicyHttpClient(inner, gate, NetworkPolicy.wifiOnly, null);
    final grant = TestGrant('test-token');
    events.add(NetworkKind.wifi);
    try {
      final auth = BackgroundGoogleAuthorization(
        source: TestSource(grant),
        client: client,
        networkPermitted: () => gate.allows(NetworkPolicy.wifiOnly, null),
      );
      final runner = BackgroundSyncRunner(
        loadSettings: () async => const SyncSettings(
          defaultNetwork: NetworkPolicy.wifiOnly,
          pairs: [
            FolderPair(
              id: 'pair',
              localTreeUri: 'local',
              driveFolderId: 'drive',
              driveAccountId: 'account-id',
              direction: SyncDirection.bidirectional,
            ),
          ],
        ),
        network: () => gate.current,
        networkChanges: gate.changes,
        guard: MemoryGuard(),
        authorization: auth,
        execute: (_, __, ___, ____) async => fail('unexpected execution'),
      );
      final running = runner.run('pair', cancelled: () => false);
      await inner.started.future.timeout(const Duration(seconds: 2));
      events.add(NetworkKind.mobile);
      events.add(NetworkKind.wifi);
      expect(
        await running.timeout(const Duration(seconds: 2)),
        BackgroundRunStatus.interrupted,
      );
      await inner.aborted.future.timeout(const Duration(seconds: 2));
      expect(grant.closed, isTrue);
    } finally {
      client.close();
      await gate.dispose();
      await events.close();
    }
  });

  test('runner executes only for the verified Google account', () async {
    final events = StreamController<NetworkKind>.broadcast(sync: true);
    addTearDown(events.close);
    for (final subject in ['account-id', 'another-account']) {
      final grant = TestGrant('test-token');
      final remote = Remote();
      final history = MemoryHistory();
      final vault = MemoryVault();
      final auth = BackgroundGoogleAuthorization(
        source: TestSource(grant),
        networkPermitted: () => true,
        client: MockClient(
          (request) async => request.url.host == 'accounts.google.com'
              ? http.Response(jsonEncode(discovery), 200)
              : http.Response(jsonEncode({'sub': subject}), 200),
        ),
      );
      var executed = false;
      final runner = BackgroundSyncRunner(
        loadSettings: () async => const SyncSettings(
          defaultNetwork: NetworkPolicy.wifiOnly,
          pairs: [
            FolderPair(
              id: 'pair',
              localTreeUri: 'local',
              driveFolderId: 'drive',
              driveAccountId: 'account-id',
              direction: SyncDirection.bidirectional,
            ),
          ],
        ),
        network: () => NetworkKind.wifi,
        networkChanges: events.stream,
        guard: MemoryGuard(),
        authorization: auth,
        execute: (_, account, allowed, guard) async {
          expect(allowed(), isTrue);
          expect(account, isA<BackgroundDriveAccountLease>());
          final driveAuth = BackgroundDriveAuth(
            account as BackgroundDriveAccountLease,
          );
          expect(driveAuth.accountId, 'account-id');
          expect(await driveAuth.headers(), {
            'Authorization': 'Bearer test-token',
          });
          final driveClient = BackgroundDriveCredentialClient(
            remote.client,
            driveAuth.lease,
          );
          final upload = NewFileUpload(
            guard: guard,
            history: history,
            intents: MemoryUploadIntents(),
            lookup: DriveLookup(
              client: driveClient,
              headers: driveAuth.headers,
              networkPermitted: allowed,
            ),
            ids: DriveIdReservations(
              client: driveClient,
              headers: driveAuth.headers,
              vault: vault,
            ),
            uploader: ResumableDriveUpload(
              client: driveClient,
              headers: driveAuth.headers,
              sessions: SecureUploadSessions(vault: vault),
            ),
            checksum: DriveChecksumResolver(
              client: driveClient,
              headers: driveAuth.headers,
            ),
          );
          await upload.run(
            pairId: 'pair',
            expectedAccountId: 'account-id',
            currentAccountId: () => driveAuth.accountId,
            parentId: 'parent',
            relativePath: 'file.txt',
            expectedLocal: version,
            source: Source(),
            verifyLocal: () async => version,
            networkPermitted: allowed,
          );
          driveClient.close();
          executed = true;
        },
      );
      expect(
        await runner.run('pair', cancelled: () => false),
        subject == 'account-id'
            ? BackgroundRunStatus.completed
            : BackgroundRunStatus.authorizationRequired,
      );
      expect(executed, subject == 'account-id');
      expect(remote.createRequests, subject == 'account-id' ? 1 : 0);
      expect(history.values.containsKey('file.txt'), subject == 'account-id');
      expect(grant.closed, isTrue);
    }
  });

  test(
    'runner interrupts an upload on 401 without writing history or retrying',
    () async {
      final events = StreamController<NetworkKind>.broadcast(sync: true);
      addTearDown(events.close);
      final grant = TestGrant('test-token');
      final history = MemoryHistory();
      final vault = MemoryVault();
      final guard = MemoryGuard();
      var requests = 0;
      final authorization = BackgroundGoogleAuthorization(
        source: TestSource(grant),
        networkPermitted: () => true,
        client: MockClient(
          (request) async => request.url.host == 'accounts.google.com'
              ? http.Response(jsonEncode(discovery), 200)
              : http.Response('{"sub":"account-id"}', 200),
        ),
      );
      final runner = BackgroundSyncRunner(
        loadSettings: () async => const SyncSettings(
          defaultNetwork: NetworkPolicy.wifiOnly,
          pairs: [
            FolderPair(
              id: 'pair',
              localTreeUri: 'local',
              driveFolderId: 'drive',
              driveAccountId: 'account-id',
              direction: SyncDirection.bidirectional,
            ),
          ],
        ),
        network: () => NetworkKind.wifi,
        networkChanges: events.stream,
        guard: guard,
        authorization: authorization,
        execute: (_, account, allowed, operationGuard) async {
          final driveAuth = BackgroundDriveAuth(
            account as BackgroundDriveAccountLease,
          );
          final client = BackgroundDriveCredentialClient(
            MockClient((_) async {
              requests++;
              return http.Response('', 401);
            }),
            driveAuth.lease,
          );
          try {
            final upload = NewFileUpload(
              guard: operationGuard,
              history: history,
              intents: MemoryUploadIntents(),
              lookup: DriveLookup(
                client: client,
                headers: driveAuth.headers,
                networkPermitted: allowed,
              ),
              ids: DriveIdReservations(
                client: client,
                headers: driveAuth.headers,
                vault: vault,
              ),
              uploader: ResumableDriveUpload(
                client: client,
                headers: driveAuth.headers,
                sessions: SecureUploadSessions(vault: vault),
              ),
              checksum: DriveChecksumResolver(
                client: client,
                headers: driveAuth.headers,
              ),
            );
            await upload.run(
              pairId: 'pair',
              expectedAccountId: 'account-id',
              currentAccountId: () => driveAuth.accountId,
              parentId: 'parent',
              relativePath: 'file.txt',
              expectedLocal: version,
              source: Source(),
              verifyLocal: () async => version,
              networkPermitted: allowed,
            );
          } finally {
            client.close();
          }
        },
      );
      expect(
        await runner.run('pair', cancelled: () => false),
        BackgroundRunStatus.interrupted,
      );
      expect(requests, 1);
      expect(history.values, isEmpty);
      expect(grant.invalidated, isTrue);
      expect(guard.held, isFalse);
    },
  );

  test('a 401 after an ambiguous upload keeps the recovery intent', () async {
    final events = StreamController<NetworkKind>.broadcast(sync: true);
    addTearDown(events.close);
    final grant = TestGrant('test-token');
    final history = MemoryHistory();
    final vault = MemoryVault();
    final intents = MemoryUploadIntents();
    final remote = Remote();
    final guard = MemoryGuard();
    var uploadResponses = 0;
    final auth = BackgroundGoogleAuthorization(
      source: TestSource(grant),
      networkPermitted: () => true,
      client: MockClient(
        (request) async => request.url.host == 'accounts.google.com'
            ? http.Response(jsonEncode(discovery), 200)
            : http.Response('{"sub":"account-id"}', 200),
      ),
    );
    final runner = BackgroundSyncRunner(
      loadSettings: () async => const SyncSettings(
        defaultNetwork: NetworkPolicy.wifiOnly,
        pairs: [
          FolderPair(
            id: 'pair',
            localTreeUri: 'local',
            driveFolderId: 'drive',
            driveAccountId: 'account-id',
            direction: SyncDirection.bidirectional,
          ),
        ],
      ),
      network: () => NetworkKind.wifi,
      networkChanges: events.stream,
      guard: guard,
      authorization: auth,
      execute: (_, account, allowed, operationGuard) async {
        final driveAuth = BackgroundDriveAuth(
          account as BackgroundDriveAccountLease,
        );
        final client = BackgroundDriveCredentialClient(
          MockClient((request) async {
            final copy = http.Request(request.method, request.url)
              ..headers.addAll(request.headers)
              ..bodyBytes = request.bodyBytes;
            final response = await remote.client.send(copy);
            final bytes = await response.stream.toBytes();
            if (request.url.path == '/upload/session' &&
                request.method == 'PUT') {
              uploadResponses++;
              return http.Response('', 401);
            }
            return http.Response.bytes(
              bytes,
              response.statusCode,
              headers: response.headers,
            );
          }),
          driveAuth.lease,
        );
        try {
          final upload = NewFileUpload(
            guard: operationGuard,
            history: history,
            intents: intents,
            lookup: DriveLookup(
              client: client,
              headers: driveAuth.headers,
              networkPermitted: allowed,
            ),
            ids: DriveIdReservations(
              client: client,
              headers: driveAuth.headers,
              vault: vault,
            ),
            uploader: ResumableDriveUpload(
              client: client,
              headers: driveAuth.headers,
              sessions: SecureUploadSessions(vault: vault),
            ),
            checksum: DriveChecksumResolver(
              client: client,
              headers: driveAuth.headers,
            ),
          );
          await upload.run(
            pairId: 'pair',
            expectedAccountId: 'account-id',
            currentAccountId: () => driveAuth.accountId,
            parentId: 'parent',
            relativePath: 'file.txt',
            expectedLocal: version,
            source: Source(),
            verifyLocal: () async => version,
            networkPermitted: allowed,
          );
        } finally {
          client.close();
        }
      },
    );
    expect(
      await runner.run('pair', cancelled: () => false),
      BackgroundRunStatus.interrupted,
    );
    expect(remote.uploaded, isTrue);
    expect(remote.createRequests, 1);
    expect(uploadResponses, 1);
    expect(history.values, isEmpty);
    expect(await intents.hasPendingUpload('pair', 'file.txt'), isTrue);
    expect(vault.values, isNotEmpty);
    expect(grant.invalidated, isTrue);
    expect(guard.held, isFalse);
  });
}

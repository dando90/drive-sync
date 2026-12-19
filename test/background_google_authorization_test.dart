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
  @override
  bool get valid => !closed;
  @override
  Future<String?> accessToken() async => token;
  @override
  Future<void> close() async => closed = true;
}

class TestSource implements SilentGoogleGrantSource {
  TestSource(this.grant);
  final TestGrant? grant;
  int calls = 0;
  @override
  Future<SilentGoogleGrant?> tryAcquire(String expectedAccountId) async {
    calls++;
    return grant;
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
    final lease = await auth.tryAcquire('account-id');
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
        expect(await auth.tryAcquire('account-id'), isNull);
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
        expect(await auth.tryAcquire('account-id'), isNull);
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
      expect(await auth.tryAcquire('account-id'), isNull);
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
      expect(await auth.tryAcquire('account-id'), isNull);
      expect(grant.closed, isTrue);
    },
  );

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
          final upload = NewFileUpload(
            guard: guard,
            history: history,
            intents: MemoryUploadIntents(),
            lookup: DriveLookup(
              client: remote.client,
              headers: driveAuth.headers,
              networkPermitted: allowed,
            ),
            ids: DriveIdReservations(
              client: remote.client,
              headers: driveAuth.headers,
              vault: vault,
            ),
            uploader: ResumableDriveUpload(
              client: remote.client,
              headers: driveAuth.headers,
              sessions: SecureUploadSessions(vault: vault),
            ),
            checksum: DriveChecksumResolver(
              client: remote.client,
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
}

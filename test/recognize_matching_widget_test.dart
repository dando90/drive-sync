import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/drive/new_file_upload.dart';
import 'package:drivesync/platform/platform_services.dart';
import 'package:drivesync/ports/drive_auth.dart';
import 'package:drivesync/ports/experimental_download.dart';
import 'package:drivesync/sync/sync_preview.dart';
import 'package:drivesync/ports/download_recovery.dart';
import 'package:drivesync/ports/network_events.dart';
import 'package:drivesync/ports/secret_vault.dart';
import 'package:drivesync/sync/run_guard.dart';
import 'package:drivesync/sync/storage.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:drivesync/sync/sync_preview_page.dart';
import 'package:drivesync/sync/upload_intent_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'download_probe_widget_test.dart' as probe;
import 'new_file_upload_test.dart' show MemoryUploadIntents;

class PreviewAuth extends Fake implements DriveAuth {
  @override
  String? accountId = 'account';
  @override
  Future<String> signIn({required String webClientId}) async =>
      'user@example.com';
  @override
  Future<Map<String, String>> headers() async => {};
}

class PreviewNetwork extends Fake implements NetworkEvents {
  final events = StreamController<NetworkKind>.broadcast(sync: true);
  @override
  Stream<NetworkKind> watch() => events.stream;
}

class PreviewHistory extends Fake
    implements
        HistoryStore,
        DownloadRecoveryStore,
        LocalDirectoryRecoveryStore,
        UploadIntentStore {
  final entries = <String, PreviousVersions>{};
  final intents = MemoryUploadIntents();
  @override
  Future<void> prepareUpload({
    required String pairId,
    required String path,
    required String identityHash,
    required String sourceHash,
    DateTime? sourceModifiedAt,
  }) => intents.prepareUpload(
    pairId: pairId,
    path: path,
    identityHash: identityHash,
    sourceHash: sourceHash,
    sourceModifiedAt: sourceModifiedAt,
  );
  @override
  Future<bool> hasPendingUpload(String pairId, String path) =>
      intents.hasPendingUpload(pairId, path);
  @override
  Future<List<String>> pendingUploadPaths(String pairId) =>
      intents.pendingUploadPaths(pairId);
  @override
  Future<PendingUploadVersion?> pendingUploadVersion(
    String pairId,
    String path,
  ) => intents.pendingUploadVersion(pairId, path);
  @override
  Future<void> finishUpload({
    required String pairId,
    required String path,
    required String identityHash,
    required String sourceHash,
  }) => intents.finishUpload(
    pairId: pairId,
    path: path,
    identityHash: identityHash,
    sourceHash: sourceHash,
  );
  @override
  Future<List<PendingDownload>> pendingDownloads(String pairId) async => [];
  @override
  Future<List<PendingLocalDirectory>> pendingLocalDirectories(
    String pairId,
  ) async => [];
  @override
  Future<Map<String, PreviousVersions>> load(String pairId) async =>
      Map.of(entries);
  @override
  Future<void> save(
    String pairId,
    Map<String, PreviousVersions> versions,
  ) async {
    entries
      ..clear()
      ..addAll(versions);
  }

  @override
  Future<void> close() async {}
}

class PreviewGuard extends Fake implements SyncRunGuard {
  bool busy = false;
  @override
  Future<SyncRunLease?> tryAcquire(String pairId) async {
    if (busy) return null;
    busy = true;
    return PreviewLease(this);
  }
}

class PreviewLease implements SyncRunLease {
  PreviewLease(this.guard);
  final PreviewGuard guard;
  @override
  Future<void> release() async => guard.busy = false;
}

class PreviewVault extends Fake implements SecretVault {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> delete(String key) async {}
}

class TwoMatchingFolders extends probe.TestFolders {
  @override
  Future<LocalSnapshot> scan(String treeUri) async => LocalSnapshot(
    files: [
      for (final name in ['a.txt', 'b.txt'])
        StoredFile(
          path: name,
          version: FileVersion(
            fingerprint: 'a' * 64,
            modifiedAt: DateTime.utc(2025),
          ),
        ),
    ],
  );
}

class ReservationVault extends PreviewVault {
  @override
  Future<String?> read(String key) async {
    final identity = newUploadIdentity(
      'pair',
      'account',
      'drive',
      'b.txt',
      'a' * 64,
    );
    final expected =
        'drivesync.fileid.${sha256.convert(utf8.encode(identity))}';
    return key == expected ? 'reserved-id' : null;
  }
}

class PreviewExperimentalDownload extends Fake implements ExperimentalDownload {
  String? path;
  @override
  Future<void> run({
    required FolderPair pair,
    required String path,
    required PreviewDownload? preview,
    required DriveAuth auth,
    required http.Client client,
    required bool Function() permitted,
    void Function(int received, int total)? onProgress,
  }) async {
    expect(permitted(), isTrue);
    expect(preview?.fileId, 'file-id');
    this.path = path;
  }
}

void main() {
  testWidgets('pending upload blocks matching baseline until reconciled', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final network = PreviewNetwork();
    addTearDown(network.events.close);
    final history = PreviewHistory();
    await history.intents.prepareUpload(
      pairId: 'pair',
      path: 'assente.txt',
      identityHash: 'b' * 64,
      sourceHash: 'c' * 64,
    );
    final guard = PreviewGuard();
    await tester.pumpWidget(
      MaterialApp(
        home: SyncPreviewPage(
          pair: const FolderPair(
            id: 'pair',
            localTreeUri: 'local',
            driveFolderId: 'drive',
            driveAccountId: 'account',
            direction: SyncDirection.bidirectional,
          ),
          defaultNetwork: NetworkPolicy.wifiOnly,
          services: PlatformServices(
            local: TwoMatchingFolders(),
            network: network,
            auth: PreviewAuth(),
            openHistory: () async => history,
            runGuard: guard,
            vault: ReservationVault(),
            displayAwake: probe.TestDisplay(),
          ),
          driveClientFactory: () => MockClient((request) async {
            if (request.url.path == '/drive/v3/files/drive') {
              return http.Response(
                '{"id":"drive","mimeType":"application/vnd.google-apps.folder","trashed":false}',
                200,
              );
            }
            if (request.url.path == '/drive/v3/files') {
              return http.Response(
                jsonEncode({
                  'files': [
                    for (final (name, id) in [
                      ('a.txt', 'existing-id'),
                      ('b.txt', 'reserved-id'),
                    ])
                      {
                        'id': id,
                        'name': name,
                        'mimeType': 'text/plain',
                        'size': '1',
                        'modifiedTime': '2025-01-01T00:00:00Z',
                        'sha256Checksum': 'a' * 64,
                      },
                  ],
                }),
                200,
              );
            }
            throw StateError('unexpected request');
          }),
        ),
      ),
    );
    network.events.add(NetworkKind.wifi);
    await tester.pump();
    await tester.tap(find.text('Accedi e calcola anteprima'));
    await tester.pumpAndSettle();
    expect(find.text('assente.txt'), findsOneWidget);
    expect(find.text('Caricamento da riconciliare'), findsOneWidget);
    expect(find.text('File identici da registrare: 1'), findsOneWidget);
    expect(
      find.textContaining('caricamenti interrotti prima di riconoscere'),
      findsOneWidget,
    );
    final button = tester.widget<TextButton>(
      find.widgetWithText(TextButton, 'Riconosci file già identici'),
    );
    expect(button.onPressed, isNull);
    expect(history.entries, isEmpty);
    expect(guard.busy, isFalse);
    await tester.ensureVisible(find.text('Verifica caricamento'));
    await tester.tap(find.text('Verifica caricamento'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Verifica non completata'), findsOneWidget);
    expect(await history.hasPendingUpload('pair', 'assente.txt'), isTrue);
    final oldVersion = FileVersion(
      fingerprint: 'c' * 64,
      modifiedAt: DateTime.utc(2025),
    );
    history.entries['assente.txt'] = PreviousVersions(
      local: oldVersion,
      cloud: oldVersion,
    );
    final identity = newUploadIdentity(
      'pair',
      'account',
      'drive',
      'assente.txt',
      oldVersion.fingerprint,
    );
    history.intents.entries['pair/assente.txt'] = (
      sha256.convert(utf8.encode(identity)).toString(),
      oldVersion.fingerprint,
    );
    await tester.tap(find.text('Verifica caricamento'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Caricamento verificato per assente.txt. Ricalcola l’anteprima.',
      ),
      findsOneWidget,
    );
    expect(await history.hasPendingUpload('pair', 'assente.txt'), isFalse);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'download probe verifies Drive bytes without writing to the pair',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({
        'google_web_client_id': '123-client.apps.googleusercontent.com',
      });
      final network = PreviewNetwork();
      addTearDown(network.events.close);
      final history = PreviewHistory();
      final guard = PreviewGuard();
      final experimental = PreviewExperimentalDownload();
      final directory = Directory.systemTemp.createTempSync('drivesync-probe-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final bytes = utf8.encode('prova');
      final metadata = {
        'id': 'file-id',
        'name': 'demo.txt',
        'mimeType': 'text/plain',
        'modifiedTime': '2025-01-01T00:00:00Z',
        'size': '${bytes.length}',
        'sha256Checksum': sha256.convert(bytes).toString(),
        'parents': ['drive'],
        'trashed': false,
      };
      var mediaRequests = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: SyncPreviewPage(
            pair: const FolderPair(
              id: 'pair',
              localTreeUri: 'content://tree/local',
              driveFolderId: 'drive',
              driveAccountId: 'account',
              direction: SyncDirection.cloudToLocal,
            ),
            defaultNetwork: NetworkPolicy.wifiOnly,
            services: PlatformServices(
              local: probe.TestFolders()..empty = true,
              network: network,
              auth: PreviewAuth(),
              openHistory: () async => history,
              runGuard: guard,
              vault: PreviewVault(),
              displayAwake: probe.TestDisplay(),
              openDownloadProbeDirectory: () async => directory,
              experimentalDownload: experimental,
            ),
            driveClientFactory: () => MockClient((request) async {
              expect(request.method, 'GET');
              if (request.url.queryParameters['alt'] == 'media') {
                mediaRequests++;
                return http.Response.bytes(bytes, 200);
              }
              return http.Response(
                jsonEncode(switch (request.url.path) {
                  '/drive/v3/files/drive' => {
                    'id': 'drive',
                    'mimeType': 'application/vnd.google-apps.folder',
                    'trashed': false,
                  },
                  '/drive/v3/files' => {
                    'files': [metadata],
                  },
                  '/drive/v3/files/file-id' => metadata,
                  _ => throw StateError('Richiesta inattesa'),
                }),
                200,
              );
            }),
          ),
        ),
      );
      network.events.add(NetworkKind.wifi);
      await tester.pump();
      await tester.tap(find.text('Accedi e calcola anteprima'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Dettagli dei file'));
      await tester.tap(find.text('Dettagli dei file'));
      await tester.pumpAndSettle();
      final button = find.text('Prova download');
      await tester.scrollUntilVisible(button, 100);
      await tester.ensureVisible(button);
      await tester.runAsync(() async {
        await tester.tap(button);
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        do {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        } while (guard.busy && DateTime.now().isBefore(deadline));
      });
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Download di prova verificato'),
        findsOneWidget,
      );
      expect(history.entries, isEmpty);
      expect(mediaRequests, 1);
      expect(directory.listSync(), isEmpty);
      final download = find.text('Scarica per prova: demo.txt');
      await tester.ensureVisible(download);
      await tester.tap(download);
      await tester.pumpAndSettle();
      expect(find.textContaining('senza file personali'), findsOneWidget);
      await tester.tap(find.text('Continua la prova'));
      await tester.pumpAndSettle();
      expect(experimental.path, 'demo.txt');
      expect(
        find.textContaining('Download sperimentale verificato'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final interruption in ['network', 'background']) {
    testWidgets(
      'interruption during matching does not save history: $interruption',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        SharedPreferences.setMockInitialValues({
          'google_web_client_id': '123-client.apps.googleusercontent.com',
        });
        final network = PreviewNetwork();
        final history = PreviewHistory();
        final guard = PreviewGuard();
        final started = Completer<void>();
        final release = Completer<void>();
        var blockRequest = false;
        http.Client client() => MockClient((request) async {
          if (blockRequest) {
            blockRequest = false;
            started.complete();
            await release.future;
          }
          if (request.url.path == '/drive/v3/files/drive') {
            return http.Response(
              '{"id":"drive","mimeType":"application/vnd.google-apps.folder","trashed":false}',
              200,
            );
          }
          if (request.url.path == '/drive/v3/files') {
            return http.Response(
              jsonEncode({
                'files': [
                  {
                    'id': 'file-id',
                    'name': 'demo.txt',
                    'mimeType': 'text/plain',
                    'modifiedTime': '2025-01-01T00:00:00Z',
                    'size': '1',
                    'sha256Checksum': 'a' * 64,
                  },
                ],
              }),
              200,
            );
          }
          throw StateError('unexpected request');
        });
        final services = PlatformServices(
          local: probe.TestFolders(),
          network: network,
          auth: PreviewAuth(),
          openHistory: () async => history,
          runGuard: guard,
          vault: PreviewVault(),
          displayAwake: probe.TestDisplay(),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: SyncPreviewPage(
              pair: const FolderPair(
                id: 'pair',
                localTreeUri: 'content://tree/local',
                driveFolderId: 'drive',
                driveAccountId: 'account',
                direction: SyncDirection.bidirectional,
              ),
              defaultNetwork: NetworkPolicy.wifiOnly,
              services: services,
              driveClientFactory: client,
            ),
          ),
        );
        network.events.add(NetworkKind.wifi);
        await tester.pump();
        await tester.tap(find.text('Accedi e calcola anteprima'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Altre azioni'));
        await tester.tap(find.text('Altre azioni'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('Riconosci file già identici'),
          120,
        );
        await tester.ensureVisible(find.text('Riconosci file già identici'));
        blockRequest = true;
        await tester.tap(find.text('Riconosci file già identici'));
        await tester.pump();
        expect(started.isCompleted, isTrue);
        if (interruption == 'network') {
          network.events.add(NetworkKind.mobile);
        } else {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
        }
        await tester.pumpAndSettle();
        expect(history.entries, isEmpty);
        expect(guard.busy, isFalse);
        release.complete();
        await tester.pump();
        if (interruption == 'background') {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        }
        expect(
          find.textContaining('Nuove corrispondenze registrate'),
          findsNothing,
        );
        await tester.pumpWidget(const SizedBox());
        await network.events.close();
      },
    );
  }

  testWidgets(
    'recognizes identical files only after the user starts the operation',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'google_web_client_id': '123-client.apps.googleusercontent.com',
      });
      final network = PreviewNetwork();
      final history = PreviewHistory();
      final guard = PreviewGuard();
      var requests = 0;
      http.Client client() => MockClient((request) async {
        expect(request.method, 'GET');
        requests++;
        if (request.url.path == '/drive/v3/files/drive') {
          return http.Response(
            '{"id":"drive","mimeType":"application/vnd.google-apps.folder","trashed":false}',
            200,
          );
        }
        if (request.url.path == '/drive/v3/files') {
          return http.Response(
            jsonEncode({
              'files': [
                {
                  'id': 'file-id',
                  'name': 'demo.txt',
                  'mimeType': 'text/plain',
                  'modifiedTime': '2025-01-01T00:00:00Z',
                  'size': '1',
                  'sha256Checksum': 'a' * 64,
                },
              ],
            }),
            200,
          );
        }
        throw StateError('unexpected request');
      });
      final services = PlatformServices(
        local: probe.TestFolders(),
        network: network,
        auth: PreviewAuth(),
        openHistory: () async => history,
        runGuard: guard,
        vault: PreviewVault(),
        displayAwake: probe.TestDisplay(),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: SyncPreviewPage(
            pair: const FolderPair(
              id: 'pair',
              localTreeUri: 'content://tree/local',
              driveFolderId: 'drive',
              driveAccountId: 'account',
              direction: SyncDirection.bidirectional,
            ),
            defaultNetwork: NetworkPolicy.wifiOnly,
            services: services,
            driveClientFactory: client,
          ),
        ),
      );
      network.events.add(NetworkKind.wifi);
      await tester.pump();
      await tester.ensureVisible(find.text('Accedi e calcola anteprima'));
      await tester.tap(find.text('Accedi e calcola anteprima'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Nessun file da trasferire o cartella vuota da creare.'),
        200,
      );
      expect(history.entries, isEmpty);
      expect(
        find.text('Nessun file da trasferire o cartella vuota da creare.'),
        findsOneWidget,
      );
      expect(find.text('File identici da registrare: 1'), findsOneWidget);
      await tester.ensureVisible(find.text('Altre azioni'));
      await tester.tap(find.text('Altre azioni'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Riconosci file già identici'),
        120,
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      await tester.tap(find.text('Riconosci file già identici'));
      await tester.pump();
      expect(history.entries, isEmpty);
      expect(guard.busy, isFalse);
      expect(
        find.text('Nessun file da trasferire o cartella vuota da creare.'),
        findsOneWidget,
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(
        tester
            .widget<TextButton>(
              find.widgetWithText(TextButton, 'Riconosci file già identici'),
            )
            .onPressed,
        isNotNull,
      );
      await tester.tap(find.text('Riconosci file già identici'));
      await tester.pumpAndSettle();
      expect(history.entries['demo.txt']!.local!.fingerprint, 'a' * 64);
      expect(history.entries['demo.txt']!.cloud!.fingerprint, 'a' * 64);
      expect(
        find.textContaining('Nuove corrispondenze registrate: 1'),
        findsOneWidget,
      );
      expect(
        find.text('Nessun file da trasferire o cartella vuota da creare.'),
        findsNothing,
      );
      expect(guard.busy, isFalse);
      expect(requests, greaterThan(0));
      await tester.pumpWidget(const SizedBox());
      await network.events.close();
    },
  );

  testWidgets('unsupported Google documents prevent all history recording', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'google_web_client_id': '123-client.apps.googleusercontent.com',
    });
    final network = PreviewNetwork();
    final history = PreviewHistory();
    final guard = PreviewGuard();
    http.Client client() => MockClient((request) async {
      expect(request.method, 'GET');
      if (request.url.path == '/drive/v3/files/drive') {
        return http.Response(
          '{"id":"drive","mimeType":"application/vnd.google-apps.folder","trashed":false}',
          200,
        );
      }
      if (request.url.path == '/drive/v3/files') {
        return http.Response(
          jsonEncode({
            'files': [
              {
                'id': 'file-id',
                'name': 'demo.txt',
                'mimeType': 'text/plain',
                'modifiedTime': '2025-01-01T00:00:00Z',
                'size': '1',
                'sha256Checksum': 'a' * 64,
              },
              {
                'id': 'doc-id',
                'name': 'documento',
                'mimeType': 'application/vnd.google-apps.document',
              },
            ],
          }),
          200,
        );
      }
      throw StateError('unexpected request');
    });
    final services = PlatformServices(
      local: probe.TestFolders(),
      network: network,
      auth: PreviewAuth(),
      openHistory: () async => history,
      runGuard: guard,
      vault: PreviewVault(),
      displayAwake: probe.TestDisplay(),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: SyncPreviewPage(
          pair: const FolderPair(
            id: 'pair',
            localTreeUri: 'content://tree/local',
            driveFolderId: 'drive',
            driveAccountId: 'account',
            direction: SyncDirection.bidirectional,
          ),
          defaultNetwork: NetworkPolicy.wifiOnly,
          services: services,
          driveClientFactory: client,
        ),
      ),
    );
    network.events.add(NetworkKind.wifi);
    await tester.pump();
    await tester.ensureVisible(find.text('Accedi e calcola anteprima'));
    await tester.tap(find.text('Accedi e calcola anteprima'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Altre azioni'));
    await tester.tap(find.text('Altre azioni'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Riconosci file già identici'),
      200,
    );
    expect(
      tester
          .widget<TextButton>(
            find.widgetWithText(TextButton, 'Riconosci file già identici'),
          )
          .onPressed,
      isNull,
    );
    expect(history.entries, isEmpty);
    expect(guard.busy, isFalse);
    expect(
      find.textContaining('elementi Google non supportati'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
    await network.events.close();
  });
}

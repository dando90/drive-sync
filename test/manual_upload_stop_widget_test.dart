import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:drivesync/config/manual_run_repository.dart';
import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/platform/platform_services.dart';
import 'package:drivesync/ports/drive_auth.dart';
import 'package:drivesync/ports/experimental_download.dart';
import 'package:drivesync/ports/secret_vault.dart';
import 'package:drivesync/sync/storage.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:drivesync/sync/sync_preview.dart';
import 'package:drivesync/sync/sync_preview_page.dart';
import 'package:drivesync/sync/upload_source.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'download_probe_widget_test.dart' as probe;
import 'recognize_matching_widget_test.dart' as preview;

class PausedFolders extends probe.TestFolders {
  final release = Completer<void>();
  final opened = <String>[];
  bool pauseOpen = true;

  @override
  Future<LocalSnapshot> scan(String treeUri) async => LocalSnapshot(
    files: [
      for (final name in ['a.txt', 'b.txt'])
        StoredFile(
          path: name,
          version: FileVersion(
            fingerprint: emptyHash,
            modifiedAt: DateTime.utc(2025),
          ),
        ),
    ],
  );

  @override
  Future<UploadSource> openSource(
    String treeUri,
    String path,
    FileVersion expected,
  ) async {
    opened.add(path);
    if (pauseOpen) await release.future;
    return EmptySource();
  }
}

class EmptySource implements UploadSource {
  @override
  int get length => 0;
  @override
  Future<Uint8List> read(int offset, int length) async => Uint8List(0);
}

class CountingDownloads extends Fake implements ExperimentalDownload {
  int calls = 0;
  void Function()? onRun;
  @override
  Future<void> run({
    required FolderPair pair,
    required String path,
    required PreviewDownload? preview,
    required DriveAuth auth,
    required http.Client client,
    required bool Function() permitted,
    void Function(int, int)? onProgress,
  }) async {
    onRun?.call();
    calls++;
  }
}

const emptyHash =
    'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';

class OneEmptyFile extends PausedFolders {
  bool includeLocal = true;
  final version = FileVersion(
    fingerprint: emptyHash,
    modifiedAt: DateTime.utc(2025),
  );
  @override
  Future<LocalSnapshot> scan(String treeUri) async => LocalSnapshot(
    files: includeLocal ? [StoredFile(path: 'a.txt', version: version)] : [],
  );
  @override
  Future<FileVersion> inspectRootFile(String treeUri, String name) async =>
      version;
}

class MemoryVault implements SecretVault {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => SharedPreferencesAsyncPlatform.instance = null);

  for (final (duringRequest, mixed) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    testWidgets(
      'stopping upload prevents the next file; request started: $duringRequest, mixed: $mixed',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final folders = PausedFolders();
        folders.pauseOpen = !duringRequest;
        final requestStarted = Completer<void>();
        final releaseResponse = Completer<http.Response>();
        final network = preview.PreviewNetwork();
        addTearDown(network.events.close);
        final history = preview.PreviewHistory();
        final downloads = CountingDownloads();
        final guard = preview.PreviewGuard();
        var requests = 0;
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
                local: folders,
                network: network,
                auth: preview.PreviewAuth(),
                openHistory: () async => history,
                runGuard: guard,
                vault: preview.PreviewVault(),
                displayAwake: probe.TestDisplay(),
                experimentalDownload: mixed ? downloads : null,
              ),
              driveClientFactory: () => MockClient((request) async {
                requests++;
                if (request.url.path == '/drive/v3/files/drive') {
                  if (duringRequest && folders.opened.isNotEmpty) {
                    requestStarted.complete();
                    return releaseResponse.future;
                  }
                  return http.Response(
                    '{"id":"drive","mimeType":"application/vnd.google-apps.folder","trashed":false}',
                    200,
                  );
                }
                if (request.url.path == '/drive/v3/files') {
                  return http.Response(
                    jsonEncode({
                      'files': mixed
                          ? [
                              {
                                'id': 'remote',
                                'name': 'remote.txt',
                                'mimeType': 'text/plain',
                                'modifiedTime': '2025-01-01T00:00:00Z',
                                'size': '1',
                                'sha256Checksum': 'b' * 64,
                              },
                            ]
                          : [],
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
        if (mixed) {
          expect(find.text('File da caricare: 2'), findsOneWidget);
          expect(find.text('File da scaricare: 1'), findsOneWidget);
        }
        final before = requests;
        if (!mixed) {
          await tester.ensureVisible(find.text('Altre azioni'));
          await tester.tap(find.text('Altre azioni'));
          await tester.pumpAndSettle();
        }
        final upload = find.text(
          mixed
              ? 'Sincronizza nuovi file per prova'
              : 'Carica tutti i file disponibili',
        );
        await tester.ensureVisible(upload);
        await tester.tap(upload);
        if (mixed) {
          await tester.pumpAndSettle();
          await tester.tap(find.text('Continua la prova'));
          await tester.pump(const Duration(milliseconds: 350));
        }
        for (
          var i = 0;
          i < 50 &&
              (folders.opened.isEmpty ||
                  (duringRequest && !requestStarted.isCompleted));
          i++
        ) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(folders.opened, ['a.txt']);
        await tester.drag(find.byType(ListView), const Offset(0, 900));
        await tester.pump();
        final stop = find.text('Interrompi trasferimento');
        await tester.ensureVisible(stop);
        await tester.tap(stop);
        await tester.pump();
        if (!duringRequest) {
          expect(find.text('Interruzione in corso…'), findsOneWidget);
        }
        if (!duringRequest) folders.release.complete();
        await tester.pumpAndSettle();
        expect(folders.opened, ['a.txt']);
        expect(requests, before + (duringRequest ? 1 : 0));
        expect(find.textContaining('Interruzione richiesta'), findsOneWidget);
        final summary = await ManualRunRepository().load('pair');
        expect(summary!.state, ManualRunState.interrupted);
        expect(summary.completed, 0);
        expect(downloads.calls, 0);
        if (duringRequest) {
          releaseResponse.complete(http.Response('{}', 200));
          await tester.pump();
        }
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
  for (final mode in ['both', 'upload', 'download', 'upload_direct']) {
    testWidgets('new file action transfers the eligible directions: $mode', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final folders = OneEmptyFile()
        ..pauseOpen = false
        ..includeLocal = mode != 'download';
      final network = preview.PreviewNetwork();
      addTearDown(network.events.close);
      final history = preview.PreviewHistory();
      final downloads = CountingDownloads();
      final requestsMade = <String>[];
      var uploaded = false;
      downloads.onRun = () {
        if (mode == 'both') {
          expect(uploaded, isTrue);
          expect(history.entries.containsKey('a.txt'), isTrue);
        }
      };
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
              local: folders,
              network: network,
              auth: preview.PreviewAuth(),
              openHistory: () async => history,
              runGuard: preview.PreviewGuard(),
              vault: MemoryVault(),
              displayAwake: probe.TestDisplay(),
              experimentalDownload: downloads,
            ),
            driveClientFactory: () => MockClient((request) async {
              final path = request.url.path;
              requestsMade.add('${request.method} $path');
              if (path == '/drive/v3/files/drive') {
                return http.Response(
                  '{"id":"drive","mimeType":"application/vnd.google-apps.folder","trashed":false}',
                  200,
                );
              }
              if (path == '/drive/v3/files/generateIds') {
                return http.Response('{"ids":["upload1"]}', 200);
              }
              if (path == '/upload/drive/v3/files' &&
                  request.method == 'POST') {
                return http.Response(
                  '',
                  200,
                  headers: {
                    'location': 'https://www.googleapis.com/upload/session/1',
                  },
                );
              }
              if (path == '/upload/session/1' && request.method == 'PUT') {
                uploaded = true;
                return http.Response('{"id":"upload1"}', 200);
              }
              if (path == '/drive/v3/files/upload1') {
                return http.Response(
                  jsonEncode({
                    'id': 'upload1',
                    'name': 'a.txt',
                    'mimeType': 'text/plain',
                    'parents': ['drive'],
                    'trashed': false,
                    'size': '0',
                    'modifiedTime': '2025-01-01T00:00:00Z',
                    'sha256Checksum': emptyHash,
                  }),
                  200,
                );
              }
              if (path == '/drive/v3/files') {
                final q = request.url.queryParameters['q'] ?? '';
                if (q.contains('name =')) {
                  return http.Response(
                    jsonEncode({
                      'files': uploaded
                          ? [
                              {
                                'id': 'upload1',
                                'name': 'a.txt',
                                'mimeType': 'text/plain',
                              },
                            ]
                          : [],
                    }),
                    200,
                  );
                }
                return http.Response(
                  jsonEncode({
                    'files': mode == 'upload' || mode == 'upload_direct'
                        ? []
                        : [
                            {
                              'id': 'remote',
                              'name': 'remote.txt',
                              'mimeType': 'text/plain',
                              'modifiedTime': '2025-01-01T00:00:00Z',
                              'size': '1',
                              'sha256Checksum': 'b' * 64,
                            },
                          ],
                  }),
                  200,
                );
              }
              throw StateError('unexpected request: $path');
            }),
          ),
        ),
      );
      network.events.add(NetworkKind.wifi);
      await tester.pump();
      await tester.tap(find.text('Accedi e calcola anteprima'));
      await tester.pumpAndSettle();
      if (mode == 'upload_direct') {
        await tester.ensureVisible(find.text('Altre azioni'));
        await tester.tap(find.text('Altre azioni'));
        await tester.pumpAndSettle();
      }
      final sync = find.text(
        mode == 'upload_direct'
            ? 'Carica tutti i file disponibili'
            : 'Sincronizza nuovi file per prova',
      );
      await tester.ensureVisible(sync);
      await tester.tap(sync);
      if (mode != 'upload_direct') {
        await tester.pumpAndSettle();
        await tester.tap(find.text('Continua la prova'));
      }
      final successText = mode == 'upload_direct'
          ? 'file caricati e verificati su Google Drive'
          : 'File di prova verificati';
      for (
        var i = 0;
        i < 100 && find.textContaining(successText).evaluate().isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
      }
      expect(
        find.textContaining(successText),
        findsOneWidget,
        reason: 'Requests: $requestsMade',
      );
      expect(
        downloads.calls,
        mode == 'upload' || mode == 'upload_direct' ? 0 : 1,
      );
      expect(uploaded, mode != 'download');
      await tester.pumpAndSettle();
      if (mode == 'upload_direct') {
        final message = tester.widget<Text>(find.textContaining(successText));
        expect(message.style?.color, isNull);
      } else {
        expect(
          find.textContaining(
            '${mode == 'download' ? 0 : 1} caricati e ${mode == 'upload' ? 0 : 1} scaricati',
          ),
          findsOneWidget,
        );
      }
      await tester.pumpWidget(const SizedBox());
    });
  }
}

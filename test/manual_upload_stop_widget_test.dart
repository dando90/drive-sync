import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:drivesync/config/manual_run_repository.dart';
import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/platform/platform_services.dart';
import 'package:drivesync/sync/storage.dart';
import 'package:drivesync/sync/sync_planner.dart';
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
            fingerprint: 'a' * 64,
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

void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => SharedPreferencesAsyncPlatform.instance = null);

  for (final duringRequest in [false, true]) {
    testWidgets(
      'stopping upload prevents the next file; request started: $duringRequest',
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
                  return http.Response(jsonEncode({'files': []}), 200);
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
        final before = requests;
        final upload = find.text('Carica tutti i file disponibili');
        await tester.ensureVisible(upload);
        await tester.tap(upload);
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
        if (duringRequest) {
          releaseResponse.complete(http.Response('{}', 200));
          await tester.pump();
        }
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}

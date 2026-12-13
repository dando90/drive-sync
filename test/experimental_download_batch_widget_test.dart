import 'dart:convert';

import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/config/manual_run_repository.dart';
import 'package:drivesync/platform/platform_services.dart';
import 'package:drivesync/ports/drive_auth.dart';
import 'package:drivesync/ports/experimental_download.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:drivesync/sync/sync_preview.dart';
import 'package:drivesync/sync/sync_preview_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'download_probe_widget_test.dart' as probe;
import 'recognize_matching_widget_test.dart' as preview;

class InterruptedDownloads extends Fake implements ExperimentalDownload {
  final paths = <String>[];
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
    expect(permitted(), isTrue);
    paths.add(path);
    if (paths.length == 2) throw StateError('interrupted');
  }
}

void main() {
  setUp(
    () => SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty(),
  );
  tearDown(() => SharedPreferencesAsyncPlatform.instance = null);
  testWidgets(
    'batch stops after an interrupted file and reports completed count',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final network = preview.PreviewNetwork();
      addTearDown(network.events.close);
      final downloads = InterruptedDownloads();
      final files = ['a.txt', 'b.txt', 'c.txt']
          .map(
            (name) => {
              'id': name.replaceAll('.', '_'),
              'name': name,
              'mimeType': 'text/plain',
              'modifiedTime': '2025-01-01T00:00:00Z',
              'size': '1',
              'sha256Checksum': 'a' * 64,
            },
          )
          .toList();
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
              local: probe.TestFolders()..empty = true,
              network: network,
              auth: preview.PreviewAuth(),
              openHistory: () async => preview.PreviewHistory(),
              runGuard: preview.PreviewGuard(),
              vault: preview.PreviewVault(),
              displayAwake: probe.TestDisplay(),
              experimentalDownload: downloads,
            ),
            driveClientFactory: () => MockClient((request) async {
              if (request.url.path == '/drive/v3/files/drive') {
                return http.Response(
                  '{"id":"drive","mimeType":"application/vnd.google-apps.folder","trashed":false}',
                  200,
                );
              }
              if (request.url.path == '/drive/v3/files') {
                return http.Response(jsonEncode({'files': files}), 200);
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
      final batch = find.text('Scarica tutti i file disponibili per prova');
      await tester.ensureVisible(batch);
      await tester.tap(batch);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continua la prova'));
      await tester.pumpAndSettle();
      expect(downloads.paths, ['a.txt', 'b.txt']);
      expect(find.textContaining('File completati: 1'), findsOneWidget);
      expect(find.textContaining('b.txt'), findsOneWidget);
      final summary = await ManualRunRepository().load('pair');
      expect(summary!.kind, ManualRunKind.downloadFiles);
      expect(summary.state, ManualRunState.interrupted);
      expect(summary.completed, 1);
      expect(summary.total, 3);
      await tester.pumpWidget(const SizedBox());
    },
  );
}

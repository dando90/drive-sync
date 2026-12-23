import 'dart:convert';

import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/platform/platform_services.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:drivesync/sync/sync_preview_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'download_probe_widget_test.dart' as probe;
import 'recognize_matching_widget_test.dart'
    show
        PreviewAuth,
        PreviewHistory,
        PreviewNetwork,
        PreviewGuard,
        PreviewVault;

void main() {
  testWidgets('explains a Drive deletion concurrent with a local edit', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final old = FileVersion(
      fingerprint: 'b' * 64,
      modifiedAt: DateTime.utc(2024),
    );
    final history = PreviewHistory()
      ..entries['demo.txt'] = PreviousVersions(local: old, cloud: old);
    final network = PreviewNetwork();
    addTearDown(network.events.close);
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
            local: probe.TestFolders(),
            network: network,
            auth: PreviewAuth(),
            openHistory: () async => history,
            runGuard: PreviewGuard(),
            vault: PreviewVault(),
            displayAwake: probe.TestDisplay(),
          ),
          driveClientFactory: () => MockClient((request) async {
            if (request.url.path == '/drive/v3/files/drive') {
              return http.Response(
                jsonEncode({
                  'id': 'drive',
                  'mimeType': 'application/vnd.google-apps.folder',
                  'trashed': false,
                }),
                200,
              );
            }
            if (request.url.path == '/drive/v3/files') {
              return http.Response('{"files":[]}', 200);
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
    await tester.ensureVisible(find.text('Dettagli dei file'));
    await tester.tap(find.text('Dettagli dei file'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Eliminato su Drive e modificato sul telefono'),
      findsOneWidget,
    );
    expect(find.text('Carica / riprendi'), findsNothing);
    expect(history.entries['demo.txt']!.local!.fingerprint, old.fingerprint);
  });
}

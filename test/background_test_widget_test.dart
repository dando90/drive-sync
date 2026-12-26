import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/platform/platform_services.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:drivesync/sync/sync_preview_page.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'download_probe_widget_test.dart'
    as probe
    show TestFolders, TestNetwork, TestAuth, TestGuard, TestVault, TestDisplay;

void main() {
  testWidgets(
    'background test requires confirmation and schedules only the chosen pair',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const channel = MethodChannel('it.drivesync/debug_job');
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return true;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final services = PlatformServices(
        local: probe.TestFolders(),
        network: probe.TestNetwork(),
        auth: probe.TestAuth(),
        openHistory: () async => throw StateError('unexpected'),
        runGuard: probe.TestGuard(),
        vault: probe.TestVault(),
        displayAwake: probe.TestDisplay(),
      );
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
            services: services,
          ),
        ),
      );
      await tester.tap(find.text('Strumenti di diagnostica'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Prova caricamento in background'));
      await tester.tap(find.text('Prova caricamento in background'));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      expect(find.textContaining('solo cartelle di prova'), findsOneWidget);
      await tester.tap(find.text('Avvia prova'));
      await tester.pumpAndSettle();
      expect(calls.single.method, 'schedule');
      expect(calls.single.arguments, 'pair');
      expect(find.textContaining('Prova affidata ad Android'), findsOneWidget);
      calls.clear();
      await tester.ensureVisible(find.text('Prova nuovi file in background'));
      await tester.tap(find.text('Prova nuovi file in background'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('un download incompleto può essere visibile'),
        findsOneWidget,
      );
      expect(calls, isEmpty);
      await tester.tap(find.text('Avvia prova'));
      await tester.pumpAndSettle();
      expect(calls.single.arguments, {
        'pairId': 'pair',
        'experimentalDownload': true,
      });
      calls.clear();
      await tester.ensureVisible(
        find.text('Prova nuovi file e cartelle vuote in background'),
      );
      await tester.tap(
        find.text('Prova nuovi file e cartelle vuote in background'),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('create su Drive le cartelle vuote'),
        findsOneWidget,
      );
      expect(calls, isEmpty);
      await tester.tap(find.text('Avvia prova'));
      await tester.pumpAndSettle();
      expect(calls.single.arguments, {
        'pairId': 'pair',
        'experimentalDownload': true,
        'experimentalEmptyDirectories': true,
      });
      debugDefaultTargetPlatformOverride = null;
    },
  );
}

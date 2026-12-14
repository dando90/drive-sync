import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/platform/platform_services.dart';
import 'package:drivesync/ports/download_recovery.dart';
import 'package:drivesync/sync/recover_published_download.dart';
import 'package:drivesync/sync/run_guard.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:drivesync/sync/sync_preview_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'download_probe_widget_test.dart' as probe;
import 'recognize_matching_widget_test.dart' as preview;

class PendingHistory extends preview.PreviewHistory
    implements DownloadRecoveryStore {
  final pending = <PendingDownload>[
    const PendingDownload(path: 'incompleto.txt', phase: 'created'),
    const PendingDownload(path: 'completo.txt', phase: 'published'),
    const PendingDownload(path: 'non-creato.txt', phase: 'prepared'),
    const PendingDownload(path: 'incerto.txt', phase: 'creating'),
  ];
  final pendingDirectories = <PendingLocalDirectory>[
    const PendingLocalDirectory(path: 'cartella-incerta', phase: 'creating'),
  ];
  @override
  Future<List<PendingDownload>> pendingDownloads(String pairId) async =>
      List.of(pending);

  @override
  Future<List<PendingLocalDirectory>> pendingLocalDirectories(
    String pairId,
  ) async => List.of(pendingDirectories);

  @override
  Future<void> resolvePendingDirectory({
    required String pairId,
    required String path,
    required String localRoot,
    required bool expectAbsent,
    required SyncRunGuard guard,
    required Future<String?> Function(String root, String path) inspect,
  }) async {
    expect(expectAbsent, isTrue);
    expect(await inspect(localRoot, path), isNull);
    pendingDirectories.removeWhere((item) => item.path == path);
  }

  @override
  Future<void> forgetUncertainDownload({
    required String pairId,
    required String path,
    required String localRoot,
    required SyncRunGuard guard,
    required Future<bool> Function(String root, String path) isAbsent,
  }) async {
    expect(await isAbsent(localRoot, path), isTrue);
    pending.removeWhere(
      (item) => item.path == path && item.phase == 'creating',
    );
  }

  @override
  Future<void> cancelPreparedDownload({
    required String pairId,
    required String path,
    required SyncRunGuard guard,
  }) async {
    expect(pairId, 'pair');
    expect(path, 'non-creato.txt');
    pending.removeWhere(
      (item) => item.path == path && item.phase == 'prepared',
    );
  }

  @override
  Future<void> recoverPublishedDownload({
    required String pairId,
    required String path,
    required SyncRunGuard guard,
    required String? Function() currentAccountId,
    required bool Function() permitted,
    required Future<RecoveredFile> Function(PublishedDownload) inspectLocal,
    required Future<RecoveredFile> Function(PublishedDownload) inspectRemote,
  }) async {
    expect(pairId, 'pair');
    expect(path, 'completo.txt');
    expect(currentAccountId(), 'account');
    expect(permitted(), isTrue);
    pending.removeWhere((item) => item.path == path);
  }
}

class AbsentFolders extends probe.TestFolders {
  @override
  Future<FileVersion?> inspectFileIfPresent(
    String treeUri,
    String path,
  ) async => null;
}

void main() {
  testWidgets(
    'pending downloads stop preview and published items can be recovered',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final network = preview.PreviewNetwork();
      addTearDown(network.events.close);
      final history = PendingHistory();
      var networkRequests = 0;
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
              local: AbsentFolders(),
              network: network,
              auth: preview.PreviewAuth(),
              openHistory: () async => history,
              runGuard: preview.PreviewGuard(),
              vault: preview.PreviewVault(),
              displayAwake: probe.TestDisplay(),
              inspectPublishedLocal: (_) async =>
                  throw StateError('unexpected'),
              inspectLocalDirectory: (_, __) async => null,
            ),
            driveClientFactory: () => MockClient((_) async {
              networkRequests++;
              throw StateError('unexpected request');
            }),
          ),
        ),
      );
      network.events.add(NetworkKind.wifi);
      await tester.pump();
      await tester.tap(find.text('Accedi e calcola anteprima'));
      await tester.pumpAndSettle();
      expect(find.textContaining('download interrotti'), findsOneWidget);
      expect(find.text('incompleto.txt'), findsOneWidget);
      expect(find.text('cartella-incerta'), findsOneWidget);
      final checkFolder = find.widgetWithText(TextButton, 'Controlla');
      await tester.ensureVisible(checkFolder);
      await tester.tap(checkFolder);
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          'Android non ha confermato la creazione di cartella-incerta',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Ho controllato'));
      await tester.pumpAndSettle();
      expect(find.text('cartella-incerta'), findsNothing);
      final forget = find.text('Controlla creazione incerta: incerto.txt');
      await tester.ensureVisible(forget);
      await tester.tap(forget);
      await tester.pumpAndSettle();
      expect(find.textContaining('Android non ha confermato'), findsOneWidget);
      await tester.tap(find.text('Ho controllato'));
      await tester.pumpAndSettle();
      expect(find.text('incerto.txt'), findsNothing);
      expect(find.text('completo.txt'), findsOneWidget);
      expect(find.text('Operazioni previste:'), findsNothing);
      expect(networkRequests, 0);
      final button = find.text('Verifica e recupera');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.text('completo.txt'), findsNothing);
      expect(find.text('incompleto.txt'), findsOneWidget);
      expect(
        find.textContaining('Download verificato e registrato'),
        findsOneWidget,
      );
      final cancel = find.text('Annulla download: non-creato.txt');
      await tester.ensureVisible(cancel);
      await tester.tap(cancel);
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          'nessun file sul telefono o su Drive sarà eliminato',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Annulla download'));
      await tester.pumpAndSettle();
      expect(find.text('non-creato.txt'), findsNothing);
      expect(find.text('incompleto.txt'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
}

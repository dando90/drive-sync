import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/platform/platform_services.dart';
import 'package:drivesync/ports/display_awake.dart';
import 'package:drivesync/ports/drive_auth.dart';
import 'package:drivesync/ports/local_folders.dart';
import 'package:drivesync/ports/network_events.dart';
import 'package:drivesync/ports/secret_vault.dart';
import 'package:drivesync/sync/run_guard.dart';
import 'package:drivesync/sync/storage.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:drivesync/sync/sync_preview_page.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class TestFolders extends Fake implements LocalFolders {
  bool available = true;
  bool empty = false;
  String? checkedPath;
  String? disposableTree;
  String? disposableIssue;
  @override
  Future<String?> pickFolder() async => 'content://test/dedicated';
  @override
  Future<({String name, bool passed, String? issue})> probeDisposableAppend(
    String treeUri,
  ) async {
    disposableTree = treeUri;
    return (
      name: 'drivesync-prova-test.bin',
      passed: disposableIssue == null,
      issue: disposableIssue,
    );
  }

  @override
  Future<LocalSnapshot> scan(String treeUri) async => LocalSnapshot(
    files: empty
        ? []
        : [
            StoredFile(
              path: 'demo.txt',
              version: FileVersion(
                fingerprint: 'a' * 64,
                modifiedAt: DateTime.utc(2025),
              ),
            ),
          ],
  );
  @override
  Future<bool> probeNonDestructiveAppendAccess(
    String treeUri,
    String path,
  ) async {
    checkedPath = path;
    return available;
  }
}

class TestNetwork extends Fake implements NetworkEvents {
  @override
  Stream<NetworkKind> watch() => const Stream.empty();
}

class TestDisplay extends Fake implements DisplayAwake {
  @override
  Future<void> setEnabled(bool enabled) async {}
}

class TestAuth extends Fake implements DriveAuth {}

class TestVault extends Fake implements SecretVault {}

class TestGuard extends Fake implements SyncRunGuard {}

void main() {
  testWidgets(
    'diagnostic probes the selected file without starting a transfer',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final folders = TestFolders();
      final services = PlatformServices(
        local: folders,
        network: TestNetwork(),
        auth: TestAuth(),
        openHistory: () async => throw StateError('unexpected history'),
        runGuard: TestGuard(),
        vault: TestVault(),
        displayAwake: TestDisplay(),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: SyncPreviewPage(
            pair: const FolderPair(
              id: 'pair',
              localTreeUri: 'content://tree/local',
              driveFolderId: 'drive',
              direction: SyncDirection.bidirectional,
            ),
            defaultNetwork: NetworkPolicy.wifiOnly,
            services: services,
          ),
        ),
      );
      await tester.tap(find.text('Strumenti di diagnostica'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Verifica compatibilità download'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Scegli un file di prova'), findsOneWidget);
      await tester.tap(find.text('demo.txt'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(folders.checkedPath, 'demo.txt');
      expect(
        find.textContaining('non garantisce ancora un download sicuro'),
        findsOneWidget,
      );
      folders.available = false;
      await tester.tap(find.text('Verifica compatibilità download'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('demo.txt'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.textContaining('Accesso in aggiunta non disponibile'),
        findsOneWidget,
      );
      folders.empty = true;
      folders.checkedPath = null;
      await tester.tap(find.text('Verifica compatibilità download'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.textContaining('Nessun file trovato nella cartella sul telefono'),
        findsOneWidget,
      );
      expect(folders.checkedPath, isNull);
      await tester.ensureVisible(
        find.text('Prova scrittura in cartella di test'),
      );
      await tester.tap(find.text('Prova scrittura in cartella di test'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Scegli una cartella vuota dedicata'),
        findsOneWidget,
      );
      await tester.tap(find.text('Annulla'));
      await tester.pumpAndSettle();
      expect(folders.disposableTree, isNull);
      await tester.tap(find.text('Prova scrittura in cartella di test'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Scegli cartella di prova'));
      await tester.pumpAndSettle();
      expect(folders.disposableTree, 'content://test/dedicated');
      expect(find.textContaining('drivesync-prova-test.bin'), findsOneWidget);
      expect(
        find.textContaining('Il download non è ancora abilitato'),
        findsOneWidget,
      );
      folders.disposableIssue = 'folder_not_empty';
      await tester.tap(find.text('Prova scrittura in cartella di test'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Scegli cartella di prova'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('La cartella scelta non è vuota'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
    },
  );
}

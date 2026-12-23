import 'package:drivesync/main.dart';
import 'package:drivesync/config/settings_repository.dart';
import 'package:drivesync/config/manual_run_repository.dart';
import 'package:drivesync/config/background_run_repository.dart';
import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:drivesync/sync/background_sync_runner.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'new_file_upload_test.dart' show MemoryGuard;

void main() {
  setUp(
    () => SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty(),
  );
  tearDown(() => SharedPreferencesAsyncPlatform.instance = null);

  testWidgets('refresh shows when Android still has a background test', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const channel = MethodChannel('it.drivesync/debug_job');
    var pending = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'pending');
          expect(call.arguments, 'pair');
          return pending;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    await SettingsRepository().save(
      const SyncSettings(
        defaultNetwork: NetworkPolicy.wifiOnly,
        pairs: [
          FolderPair(
            id: 'pair',
            localTreeUri: 'local',
            driveFolderId: 'drive',
            direction: SyncDirection.bidirectional,
          ),
        ],
      ),
    );
    await tester.pumpWidget(DriveSyncApp(runGuard: MemoryGuard()));
    await tester.pumpAndSettle();
    expect(find.textContaining('in attesa o in corso'), findsOneWidget);
    pending = false;
    await tester.tap(find.byTooltip('Aggiorna stato'));
    await tester.pumpAndSettle();
    expect(find.textContaining('in attesa o in corso'), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'refreshes background outcome on resume and removes it with the pair',
    (tester) async {
      await SettingsRepository().save(
        const SyncSettings(
          defaultNetwork: NetworkPolicy.wifiOnly,
          pairs: [
            FolderPair(
              id: 'pair',
              localTreeUri: 'content://tree/local',
              driveFolderId: 'drive',
              direction: SyncDirection.bidirectional,
            ),
          ],
        ),
      );
      final runs = BackgroundRunRepository();
      await runs.save(
        'pair',
        BackgroundRunSummary(startedAt: DateTime.utc(2025)),
      );
      await tester.pumpWidget(DriveSyncApp(runGuard: MemoryGuard()));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('esito non ancora disponibile'),
        findsOneWidget,
      );
      await runs.save(
        'pair',
        BackgroundRunSummary(
          startedAt: DateTime.utc(2025),
          finishedAt: DateTime.utc(2025),
          status: BackgroundRunStatus.incomplete,
        ),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('restano operazioni da eseguire'),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Rimuovi coppia'));
      await tester.pumpAndSettle();
      expect(await runs.load('pair'), isNull);
    },
  );

  test(
    'unfinished operation shows its last saved count without claiming success',
    () {
      final label = manualRunLabel(
        ManualRunSummary(
          kind: ManualRunKind.downloadFiles,
          state: ManualRunState.inProgress,
          startedAt: DateTime.utc(2025),
          total: 3,
          completed: 1,
        ),
      );
      expect(label, contains('ultimo conteggio salvato (1/3 file)'));
      expect(label, contains('Esito non ancora disponibile'));
    },
  );

  testWidgets('changing direction gives the pair a fresh baseline identity', (
    tester,
  ) async {
    final repository = SettingsRepository();
    await repository.save(
      const SyncSettings(
        defaultNetwork: NetworkPolicy.wifiOnly,
        pairs: [
          FolderPair(
            id: 'old-id',
            localTreeUri: 'content://tree/local',
            driveFolderId: 'drive-id',
            driveAccountId: 'account-id',
            direction: SyncDirection.bidirectional,
          ),
        ],
      ),
    );
    final runs = ManualRunRepository();
    await runs.save(
      'old-id',
      ManualRunSummary(
        kind: ManualRunKind.uploadFiles,
        state: ManualRunState.completed,
        startedAt: DateTime.utc(2025),
        finishedAt: DateTime.utc(2025),
        total: 1,
        completed: 1,
      ),
    );
    await tester.pumpWidget(DriveSyncApp(runGuard: MemoryGuard()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bidirezionale'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bidirezionale').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dal telefono a Drive').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Salva coppia'));
    await tester.tap(find.text('Salva coppia'));
    await tester.pumpAndSettle();
    final settings = await repository.load();
    expect(settings.pairs.single.direction, SyncDirection.localToCloud);
    expect(settings.pairs.single.id, isNot('old-id'));
    expect(await runs.load('old-id'), isNull);
  });

  testWidgets(
    'pair network override can be set and reset to the global policy',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = SettingsRepository();
      await repository.save(
        const SyncSettings(
          defaultNetwork: NetworkPolicy.wifiOnly,
          pairs: [
            FolderPair(
              id: 'pair',
              localTreeUri: 'local',
              driveFolderId: 'drive',
              driveAccountId: 'account',
              direction: SyncDirection.bidirectional,
              networkPolicy: NetworkPolicy.mobile,
            ),
          ],
        ),
      );
      await tester.pumpWidget(DriveSyncApp(runGuard: MemoryGuard()));
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          'Rete della coppia: Wi-Fi e dati mobili (senza roaming)',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Bidirezionale'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Wi-Fi e dati mobili (senza roaming)').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Usa impostazione generale').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Salva coppia'));
      await tester.tap(find.text('Salva coppia'));
      await tester.pumpAndSettle();
      final saved = (await repository.load()).pairs.single;
      expect(saved.id, 'pair');
      expect(saved.networkPolicy, isNull);
      expect(find.textContaining('Rete generale: Solo Wi-Fi'), findsOneWidget);
      await tester.tap(find.text('Bidirezionale'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Usa impostazione generale').last);
      await tester.pumpAndSettle();
      await tester.tap(
        find.text('Wi-Fi e dati mobili (anche in roaming)').last,
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Salva coppia'));
      await tester.tap(find.text('Salva coppia'));
      await tester.pumpAndSettle();
      final overridden = (await repository.load()).pairs.single;
      expect(overridden.id, 'pair');
      expect(overridden.networkPolicy, NetworkPolicy.roaming);
      expect(
        find.textContaining(
          'Rete della coppia: Wi-Fi e dati mobili (anche in roaming)',
        ),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'shows and refreshes the last manual operation, then removes it with the pair',
    (tester) async {
      await SettingsRepository().save(
        const SyncSettings(
          defaultNetwork: NetworkPolicy.wifiOnly,
          pairs: [
            FolderPair(
              id: 'pair',
              localTreeUri: 'content://tree/local',
              driveFolderId: 'drive',
              direction: SyncDirection.bidirectional,
            ),
          ],
        ),
      );
      final runs = ManualRunRepository();
      await runs.save(
        'pair',
        ManualRunSummary(
          kind: ManualRunKind.uploadFiles,
          state: ManualRunState.interrupted,
          startedAt: DateTime.utc(2025),
          finishedAt: DateTime.utc(2025),
          total: 3,
          completed: 1,
          issue: ManualRunIssue.other,
        ),
      );
      await tester.pumpWidget(DriveSyncApp(runGuard: MemoryGuard()));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Ultimo caricamento file: interrotto (1/3 file)'),
        findsOneWidget,
      );
      await runs.save(
        'pair',
        ManualRunSummary(
          kind: ManualRunKind.createDirectories,
          state: ManualRunState.completed,
          startedAt: DateTime.utc(2025),
          finishedAt: DateTime.utc(2025),
          total: 2,
          completed: 2,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          'Ultima creazione cartelle: completata (2/2 cartelle)',
        ),
        findsOneWidget,
      );
      await runs.save(
        'pair',
        ManualRunSummary(
          kind: ManualRunKind.downloadFiles,
          state: ManualRunState.interrupted,
          startedAt: DateTime.utc(2025),
          finishedAt: DateTime.utc(2025),
          total: 3,
          completed: 1,
          issue: ManualRunIssue.other,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          'Ultimo download sperimentale: interrotto (1/3 file)',
        ),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Rimuovi coppia'));
      await tester.pumpAndSettle();
      expect(await runs.load('pair'), isNull);
    },
  );
  testWidgets('mostra lo stato di sviluppo', (tester) async {
    await tester.pumpWidget(DriveSyncApp(runGuard: MemoryGuard()));
    await tester.pumpAndSettle();
    expect(find.textContaining('prova manuale'), findsOneWidget);
    expect(find.byType(MaterialApp), findsOneWidget);
    expect(find.text('Aggiungi coppia'), findsOneWidget);
  });
  testWidgets('does not remove a pair while synchronization holds the guard', (
    tester,
  ) async {
    final repository = SettingsRepository();
    await repository.save(
      const SyncSettings(
        defaultNetwork: NetworkPolicy.wifiOnly,
        pairs: [
          FolderPair(
            id: 'pair',
            localTreeUri: 'local',
            driveFolderId: 'drive',
            direction: SyncDirection.bidirectional,
          ),
        ],
      ),
    );
    final guard = MemoryGuard()..held = true;
    await tester.pumpWidget(DriveSyncApp(runGuard: guard));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Rimuovi coppia'));
    await tester.pumpAndSettle();
    expect(
      find.text('Sincronizzazione in corso: riprova dopo il termine.'),
      findsOneWidget,
    );
    expect((await repository.load()).pairs.single.id, 'pair');
  });
  testWidgets(
    'editing an existing pair preserves its identity and Drive label',
    (tester) async {
      final repository = SettingsRepository();
      await repository.save(
        const SyncSettings(
          defaultNetwork: NetworkPolicy.wifiOnly,
          pairs: [
            FolderPair(
              id: 'old-id',
              localTreeUri: 'content://tree/local',
              driveFolderId: 'drive-id',
              driveFolderLabel: 'Il mio Drive / Prova',
              driveAccountId: 'account-id',
              direction: SyncDirection.bidirectional,
            ),
          ],
        ),
      );
      await tester.pumpWidget(DriveSyncApp(runGuard: MemoryGuard()));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Bidirezionale'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Salva coppia'));
      await tester.tap(find.text('Salva coppia'));
      await tester.pumpAndSettle();
      final saved = (await repository.load()).pairs.single;
      expect(saved.id, 'old-id');
      expect(saved.driveFolderLabel, 'Il mio Drive / Prova');
    },
  );
  testWidgets('shows human-readable folders for existing and new pairs', (
    tester,
  ) async {
    final repository = SettingsRepository();
    await repository.save(
      const SyncSettings(
        defaultNetwork: NetworkPolicy.wifiOnly,
        pairs: [
          FolderPair(
            id: '1',
            localTreeUri:
                'content://com.android.externalstorage.documents/tree/primary%3ADownload%2FProva',
            driveFolderId: 'opaque-id',
            driveFolderLabel: 'Il mio Drive / Backup',
            direction: SyncDirection.bidirectional,
          ),
          FolderPair(
            id: '2',
            localTreeUri: 'content://unknown/tree/opaque',
            driveFolderId: 'old-id',
            direction: SyncDirection.localToCloud,
          ),
        ],
      ),
    );
    await tester.pumpWidget(DriveSyncApp(runGuard: MemoryGuard()));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Memoria interna / Download / Prova'),
      findsOneWidget,
    );
    expect(find.textContaining('Il mio Drive / Backup'), findsOneWidget);
    expect(find.textContaining('Nome non disponibile'), findsOneWidget);
    expect(find.textContaining('opaque-id'), findsNothing);
    expect(find.textContaining('content://'), findsNothing);
  });
}

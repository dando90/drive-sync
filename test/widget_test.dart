import 'package:drivesync/main.dart';
import 'package:drivesync/config/settings_repository.dart';
import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  setUp(
    () => SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty(),
  );
  tearDown(() => SharedPreferencesAsyncPlatform.instance = null);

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
    await tester.pumpWidget(const DriveSyncApp());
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
  });
  testWidgets('mostra lo stato di sviluppo', (tester) async {
    await tester.pumpWidget(const DriveSyncApp());
    await tester.pumpAndSettle();
    expect(find.textContaining('non è ancora disponibile'), findsOneWidget);
    expect(find.byType(MaterialApp), findsOneWidget);
    expect(find.text('Aggiungi coppia'), findsOneWidget);
  });
}

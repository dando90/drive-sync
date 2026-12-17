import 'package:drivesync/config/settings_repository.dart';
import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'new_file_upload_test.dart' show MemoryGuard;

class FailingSettingsRepository extends SettingsRepository {
  @override
  Future<SyncSettings> load() async => throw StateError('read failed');
}

void main() {
  setUp(
    () => SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty(),
  );
  tearDown(() => SharedPreferencesAsyncPlatform.instance = null);
  const initial = SyncSettings(
    defaultNetwork: NetworkPolicy.wifiOnly,
    pairs: [],
  );
  const changed = SyncSettings(defaultNetwork: NetworkPolicy.mobile, pairs: []);
  const other = SyncSettings(defaultNetwork: NetworkPolicy.roaming, pairs: []);

  test('saves under the shared lease and releases it', () async {
    final guard = MemoryGuard();
    final repository = SettingsRepository();
    final safe = GuardedSettingsRepository(
      repository: repository,
      guard: guard,
    );
    expect(
      await safe.saveIfUnchanged(expected: initial, updated: changed),
      SettingsSaveResult.saved,
    );
    expect((await repository.load()).defaultNetwork, NetworkPolicy.mobile);
    expect(guard.held, isFalse);
  });

  test('refuses a concurrent run without modifying settings', () async {
    final guard = MemoryGuard()..held = true;
    final repository = SettingsRepository();
    final safe = GuardedSettingsRepository(
      repository: repository,
      guard: guard,
    );
    expect(
      await safe.saveIfUnchanged(expected: initial, updated: changed),
      SettingsSaveResult.busy,
    );
    expect((await repository.load()).defaultNetwork, NetworkPolicy.wifiOnly);
    expect(guard.held, isTrue);
  });

  test(
    'refuses stale settings rather than overwriting another change',
    () async {
      final guard = MemoryGuard();
      final repository = SettingsRepository();
      await repository.save(other);
      final safe = GuardedSettingsRepository(
        repository: repository,
        guard: guard,
      );
      expect(
        await safe.saveIfUnchanged(expected: initial, updated: changed),
        SettingsSaveResult.changed,
      );
      expect((await repository.load()).defaultNetwork, NetworkPolicy.roaming);
      expect(guard.held, isFalse);
    },
  );

  test('releases the lease after a settings read error', () async {
    final guard = MemoryGuard();
    final safe = GuardedSettingsRepository(
      repository: FailingSettingsRepository(),
      guard: guard,
    );
    await expectLater(
      safe.saveIfUnchanged(expected: initial, updated: changed),
      throwsStateError,
    );
    expect(guard.held, isFalse);
  });
}

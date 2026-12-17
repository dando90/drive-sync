import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../sync/sync_planner.dart';
import '../sync/run_guard.dart';
import 'sync_settings.dart';

/// Configurations contain no OAuth tokens. Use the async API to avoid stale
/// in-process caches when a future background worker reads the same settings.
class SettingsRepository {
  SettingsRepository({SharedPreferencesAsync? preferences})
    : _preferences = preferences ?? SharedPreferencesAsync();
  static const _key = 'drivesync.settings.v1';
  final SharedPreferencesAsync _preferences;

  Future<SyncSettings> load() async {
    final value = await _preferences.getString(_key);
    if (value == null) {
      return const SyncSettings(
        defaultNetwork: NetworkPolicy.wifiOnly,
        pairs: [],
      );
    }
    final decoded = jsonDecode(value);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Configurazione non valida');
    }
    return SyncSettings.fromJson(decoded);
  }

  Future<void> save(SyncSettings settings) =>
      _preferences.setString(_key, jsonEncode(settings.toJson()));
}

enum SettingsSaveResult { saved, busy, changed }

/// Cooperating foreground and background operations use the same global lease.
/// The comparison prevents overwriting settings read before another writer.
class GuardedSettingsRepository {
  GuardedSettingsRepository({required this.repository, required this.guard});
  final SettingsRepository repository;
  final SyncRunGuard guard;

  Future<SettingsSaveResult> saveIfUnchanged({
    required SyncSettings expected,
    required SyncSettings updated,
  }) async {
    final lease = await guard.tryAcquire('__settings__');
    if (lease == null) return SettingsSaveResult.busy;
    try {
      final current = await repository.load();
      if (jsonEncode(current.toJson()) != jsonEncode(expected.toJson())) {
        return SettingsSaveResult.changed;
      }
      await repository.save(updated);
      return SettingsSaveResult.saved;
    } finally {
      await lease.release();
    }
  }
}

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../sync/sync_planner.dart';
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
      return const SyncSettings(defaultNetwork: NetworkPolicy.wifiOnly, pairs: []);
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

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'storage.dart';
import 'sync_planner.dart';

/// Durable baseline. Malformed data is rejected instead of treating it as an
/// empty initial snapshot, which could otherwise hide an unsafe deletion.
class PreferencesSyncHistory implements SyncHistory {
  PreferencesSyncHistory({SharedPreferencesAsync? preferences})
      : _preferences = preferences ?? SharedPreferencesAsync();
  final SharedPreferencesAsync _preferences;
  String _key(String pairId) => 'drivesync.history.${base64Url.encode(utf8.encode(pairId))}';

  Map<String, Object>? _versionToJson(FileVersion? value) => value == null
      ? null
      : {'fingerprint': value.fingerprint, 'modifiedAt': value.modifiedAt.toUtc().toIso8601String()};

  FileVersion? _versionFromJson(Object? raw) {
    if (raw == null) return null;
    if (raw is! Map<String, dynamic> || raw['fingerprint'] is! String || raw['modifiedAt'] is! String) {
      throw const FormatException('Storico file non valido');
    }
    return FileVersion(fingerprint: raw['fingerprint'] as String, modifiedAt: DateTime.parse(raw['modifiedAt'] as String));
  }

  @override
  Future<Map<String, PreviousVersions>> load(String pairId) async {
    final stored = await _preferences.getString(_key(pairId));
    if (stored == null) return {};
    final decoded = jsonDecode(stored);
    if (decoded is! Map<String, dynamic> || decoded['version'] != 1 || decoded['files'] is! Map<String, dynamic>) {
      throw const FormatException('Storico sincronizzazione non valido');
    }
    final result = <String, PreviousVersions>{};
    for (final entry in (decoded['files'] as Map<String, dynamic>).entries) {
      final value = entry.value;
      if (value is! Map<String, dynamic> || !value.containsKey('local') || !value.containsKey('cloud')) {
        throw const FormatException('Voce storico non valida');
      }
      result[entry.key] = PreviousVersions(local: _versionFromJson(value['local']), cloud: _versionFromJson(value['cloud']));
    }
    return result;
  }

  @override
  Future<void> save(String pairId, Map<String, PreviousVersions> versions) => _preferences.setString(
        _key(pairId),
        jsonEncode({
          'version': 1,
          'files': versions.map((path, item) => MapEntry(path, {'local': _versionToJson(item.local), 'cloud': _versionToJson(item.cloud)})),
        }),
      );
}

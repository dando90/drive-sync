import 'package:drivesync/sync/preferences_sync_history.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  setUp(() => SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty());
  tearDown(() => SharedPreferencesAsyncPlatform.instance = null);
  test('stores independent baselines and preserves versions', () async {
    final store = PreferencesSyncHistory();
    final version = FileVersion(fingerprint: 'sha256:123', modifiedAt: DateTime.utc(2025));
    await store.save('pair/1', {'folder/file': PreviousVersions(local: version)});
    expect((await store.load('pair/1'))['folder/file']!.local!.fingerprint, 'sha256:123');
    expect(await store.load('pair/2'), isEmpty);
  });
  test('rejects corrupt history instead of silently resetting the baseline', () async {
    await SharedPreferencesAsync().setString('drivesync.history.cGFpcg==', '{"version":1,"files":{"a":{}}}');
    await expectLater(PreferencesSyncHistory().load('pair'), throwsFormatException);
  });
}

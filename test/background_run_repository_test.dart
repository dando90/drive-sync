import 'dart:convert';

import 'package:drivesync/config/background_run_repository.dart';
import 'package:drivesync/sync/background_sync_runner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(
    () => SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty(),
  );
  tearDown(() => SharedPreferencesAsyncPlatform.instance = null);

  test('persists sanitized status per pair and removes it', () async {
    final repository = BackgroundRunRepository();
    await repository.save(
      'private-pair',
      BackgroundRunSummary(
        startedAt: DateTime.utc(2025),
        finishedAt: DateTime.utc(2025, 1, 2),
        status: BackgroundRunStatus.incomplete,
      ),
    );
    final summary = (await BackgroundRunRepository().load('private-pair'))!;
    expect(summary.status, BackgroundRunStatus.incomplete);
    expect(summary.finishedAt, DateTime.utc(2025, 1, 2));
    expect(await repository.load('another-pair'), isNull);
    expect(
      (await SharedPreferencesAsync().getKeys()).single,
      isNot(contains('private-pair')),
    );
    await repository.delete('private-pair');
    expect(await repository.load('private-pair'), isNull);
  });

  test(
    'unfinished and corrupt records never become successful outcomes',
    () async {
      final repository = BackgroundRunRepository();
      await repository.save(
        'pair',
        BackgroundRunSummary(startedAt: DateTime.utc(2025)),
      );
      final summary = (await repository.load('pair'))!;
      expect(summary.status, isNull);
      expect(summary.finishedAt, isNull);
      final key = (await SharedPreferencesAsync().getKeys()).single;
      await SharedPreferencesAsync().setString(
        key,
        jsonEncode({
          'version': 1,
          'started': 0,
          'finished': 1,
          'status': 'bogus',
        }),
      );
      await expectLater(repository.load('pair'), throwsFormatException);
      expect(
        () => repository.save(
          'pair',
          BackgroundRunSummary(
            startedAt: DateTime.utc(2025),
            status: BackgroundRunStatus.completed,
          ),
        ),
        throwsFormatException,
      );
    },
  );
}

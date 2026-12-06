import 'dart:convert';

import 'package:drivesync/config/manual_run_repository.dart';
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

  test('persists display-only outcomes separately for each pair', () async {
    final repository = ManualRunRepository();
    final events = <String>[];
    final subscription = ManualRunRepository.changes.listen(events.add);
    try {
      final result = ManualRunSummary(
        kind: ManualRunKind.uploadFiles,
        state: ManualRunState.completed,
        startedAt: DateTime.utc(2025),
        finishedAt: DateTime.utc(2025, 1, 1, 0, 1),
        total: 3,
        completed: 3,
        cleanupPending: true,
      );
      await repository.save('pair-private-id', result);
      final restored = (await ManualRunRepository().load('pair-private-id'))!;
      expect(restored.state, ManualRunState.completed);
      expect(restored.completed, 3);
      expect(restored.cleanupPending, isTrue);
      expect(await repository.load('another-pair'), isNull);
      final keys = await SharedPreferencesAsync().getKeys();
      expect(keys.single, isNot(contains('pair-private-id')));
      expect(events, ['pair-private-id']);
      await repository.delete('pair-private-id');
      expect(await repository.load('pair-private-id'), isNull);
    } finally {
      await subscription.cancel();
    }
  });

  test(
    'an unfinished operation remains explicitly uncertain after reopening',
    () async {
      final repository = ManualRunRepository();
      await repository.save(
        'pair',
        ManualRunSummary(
          kind: ManualRunKind.createDirectories,
          state: ManualRunState.inProgress,
          startedAt: DateTime.utc(2025),
          total: 2,
          completed: 0,
        ),
      );
      final restored = (await ManualRunRepository().load('pair'))!;
      expect(restored.state, ManualRunState.inProgress);
      expect(restored.finishedAt, isNull);
      expect(restored.issue, isNull);
    },
  );

  test(
    'invalid and corrupt records are rejected, without becoming success',
    () async {
      final repository = ManualRunRepository();
      final invalid = ManualRunSummary(
        kind: ManualRunKind.uploadFiles,
        state: ManualRunState.completed,
        startedAt: DateTime.utc(2025),
        finishedAt: DateTime.utc(2025),
        total: 2,
        completed: 1,
      );
      await expectLater(
        repository.save('pair', invalid),
        throwsFormatException,
      );
      final key = (await SharedPreferencesAsync().getKeys()).firstOrNull;
      expect(key, isNull);
      await repository.save(
        'pair',
        ManualRunSummary(
          kind: ManualRunKind.uploadFiles,
          state: ManualRunState.interrupted,
          startedAt: DateTime.utc(2025),
          finishedAt: DateTime.utc(2025),
          total: 2,
          completed: 1,
          issue: ManualRunIssue.other,
        ),
      );
      final storedKey = (await SharedPreferencesAsync().getKeys()).single;
      await SharedPreferencesAsync().setString(
        storedKey,
        jsonEncode({'version': 1, 'state': 'unknown'}),
      );
      await expectLater(repository.load('pair'), throwsFormatException);
    },
  );
}

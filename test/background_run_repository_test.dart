import 'dart:convert';
import 'dart:async';

import 'package:drivesync/config/background_run_repository.dart';
import 'package:drivesync/config/background_run_recorder.dart';
import 'package:drivesync/main.dart' show backgroundRunLabel;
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

  test('progress writes cannot overwrite the final outcome', () async {
    final block = Completer<void>();
    final values = <BackgroundRunSummary>[];
    final recorder = BackgroundRunRecorder(
      startedAt: DateTime.utc(2025),
      save: (summary) async {
        values.add(summary);
        if (values.length == 1) await block.future;
      },
    );
    final started = recorder.start();
    recorder.progress(0, 3);
    recorder.progress(1, 3);
    recorder.progress(3, 3);
    final finished = recorder.finish(BackgroundRunStatus.completed);
    recorder.progress(0, 4);
    block.complete();
    await started;
    await finished;
    expect(values.last.status, BackgroundRunStatus.completed);
    expect(values.last.completedUploads, 3);
    expect(values.last.totalUploads, 3);
    expect(values.last.countsTransfers, isTrue);
  });

  test('status storage failure does not break the run recorder', () async {
    final recorder = BackgroundRunRecorder(
      startedAt: DateTime.utc(2025),
      save: (_) async => throw StateError('unavailable'),
    );
    await recorder.start();
    recorder.progress(0, 1);
    await recorder.finish(BackgroundRunStatus.failed);
  });

  test('saved counts are presented as saved rather than live', () {
    final label = backgroundRunLabel(
      BackgroundRunSummary(
        startedAt: DateTime.utc(2025),
        completedUploads: 1,
        totalUploads: 3,
      ),
    );
    expect(label, contains('esito non ancora disponibile'));
    expect(label, contains('Ultimo conteggio salvato: 1/3 file'));
    expect(label, contains('file caricati'));
    final transfers = BackgroundRunSummary.fromJson({
      'version': 1,
      'started': 0,
      'completedUploads': 1,
      'totalUploads': 3,
      'countsTransfers': true,
    });
    expect(backgroundRunLabel(transfers), contains('1/3 file trasferiti'));
    final legacy = BackgroundRunSummary.fromJson({
      'version': 1,
      'started': 0,
      'completedUploads': 1,
      'totalUploads': 3,
    });
    expect(backgroundRunLabel(legacy), contains('1/3 file caricati'));
  });

  test('persists sanitized status per pair and removes it', () async {
    final repository = BackgroundRunRepository();
    await repository.save(
      'private-pair',
      BackgroundRunSummary(
        startedAt: DateTime.utc(2025),
        finishedAt: DateTime.utc(2025, 1, 2),
        status: BackgroundRunStatus.incomplete,
        completedUploads: 2,
        totalUploads: 3,
      ),
    );
    final summary = (await BackgroundRunRepository().load('private-pair'))!;
    expect(summary.status, BackgroundRunStatus.incomplete);
    expect(summary.finishedAt, DateTime.utc(2025, 1, 2));
    expect(summary.completedUploads, 2);
    expect(summary.totalUploads, 3);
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
      expect(
        () => repository.save(
          'pair',
          BackgroundRunSummary(
            startedAt: DateTime.utc(2025),
            completedUploads: 4,
            totalUploads: 3,
          ),
        ),
        throwsFormatException,
      );
    },
  );
}

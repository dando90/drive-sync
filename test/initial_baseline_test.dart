import 'dart:typed_data';

import 'package:drivesync/sync/initial_baseline.dart';
import 'package:drivesync/sync/run_guard.dart';
import 'package:drivesync/sync/storage.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';

class Store implements SnapshotFileStore {
  List<StoredFile> files = [];
  List<String> directories = [];
  int scans = 0;
  void Function(int)? onScan;
  @override
  Future<LocalSnapshot> scanSnapshot() async =>
      LocalSnapshot(files: await scan(), directories: List.of(directories));
  @override
  Future<List<StoredFile>> scan() async {
    onScan?.call(++scans);
    return List.of(files);
  }

  @override
  Stream<Uint8List> read(String path) => throw UnimplementedError();
  @override
  Future<void> write(String path, Stream<Uint8List> bytes) =>
      throw UnimplementedError();
  @override
  Future<void> delete(String path) => throw UnimplementedError();
}

class History implements SyncHistory {
  Map<String, PreviousVersions> entries = {};
  int saves = 0;
  @override
  Future<Map<String, PreviousVersions>> load(String pairId) async =>
      Map.of(entries);
  @override
  Future<void> save(
    String pairId,
    Map<String, PreviousVersions> versions,
  ) async {
    saves++;
    entries = Map.of(versions);
  }
}

class Guard implements SyncRunGuard {
  bool busy = false;
  @override
  Future<SyncRunLease?> tryAcquire(String pairId) async {
    if (busy) return null;
    busy = true;
    return Lease(this);
  }
}

class Lease implements SyncRunLease {
  Lease(this.guard);
  final Guard guard;
  @override
  Future<void> release() async => guard.busy = false;
}

void main() {
  final old = FileVersion(fingerprint: 'same', modifiedAt: DateTime.utc(2025));
  StoredFile file(String path, FileVersion version) =>
      StoredFile(path: path, version: version);
  late Store local;
  late Store cloud;
  late History history;
  late Guard guard;
  late InitialBaseline baseline;
  setUp(() {
    local = Store();
    cloud = Store();
    history = History();
    guard = Guard();
    baseline = InitialBaseline(
      local: local,
      cloud: cloud,
      history: history,
      guard: guard,
    );
  });
  Future<List<String>> run([bool Function()? allowed]) => baseline
      .recordMatches(pairId: 'pair', networkPermitted: allowed ?? () => true);

  test(
    'records only matching untracked files and keeps existing history',
    () async {
      final different = FileVersion(
        fingerprint: 'different',
        modifiedAt: DateTime.utc(2025),
      );
      local.files = [
        file('nested/a', old),
        file('b', old),
        file('tracked', old),
      ];
      cloud.files = [
        file('nested/a', old),
        file('b', different),
        file('tracked', old),
      ];
      history.entries['tracked'] = PreviousVersions(
        local: different,
        cloud: different,
      );
      expect(await run(), ['nested/a']);
      expect(history.entries['nested/a']!.local!.fingerprint, 'same');
      expect(history.entries['tracked']!.local!.fingerprint, 'different');
      expect(history.entries.containsKey('b'), isFalse);
      expect(guard.busy, isFalse);
    },
  );
  test('does not record a file changed between scans', () async {
    local.files = [file('a', old)];
    cloud.files = [file('a', old)];
    local.onScan = (count) {
      if (count == 2) {
        local.files = [
          file(
            'a',
            FileVersion(fingerprint: 'same', modifiedAt: DateTime.utc(2026)),
          ),
        ];
      }
    };
    expect(await run(), isEmpty);
    expect(history.saves, 0);
  });
  test('failed or incomplete scan never saves a baseline', () async {
    local.files = [file('a', old)];
    cloud.onScan = (_) => throw StateError('scan failed');
    await expectLater(run(), throwsStateError);
    expect(history.saves, 0);
    expect(guard.busy, isFalse);
  });
  test('network interruption never saves a baseline', () async {
    var allowed = true;
    local.files = [file('a', old)];
    cloud.files = [file('a', old)];
    cloud.onScan = (count) {
      if (count == 2) allowed = false;
    };
    await expectLater(run(() => allowed), throwsStateError);
    expect(history.saves, 0);
    expect(guard.busy, isFalse);
  });
  test('rejects duplicate scan paths and a held guard', () async {
    local.files = [file('a', old), file('a', old)];
    await expectLater(run(), throwsFormatException);
    expect(history.saves, 0);
    guard.busy = true;
    await expectLater(run(), throwsStateError);
  });
  test(
    'never records history from an inventory with a file-directory collision',
    () async {
      local.files = [file('a', old)];
      cloud.files = [file('a', old)];
      cloud.directories = ['a'];
      await expectLater(run(), throwsStateError);
      expect(history.saves, 0);
      expect(guard.busy, isFalse);
    },
  );
  test('rejects a file that is also an ancestor directory', () async {
    local.files = [file('a', old), file('a/b', old)];
    cloud.files = [file('a', old), file('a/b', old)];
    await expectLater(run(), throwsStateError);
    expect(history.saves, 0);
  });
  test('missing fingerprint prevents recording any initial history', () async {
    final missing = FileVersion(
      fingerprint: '',
      modifiedAt: DateTime.utc(2025),
    );
    local.files = [file('valid', old), file('missing', missing)];
    cloud.files = [file('valid', old), file('missing', missing)];
    await expectLater(run(), throwsStateError);
    expect(history.saves, 0);
    expect(history.entries, isEmpty);
  });
}

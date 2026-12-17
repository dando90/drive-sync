import 'dart:convert';
import 'dart:typed_data';

import 'package:drivesync/sync/storage.dart';
import 'package:drivesync/sync/sync_engine.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';

class MemoryStore implements ConditionalFileStore {
  final Map<String, String> files = {};
  final Map<String, DateTime> modified = {};
  final Set<String> directories = {};
  int scans = 0;
  void Function(int)? onScan;
  bool failWrite = false;
  void Function()? afterWrite;
  void Function()? afterDelete;
  void Function()? beforeConditionalWrite;
  void Function()? beforeConditionalDelete;

  bool _matches(String path, FileVersion? expected) {
    final actual = files[path];
    if (expected == null) return actual == null;
    return actual == expected.fingerprint &&
        (modified[path] ?? DateTime.utc(2024)).isAtSameMomentAs(
          expected.modifiedAt,
        );
  }

  @override
  Stream<Uint8List> readIfUnchanged(String path, FileVersion expected) async* {
    if (!_matches(path, expected)) throw StateError('Sorgente cambiata');
    yield Uint8List.fromList(utf8.encode(files[path]!));
  }

  @override
  Future<void> writeIfUnchanged(
    String path,
    FileVersion? expected,
    Stream<Uint8List> bytes,
  ) async {
    if (failWrite) throw StateError('injected failure');
    final chunks = await bytes.toList();
    beforeConditionalWrite?.call();
    if (!_matches(path, expected)) throw StateError('Destinazione cambiata');
    files[path] = utf8.decode(chunks.expand((chunk) => chunk).toList());
    afterWrite?.call();
  }

  @override
  Future<void> deleteIfUnchanged(String path, FileVersion expected) async {
    beforeConditionalDelete?.call();
    if (!_matches(path, expected)) throw StateError('Destinazione cambiata');
    files.remove(path);
    afterDelete?.call();
  }

  @override
  Future<LocalSnapshot> scanSnapshot() async =>
      LocalSnapshot(files: await scan(), directories: directories.toList());

  @override
  Future<List<StoredFile>> scan() async {
    scans++;
    onScan?.call(scans);
    return files.entries
        .map(
          (entry) => StoredFile(
            path: entry.key,
            version: FileVersion(
              fingerprint: entry.value,
              modifiedAt: modified[entry.key] ?? DateTime.utc(2024),
            ),
          ),
        )
        .toList();
  }

  @override
  Stream<Uint8List> read(String path) async* {
    yield Uint8List.fromList(utf8.encode(files[path]!));
  }

  @override
  Future<void> write(String path, Stream<Uint8List> bytes) async {
    if (failWrite) throw StateError('injected failure');
    final chunks = await bytes.toList();
    files[path] = utf8.decode(chunks.expand((chunk) => chunk).toList());
    afterWrite?.call();
  }

  @override
  Future<void> delete(String path) async {
    files.remove(path);
    afterDelete?.call();
  }
}

class MemoryHistory implements SyncHistory {
  final Map<String, Map<String, PreviousVersions>> histories = {};
  int saves = 0;
  @override
  Future<Map<String, PreviousVersions>> load(String pairId) async =>
      histories[pairId] ?? {};
  @override
  Future<void> save(
    String pairId,
    Map<String, PreviousVersions> versions,
  ) async {
    saves++;
    histories[pairId] = Map.of(versions);
  }
}

void main() {
  late MemoryStore local;
  late MemoryStore cloud;
  late MemoryHistory history;
  late SyncEngine engine;
  setUp(() {
    local = MemoryStore();
    cloud = MemoryStore();
    history = MemoryHistory();
    engine = SyncEngine(local: local, cloud: cloud, history: history);
  });

  test(
    'unchanged tracked files need only one scan per side and no history writes',
    () async {
      for (var i = 0; i < 50; i++) {
        local.files['file$i'] = 'content$i';
        cloud.files['file$i'] = 'content$i';
      }
      await engine.run(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      );
      local.scans = 0;
      cloud.scans = 0;
      history.saves = 0;
      final actions = <SyncAction>[];
      final report = await engine.run(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
        onProgress: (_, action) => actions.add(action),
      );
      expect(report.completed, 0);
      expect(report.conflicts, isEmpty);
      expect(actions, everyElement(SyncAction.none));
      expect(actions, hasLength(50));
      expect(local.scans, 1);
      expect(cloud.scans, 1);
      expect(history.saves, 0);
      local.files['file0'] = 'changed';
      final next = await engine.run(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      );
      expect(next.completed, 1);
      expect(cloud.files['file0'], 'changed');
    },
  );

  test(
    'does not overwrite a content edit with a newer timestamp-only change',
    () async {
      local.files['a'] = 'original';
      cloud.files['a'] = 'original';
      await engine.run(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      );
      local.modified['a'] = DateTime.utc(2026);
      cloud.files['a'] = 'edited';
      cloud.modified['a'] = DateTime.utc(2025);
      final report = await engine.run(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      );
      expect(report.conflicts, contains('a'));
      expect(local.files['a'], 'original');
      expect(cloud.files['a'], 'edited');
      expect(history.histories['1']!['a']!.cloud!.fingerprint, 'original');
    },
  );

  test(
    'a timestamp-only change prevents a concurrent propagated deletion',
    () async {
      local.files['a'] = 'original';
      cloud.files['a'] = 'original';
      await engine.run(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      );
      local.files.remove('a');
      cloud.modified['a'] = DateTime.utc(2025);
      final report = await engine.run(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      );
      expect(report.conflicts, contains('a'));
      expect(cloud.files['a'], 'original');
      expect(
        history.histories['1']!['a']!.cloud!.modifiedAt,
        DateTime.utc(2024),
      );
    },
  );

  test(
    'one-sided history never deletes an independently present file',
    () async {
      final old = FileVersion(
        fingerprint: 'original',
        modifiedAt: DateTime.utc(2024),
      );
      history.histories['1'] = {'a': PreviousVersions(local: old)};
      cloud.files['a'] = 'original';
      final report = await engine.run(
        pairId: '1',
        direction: SyncDirection.localToCloud,
        networkPermitted: () => true,
      );
      expect(report.completed, 0);
      expect(cloud.files['a'], 'original');
      expect(local.files, isEmpty);
    },
  );

  test(
    'ignored destination-only files need no per-file scans or history writes',
    () async {
      for (var i = 0; i < 50; i++) {
        cloud.files['file$i'] = 'content$i';
      }
      final report = await engine.run(
        pairId: '1',
        direction: SyncDirection.localToCloud,
        networkPermitted: () => true,
      );
      expect(report.completed, 0);
      expect(report.conflicts, isEmpty);
      expect(local.scans, 1);
      expect(cloud.scans, 1);
      expect(history.saves, 0);
      expect(cloud.files, hasLength(50));
    },
  );

  test(
    'a change after an unchanged scan remains visible on the next run',
    () async {
      local.files['a'] = 'old';
      cloud.files['a'] = 'old';
      await engine.run(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      );
      history.saves = 0;
      final first = await engine.run(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
        onProgress: (_, __) => local.files['a'] = 'new',
      );
      expect(first.completed, 0);
      expect(history.saves, 0);
      expect(history.histories['1']!['a']!.local!.fingerprint, 'old');
      final second = await engine.run(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      );
      expect(second.completed, 1);
      expect(cloud.files['a'], 'new');
    },
  );

  test(
    'one-sided history with both files absent completes without deleting',
    () async {
      final old = FileVersion(
        fingerprint: 'original',
        modifiedAt: DateTime.utc(2024),
      );
      history.histories['1'] = {'a': PreviousVersions(local: old)};
      final report = await engine.run(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      );
      expect(report.completed, 0);
      expect(history.histories['1'], isEmpty);
    },
  );

  test(
    'a directory replacing a tracked file is a conflict, not a deletion',
    () async {
      local.files['a'] = 'original';
      cloud.files['a'] = 'original';
      await engine.run(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      );
      cloud.files.remove('a');
      cloud.directories.add('a');
      final report = await engine.run(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      );
      expect(report.conflicts, contains('a'));
      expect(local.files['a'], 'original');
      expect(history.histories['1']!['a']!.cloud!.fingerprint, 'original');
    },
  );

  test(
    'a file replacing a parent directory does not delete tracked descendants',
    () async {
      local.files['a/b'] = 'original';
      cloud.files['a/b'] = 'original';
      await engine.run(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      );
      cloud.files
        ..remove('a/b')
        ..['a'] = 'other';
      final report = await engine.run(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      );
      expect(report.conflicts, contains('a/b'));
      expect(local.files['a/b'], 'original');
      expect(cloud.files['a'], 'other');
    },
  );

  test('a directory appearing before mutation prevents deletion', () async {
    local.files['a'] = 'original';
    cloud.files['a'] = 'original';
    await engine.run(
      pairId: '1',
      direction: SyncDirection.bidirectional,
      networkPermitted: () => true,
    );
    cloud.files.remove('a');
    cloud.scans = 0;
    cloud.onScan = (count) {
      if (count == 2) cloud.directories.add('a');
    };
    final report = await engine.run(
      pairId: '1',
      direction: SyncDirection.bidirectional,
      networkPermitted: () => true,
    );
    expect(report.conflicts, contains('a'));
    expect(local.files['a'], 'original');
  });

  test('preserves a destination created after the last scan', () async {
    local.files['a'] = 'source';
    cloud.beforeConditionalWrite = () => cloud.files['a'] = 'concurrent';
    await expectLater(
      engine.run(
        pairId: '1',
        direction: SyncDirection.localToCloud,
        networkPermitted: () => true,
      ),
      throwsStateError,
    );
    expect(cloud.files['a'], 'concurrent');
    expect(history.histories['1'], isNull);
  });

  test(
    'preserves a destination modified after the last scan before deletion',
    () async {
      local.files['a'] = 'original';
      cloud.files['a'] = 'original';
      await engine.run(
        pairId: '1',
        direction: SyncDirection.localToCloud,
        networkPermitted: () => true,
      );
      local.files.clear();
      cloud.beforeConditionalDelete = () => cloud.files['a'] = 'concurrent';
      await expectLater(
        engine.run(
          pairId: '1',
          direction: SyncDirection.localToCloud,
          networkPermitted: () => true,
        ),
        throwsStateError,
      );
      expect(cloud.files['a'], 'concurrent');
      expect(history.histories['1']!['a']!.cloud!.fingerprint, 'original');
    },
  );

  test('syncs nested paths and propagates later deletion', () async {
    local.files['a/b.txt'] = 'hello';
    await engine.run(
      pairId: '1',
      direction: SyncDirection.bidirectional,
      networkPermitted: () => true,
    );
    expect(cloud.files['a/b.txt'], 'hello');
    local.files.clear();
    await engine.run(
      pairId: '1',
      direction: SyncDirection.bidirectional,
      networkPermitted: () => true,
    );
    expect(cloud.files, isEmpty);
  });
  test('failed writes do not advance baseline and can be retried', () async {
    local.files['a'] = 'content';
    cloud.failWrite = true;
    await expectLater(
      engine.run(
        pairId: '1',
        direction: SyncDirection.localToCloud,
        networkPermitted: () => true,
      ),
      throwsStateError,
    );
    expect(history.histories['1'], isNull);
    cloud.failWrite = false;
    await engine.run(
      pairId: '1',
      direction: SyncDirection.localToCloud,
      networkPermitted: () => true,
    );
    expect(cloud.files['a'], 'content');
  });
  test('first run preserves differing files on both sides', () async {
    local.files['a'] = 'local';
    cloud.files['a'] = 'remote';
    final report = await engine.run(
      pairId: '1',
      direction: SyncDirection.localToCloud,
      networkPermitted: () => true,
    );
    expect(report.conflicts, ['a']);
    expect(local.files['a'], 'local');
    expect(cloud.files['a'], 'remote');
    expect(history.histories['1'], isNull);
  });
  test(
    'first run never adopts a destination-only file as a verified baseline',
    () async {
      cloud.files['a'] = 'existing';
      await engine.run(
        pairId: '1',
        direction: SyncDirection.localToCloud,
        networkPermitted: () => true,
      );
      expect(history.histories['1'], isNull);
      local.files['a'] = 'different';
      final report = await engine.run(
        pairId: '1',
        direction: SyncDirection.localToCloud,
        networkPermitted: () => true,
      );
      expect(report.conflicts, ['a']);
      expect(cloud.files['a'], 'existing');
      expect(local.files['a'], 'different');
    },
  );
  test(
    'destination changes are reported and not silently adopted as history',
    () async {
      local.files['a'] = 'old';
      cloud.files['a'] = 'old';
      await engine.run(
        pairId: '1',
        direction: SyncDirection.localToCloud,
        networkPermitted: () => true,
      );
      cloud.files['a'] = 'remote-new';
      cloud.modified['a'] = DateTime.utc(2026);
      final destinationEdit = await engine.run(
        pairId: '1',
        direction: SyncDirection.localToCloud,
        networkPermitted: () => true,
      );
      expect(destinationEdit.conflicts, ['a']);
      expect(history.histories['1']!['a']!.cloud!.fingerprint, 'old');
      local.files['a'] = 'local-new';
      local.modified['a'] = DateTime.utc(2025);
      final report = await engine.run(
        pairId: '1',
        direction: SyncDirection.localToCloud,
        networkPermitted: () => true,
      );
      expect(report.conflicts, ['a']);
      expect(cloud.files['a'], 'remote-new');
    },
  );
  test(
    'timestamp changes before mutation invalidate the planning snapshot',
    () async {
      local.files['a'] = 'old';
      cloud.files['a'] = 'old';
      await engine.run(
        pairId: '1',
        direction: SyncDirection.localToCloud,
        networkPermitted: () => true,
      );
      local.files['a'] = 'new';
      local.modified['a'] = DateTime.utc(2025);
      final report = await engine.run(
        pairId: '1',
        direction: SyncDirection.localToCloud,
        networkPermitted: () => true,
        onProgress: (path, action) {
          if (action == SyncAction.upload) {
            local.modified[path] = DateTime.utc(2026);
          }
        },
      );
      expect(report.conflicts, ['a']);
      expect(cloud.files['a'], 'old');
    },
  );
  test(
    'network loss during post-transfer local scan prevents cloud verification and history',
    () async {
      var allowed = true;
      local.files['a'] = 'new';
      local.onScan = (count) {
        if (count == 3) allowed = false;
      };
      await expectLater(
        engine.run(
          pairId: '1',
          direction: SyncDirection.localToCloud,
          networkPermitted: () => allowed,
        ),
        throwsStateError,
      );
      expect(cloud.scans, 2);
      expect(history.histories['1'], isNull);
    },
  );
  test('rejects disallowed network before scanning', () async {
    local.files['a'] = 'content';
    await expectLater(
      engine.run(
        pairId: '1',
        direction: SyncDirection.localToCloud,
        networkPermitted: () => false,
      ),
      throwsStateError,
    );
    expect(cloud.files, isEmpty);
  });
  test(
    'network loss during an empty cloud scan is not reported as success',
    () async {
      var allowed = true;
      cloud.onScan = (_) => allowed = false;
      await expectLater(
        engine.run(
          pairId: '1',
          direction: SyncDirection.bidirectional,
          networkPermitted: () => allowed,
        ),
        throwsStateError,
      );
      expect(history.histories, isEmpty);
    },
  );
  test(
    'network loss during the final pre-write scan prevents the write',
    () async {
      var allowed = true;
      local.files['a'] = 'new';
      cloud.onScan = (count) {
        if (count == 2) allowed = false;
      };
      await expectLater(
        engine.run(
          pairId: '1',
          direction: SyncDirection.localToCloud,
          networkPermitted: () => allowed,
        ),
        throwsStateError,
      );
      expect(cloud.files, isEmpty);
      expect(history.histories, isEmpty);
    },
  );
  test('rejects traversal paths', () async {
    local.files['../unsafe'] = 'content';
    await expectLater(
      engine.run(
        pairId: '1',
        direction: SyncDirection.localToCloud,
        networkPermitted: () => true,
      ),
      throwsStateError,
    );
    expect(cloud.files, isEmpty);
  });
  test(
    'does not record a transfer if both sides change during the write',
    () async {
      local.files['a'] = 'original';
      cloud.afterWrite = () {
        local.files['a'] = 'different';
        cloud.files['a'] = 'different';
      };
      await expectLater(
        engine.run(
          pairId: '1',
          direction: SyncDirection.localToCloud,
          networkPermitted: () => true,
        ),
        throwsStateError,
      );
      expect(history.histories['1'], isNull);
    },
  );
  test(
    'does not record a deletion if the source reappears during deletion',
    () async {
      local.files['a'] = 'original';
      await engine.run(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      );
      local.files.clear();
      cloud.afterDelete = () => local.files['a'] = 'changed';
      await expectLater(
        engine.run(
          pairId: '1',
          direction: SyncDirection.bidirectional,
          networkPermitted: () => true,
        ),
        throwsStateError,
      );
      expect(history.histories['1']!['a']!.local!.fingerprint, 'original');
      expect(local.files['a'], 'changed');
    },
  );
}

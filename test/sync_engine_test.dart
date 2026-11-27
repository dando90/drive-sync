import 'dart:convert';
import 'dart:typed_data';

import 'package:drivesync/sync/storage.dart';
import 'package:drivesync/sync/sync_engine.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';

class MemoryStore implements FileStore {
  final Map<String, String> files = {};
  bool failWrite = false;

  @override
  Future<List<StoredFile>> scan() async => files.entries.map((entry) => StoredFile(
        path: entry.key,
        version: FileVersion(fingerprint: entry.value, modifiedAt: DateTime.utc(2024)),
      )).toList();

  @override
  Stream<Uint8List> read(String path) async* {
    yield Uint8List.fromList(utf8.encode(files[path]!));
  }

  @override
  Future<void> write(String path, Stream<Uint8List> bytes) async {
    if (failWrite) throw StateError('injected failure');
    final chunks = await bytes.toList();
    files[path] = utf8.decode(chunks.expand((chunk) => chunk).toList());
  }

  @override
  Future<void> delete(String path) async => files.remove(path);
}

class MemoryHistory implements SyncHistory {
  final Map<String, Map<String, PreviousVersions>> histories = {};
  @override
  Future<Map<String, PreviousVersions>> load(String pairId) async => histories[pairId] ?? {};
  @override
  Future<void> save(String pairId, Map<String, PreviousVersions> versions) async {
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

  test('syncs nested paths and propagates later deletion', () async {
    local.files['a/b.txt'] = 'hello';
    await engine.run(pairId: '1', direction: SyncDirection.bidirectional, networkPermitted: () => true);
    expect(cloud.files['a/b.txt'], 'hello');
    local.files.clear();
    await engine.run(pairId: '1', direction: SyncDirection.bidirectional, networkPermitted: () => true);
    expect(cloud.files, isEmpty);
  });
  test('failed writes do not advance baseline and can be retried', () async {
    local.files['a'] = 'content';
    cloud.failWrite = true;
    await expectLater(engine.run(pairId: '1', direction: SyncDirection.localToCloud, networkPermitted: () => true), throwsStateError);
    expect(history.histories['1'], isNull);
    cloud.failWrite = false;
    await engine.run(pairId: '1', direction: SyncDirection.localToCloud, networkPermitted: () => true);
    expect(cloud.files['a'], 'content');
  });
  test('rejects disallowed network before scanning', () async {
    local.files['a'] = 'content';
    await expectLater(engine.run(pairId: '1', direction: SyncDirection.localToCloud, networkPermitted: () => false), throwsStateError);
    expect(cloud.files, isEmpty);
  });
  test('rejects traversal paths', () async {
    local.files['../unsafe'] = 'content';
    await expectLater(engine.run(pairId: '1', direction: SyncDirection.localToCloud, networkPermitted: () => true), throwsStateError);
    expect(cloud.files, isEmpty);
  });
}

import 'package:drivesync/drive/drive_inventory.dart';
import 'package:drivesync/sync/storage.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:drivesync/sync/sync_preview.dart';
import 'package:flutter_test/flutter_test.dart';

class History implements SyncHistory {
  final Map<String, PreviousVersions> values = {};
  bool saved = false;
  @override
  Future<Map<String, PreviousVersions>> load(String pairId) async =>
      Map.of(values);
  @override
  Future<void> save(
    String pairId,
    Map<String, PreviousVersions> versions,
  ) async {
    saved = true;
  }
}

void main() {
  final version = FileVersion(fingerprint: 'a', modifiedAt: DateTime.utc(2025));
  test(
    'one-way upload skips hashing only untracked destination-only files',
    () async {
      final history = History()
        ..values['tracked'] = PreviousVersions(local: version, cloud: version);
      final hashed = <String>[];
      final preview = SyncPreview(
        localScan: () async => const LocalSnapshot(files: []),
        driveScan: () async => DriveInventoryResult(
          files: [
            for (final name in ['untouched', 'tracked'])
              DriveBinaryFile(
                id: name,
                path: name,
                modifiedAt: DateTime.utc(2025),
                size: 1,
                sha256: null,
              ),
          ],
          unsupported: const [],
        ),
        checksum: (file, _) async {
          hashed.add(file.path);
          return 'a';
        },
        history: history,
      );
      final result = await preview.inspect(
        pairId: 'pair',
        direction: SyncDirection.localToCloud,
        networkPermitted: () => true,
      );
      expect(hashed, ['tracked']);
      expect(result.items.map((item) => item.path), ['tracked']);
      expect(result.items.single.action, SyncAction.deleteCloud);
      expect(history.saved, isFalse);
    },
  );
  test(
    'does not call a Drive folder empty when it contains unsupported documents',
    () async {
      final preview = SyncPreview(
        localScan: () async => const LocalSnapshot(files: []),
        driveScan: () async => const DriveInventoryResult(
          files: [],
          directories: ['with-document', 'empty'],
          unsupported: ['with-document/document'],
        ),
        checksum: (_, __) async => 'unused',
        history: History(),
      );
      final result = await preview.inspect(
        pairId: 'pair',
        direction: SyncDirection.cloudToLocal,
        networkPermitted: () => true,
      );
      expect(result.remoteEmptyDirectories, ['empty']);
      expect(result.emptyDirectoriesNotSynced, ['Solo su Drive: empty']);
    },
  );
  test('identifies missing local ancestors for new downloads', () async {
    final preview = SyncPreview(
      localScan: () async =>
          const LocalSnapshot(files: [], directories: ['ready']),
      driveScan: () async => DriveInventoryResult(
        files: [
          for (final path in [
            'root.txt',
            'ready/ok.txt',
            'missing/deep/file.txt',
          ])
            DriveBinaryFile(
              id: path,
              path: path,
              modifiedAt: DateTime.utc(2025),
              size: 1,
              sha256: 'a' * 64,
            ),
        ],
        directories: const ['ready', 'missing', 'missing/deep'],
        unsupported: const [],
      ),
      checksum: (_, __) async => 'a' * 64,
      history: History(),
    );
    final result = await preview.inspect(
      pairId: 'pair',
      direction: SyncDirection.cloudToLocal,
      networkPermitted: () => true,
    );
    final items = {for (final item in result.items) item.path: item};
    expect(items['root.txt']!.missingLocalParent, isNull);
    expect(items['ready/ok.txt']!.missingLocalParent, isNull);
    expect(items['missing/deep/file.txt']!.missingLocalParent, 'missing');
  });
  test('binds only untracked downloads to the verified Drive file', () async {
    final remoteTime = DateTime.utc(2026);
    final history = History()
      ..values['folder/changed'] = PreviousVersions(
        local: version,
        cloud: version,
      )
      ..values['folder/missing'] = PreviousVersions(
        local: version,
        cloud: version,
      );
    final preview = SyncPreview(
      localScan: () async => LocalSnapshot(
        files: [StoredFile(path: 'folder/changed', version: version)],
      ),
      driveScan: () async => DriveInventoryResult(
        files: [
          for (final name in ['new', 'changed', 'missing'])
            DriveBinaryFile(
              id: 'id-$name',
              path: 'folder/$name',
              modifiedAt: remoteTime,
              size: 23,
              sha256: null,
            ),
        ],
        directories: const ['folder'],
        unsupported: const [],
      ),
      checksum: (_, _) async => 'b' * 64,
      history: history,
    );
    final result = await preview.inspect(
      pairId: '1',
      direction: SyncDirection.cloudToLocal,
      networkPermitted: () => true,
    );
    final items = {for (final item in result.items) item.path: item};
    final source = items['folder/new']!.newLocalFile!;
    expect(source.fileId, 'id-new');
    expect(source.size, 23);
    expect(source.version.modifiedAt, remoteTime);
    expect(source.version.fingerprint, 'b' * 64);
    expect(items['folder/changed']!.action, SyncAction.download);
    expect(items['folder/changed']!.newLocalFile, isNull);
    expect(items['folder/missing']?.newLocalFile, isNull);
    expect(history.saved, isFalse);
  });
  test('offers a first upload for a bidirectional root file', () async {
    final preview = SyncPreview(
      localScan: () async => LocalSnapshot(
        files: [StoredFile(path: 'a', version: version)],
      ),
      driveScan: () async =>
          const DriveInventoryResult(files: [], unsupported: []),
      checksum: (_, __) async => 'unused',
      history: History(),
    );
    final result = await preview.inspect(
      pairId: '1',
      direction: SyncDirection.bidirectional,
      networkPermitted: () => true,
    );
    expect(result.items.single.action, SyncAction.upload);
    expect(result.items.single.newRemoteFile, isTrue);
    expect(result.items.single.localVersion?.fingerprint, version.fingerprint);
    expect(
      () => result.items.single.verifyLocalVersion(version),
      returnsNormally,
    );
    expect(
      () => result.items.single.verifyLocalVersion(
        FileVersion(fingerprint: 'changed', modifiedAt: DateTime.utc(2026)),
      ),
      throwsStateError,
    );
  });
  test(
    'offers a retry for an untracked root file already present on Drive',
    () async {
      final preview = SyncPreview(
        localScan: () async => LocalSnapshot(
          files: [StoredFile(path: 'a', version: version)],
        ),
        driveScan: () async => DriveInventoryResult(
          files: [
            DriveBinaryFile(
              id: 'id',
              path: 'a',
              modifiedAt: DateTime.utc(2025),
              size: 1,
              sha256: null,
            ),
          ],
          unsupported: const [],
        ),
        checksum: (_, __) async => 'a',
        history: History(),
        canResume: (_, __, remote) async => remote.id == 'id',
      );
      final result = await preview.inspect(
        pairId: '1',
        direction: SyncDirection.localToCloud,
        networkPermitted: () => true,
      );
      expect(result.items.single.newRemoteFile, isTrue);
      expect(result.items.single.action, SyncAction.none);
      expect(result.matchingUntrackedFiles, 0);
    },
  );
  test(
    'hides an unchanged existing Drive file without a matching reservation',
    () async {
      final preview = SyncPreview(
        localScan: () async => LocalSnapshot(
          files: [StoredFile(path: 'a', version: version)],
        ),
        driveScan: () async => DriveInventoryResult(
          files: [
            DriveBinaryFile(
              id: 'existing',
              path: 'a',
              modifiedAt: DateTime.utc(2025),
              size: 1,
              sha256: null,
            ),
          ],
          unsupported: const [],
        ),
        checksum: (_, __) async => 'a',
        history: History(),
        canResume: (_, __, ___) async => false,
      );
      final result = await preview.inspect(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      );
      expect(result.items, isEmpty);
      expect(result.matchingUntrackedFiles, 1);
    },
  );
  test('plans local upload without changing history', () async {
    final history = History();
    final preview = SyncPreview(
      localScan: () async => LocalSnapshot(
        files: [StoredFile(path: 'folder/a', version: version)],
      ),
      driveScan: () async =>
          const DriveInventoryResult(files: [], unsupported: []),
      checksum: (_, __) async => 'unused',
      history: history,
    );
    final result = await preview.inspect(
      pairId: '1',
      direction: SyncDirection.bidirectional,
      networkPermitted: () => true,
    );
    expect(result.items.single.path, 'folder/a');
    expect(result.items.single.action, SyncAction.upload);
    expect(result.items.single.newRemoteFile, isTrue);
    expect(history.saved, isFalse);
  });
  test('shows a conflict when the destination changed more recently', () async {
    final old = FileVersion(fingerprint: 'old', modifiedAt: DateTime.utc(2024));
    final local = FileVersion(
      fingerprint: 'local',
      modifiedAt: DateTime.utc(2025),
    );
    final history = History()
      ..values['file.txt'] = PreviousVersions(local: old, cloud: old);
    final preview = SyncPreview(
      localScan: () async => LocalSnapshot(
        files: [StoredFile(path: 'file.txt', version: local)],
      ),
      driveScan: () async => DriveInventoryResult(
        files: [
          DriveBinaryFile(
            id: 'id',
            path: 'file.txt',
            modifiedAt: DateTime.utc(2026),
            size: 3,
            sha256: null,
          ),
        ],
        unsupported: const [],
      ),
      checksum: (_, __) async => 'remote',
      history: history,
    );
    final result = await preview.inspect(
      pairId: 'pair',
      direction: SyncDirection.localToCloud,
      networkPermitted: () => true,
    );
    expect(result.items.single.action, SyncAction.conflict);
    expect(result.items.single.conflictReason, isNull);
    expect(result.items.single.newRemoteFile, isFalse);
    expect(history.saved, isFalse);
  });
  test('shows destination edits and deletions in one-way previews', () async {
    final old = FileVersion(fingerprint: 'old', modifiedAt: DateTime.utc(2024));
    final changed = FileVersion(
      fingerprint: 'changed',
      modifiedAt: DateTime.utc(2025),
    );
    for (final direction in [
      SyncDirection.localToCloud,
      SyncDirection.cloudToLocal,
    ]) {
      for (final deleted in [false, true]) {
        final destination = deleted ? null : changed;
        final local = direction == SyncDirection.localToCloud
            ? old
            : destination;
        final remote = direction == SyncDirection.cloudToLocal
            ? old
            : destination;
        final history = History()
          ..values['file.txt'] = PreviousVersions(local: old, cloud: old);
        final result =
            await SyncPreview(
              localScan: () async => LocalSnapshot(
                files: [
                  if (local != null)
                    StoredFile(path: 'file.txt', version: local),
                ],
              ),
              driveScan: () async => DriveInventoryResult(
                files: [
                  if (remote != null)
                    DriveBinaryFile(
                      id: 'id',
                      path: 'file.txt',
                      modifiedAt: remote.modifiedAt,
                      size: 1,
                      sha256: null,
                    ),
                ],
                unsupported: const [],
              ),
              checksum: (_, __) async => remote!.fingerprint,
              history: history,
            ).inspect(
              pairId: 'pair',
              direction: direction,
              networkPermitted: () => true,
            );
        expect(result.items.single.action, SyncAction.conflict);
        expect(
          result.items.single.conflictReason,
          deleted
              ? PreviewConflictReason.destinationMissing
              : PreviewConflictReason.destinationModified,
        );
        expect(result.items.single.newRemoteFile, isFalse);
        expect(result.items.single.newLocalFile, isNull);
        expect(history.saved, isFalse);
      }
    }
  });
  test(
    'explains concurrent deletion and modification without modifying history',
    () async {
      final old = FileVersion(
        fingerprint: 'old',
        modifiedAt: DateTime.utc(2024),
      );
      for (final direction in SyncDirection.values) {
        for (final localDeleted in [true, false]) {
          for (final metadataOnly in [true, false]) {
            final changed = FileVersion(
              fingerprint: metadataOnly ? 'old' : 'new',
              modifiedAt: DateTime.utc(2025),
            );
            final local = localDeleted ? null : changed;
            final remote = localDeleted ? changed : null;
            final history = History()
              ..values['file.txt'] = PreviousVersions(local: old, cloud: old);
            final result =
                await SyncPreview(
                  localScan: () async => LocalSnapshot(
                    files: [
                      if (local != null)
                        StoredFile(path: 'file.txt', version: local),
                    ],
                  ),
                  driveScan: () async => DriveInventoryResult(
                    files: [
                      if (remote != null)
                        DriveBinaryFile(
                          id: 'id',
                          path: 'file.txt',
                          modifiedAt: remote.modifiedAt,
                          size: 1,
                          sha256: null,
                        ),
                    ],
                    unsupported: const [],
                  ),
                  checksum: (_, __) async => remote!.fingerprint,
                  history: history,
                ).inspect(
                  pairId: 'pair',
                  direction: direction,
                  networkPermitted: () => true,
                );
            expect(result.items.single.action, SyncAction.conflict);
            expect(
              result.items.single.conflictReason,
              localDeleted
                  ? PreviewConflictReason.localDeletedRemoteModified
                  : PreviewConflictReason.remoteDeletedLocalModified,
            );
            expect(result.items.single.newRemoteFile, isFalse);
            expect(result.items.single.newLocalFile, isNull);
            expect(history.saved, isFalse);
          }
        }
      }
    },
  );
  test(
    'offers recovery for a matching reservation in a nested folder',
    () async {
      final preview = SyncPreview(
        localScan: () async => LocalSnapshot(
          files: [StoredFile(path: 'folder/a', version: version)],
        ),
        driveScan: () async => DriveInventoryResult(
          files: [
            DriveBinaryFile(
              id: 'reserved',
              path: 'folder/a',
              modifiedAt: DateTime.utc(2025),
              size: 1,
              sha256: null,
            ),
          ],
          unsupported: const [],
          directories: const ['folder'],
        ),
        checksum: (_, __) async => 'a',
        history: History(),
        canResume: (path, local, remote) async =>
            path == 'folder/a' && remote.id == 'reserved',
      );
      final result = await preview.inspect(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      );
      expect(result.items.single.newRemoteFile, isTrue);
    },
  );
  test(
    'unsupported native documents never become deletes, including descendants',
    () async {
      final history = History()
        ..values['doc/old'] = PreviousVersions(local: version, cloud: version);
      final preview = SyncPreview(
        localScan: () async => LocalSnapshot(
          files: [StoredFile(path: 'doc/old', version: version)],
        ),
        driveScan: () async =>
            const DriveInventoryResult(files: [], unsupported: ['doc']),
        checksum: (_, __) async => 'unused',
        history: history,
      );
      final result = await preview.inspect(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      );
      expect(result.items, isEmpty);
      expect(result.unsupported, ['doc']);
    },
  );
  test(
    'treats a local file and Drive folder at the same path as a conflict',
    () async {
      final preview = SyncPreview(
        localScan: () async => LocalSnapshot(
          files: [StoredFile(path: 'item', version: version)],
        ),
        driveScan: () async => const DriveInventoryResult(
          files: [],
          unsupported: [],
          directories: ['item'],
        ),
        checksum: (_, __) async => 'unused',
        history: History(),
      );
      final result = await preview.inspect(
        pairId: '1',
        direction: SyncDirection.localToCloud,
        networkPermitted: () => true,
      );
      expect(result.items.single.path, 'item');
      expect(result.items.single.action, SyncAction.conflict);
    },
  );
  test(
    'treats a Drive file and populated local directory as a conflict',
    () async {
      final preview = SyncPreview(
        localScan: () async => LocalSnapshot(
          files: [StoredFile(path: 'item/child', version: version)],
        ),
        driveScan: () async => DriveInventoryResult(
          files: [
            DriveBinaryFile(
              id: 'id',
              path: 'item',
              modifiedAt: DateTime.utc(2025),
              size: 1,
              sha256: 'b',
            ),
          ],
          unsupported: const [],
        ),
        checksum: (_, __) async =>
            throw StateError('should not download conflicting file'),
        history: History(),
      );
      final result = await preview.inspect(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      );
      expect(result.items.single.path, 'item');
      expect(result.items.single.action, SyncAction.conflict);
    },
  );
  test('treats a Drive file and empty local directory as a conflict', () async {
    final preview = SyncPreview(
      localScan: () async =>
          const LocalSnapshot(files: [], directories: ['empty']),
      driveScan: () async => DriveInventoryResult(
        files: [
          DriveBinaryFile(
            id: 'id',
            path: 'empty',
            modifiedAt: DateTime.utc(2025),
            size: 1,
            sha256: 'b',
          ),
        ],
        unsupported: const [],
      ),
      checksum: (_, __) async =>
          throw StateError('should not download conflicting file'),
      history: History(),
    );
    final result = await preview.inspect(
      pairId: '1',
      direction: SyncDirection.bidirectional,
      networkPermitted: () => true,
    );
    expect(result.items.single.action, SyncAction.conflict);
    expect(result.items.single.path, 'empty');
    expect(result.localEmptyDirectories, isEmpty);
  });
  test('reports an empty directory that cannot yet be synchronized', () async {
    final preview = SyncPreview(
      localScan: () async =>
          const LocalSnapshot(files: [], directories: ['empty']),
      driveScan: () async =>
          const DriveInventoryResult(files: [], unsupported: []),
      checksum: (_, __) async => 'unused',
      history: History(),
    );
    final result = await preview.inspect(
      pairId: '1',
      direction: SyncDirection.bidirectional,
      networkPermitted: () => true,
    );
    expect(result.items, isEmpty);
    expect(result.emptyDirectoriesNotSynced, ['Solo sul telefono: empty']);
    expect(result.localEmptyDirectories, ['empty']);
  });
  test('network denied during local scan prevents remote listing', () async {
    var allowed = true;
    var called = false;
    final preview = SyncPreview(
      localScan: () async {
        allowed = false;
        return const LocalSnapshot(files: []);
      },
      driveScan: () async {
        called = true;
        return const DriveInventoryResult(files: [], unsupported: []);
      },
      checksum: (_, __) async => 'unused',
      history: History(),
    );
    await expectLater(
      preview.inspect(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => allowed,
      ),
      throwsStateError,
    );
    expect(called, isFalse);
  });
  test(
    'network denied during an empty Drive scan rejects the preview',
    () async {
      var allowed = true;
      final preview = SyncPreview(
        localScan: () async => const LocalSnapshot(files: []),
        driveScan: () async {
          allowed = false;
          return const DriveInventoryResult(files: [], unsupported: []);
        },
        checksum: (_, __) async => 'unused',
        history: History(),
      );
      await expectLater(
        preview.inspect(
          pairId: '1',
          direction: SyncDirection.bidirectional,
          networkPermitted: () => allowed,
        ),
        throwsStateError,
      );
    },
  );
  test('invalid local paths abort preview', () async {
    final preview = SyncPreview(
      localScan: () async => LocalSnapshot(
        files: [StoredFile(path: '../unsafe', version: version)],
      ),
      driveScan: () async =>
          const DriveInventoryResult(files: [], unsupported: []),
      checksum: (_, __) async => 'unused',
      history: History(),
    );
    await expectLater(
      preview.inspect(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      ),
      throwsFormatException,
    );
  });
  test('inconsistent local hierarchy aborts before planning uploads', () async {
    final preview = SyncPreview(
      localScan: () async => LocalSnapshot(
        files: [
          StoredFile(path: 'item', version: version),
          StoredFile(path: 'item/child', version: version),
        ],
      ),
      driveScan: () async =>
          const DriveInventoryResult(files: [], unsupported: []),
      checksum: (_, __) async => 'unused',
      history: History(),
    );
    await expectLater(
      preview.inspect(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      ),
      throwsStateError,
    );
  });

  test('inconsistent Drive hierarchy aborts before planning deletes', () async {
    var checksumCalls = 0;
    final history = History()
      ..values['item/child'] = PreviousVersions(local: version, cloud: version);
    final preview = SyncPreview(
      localScan: () async => LocalSnapshot(
        files: [StoredFile(path: 'item/child', version: version)],
      ),
      driveScan: () async => DriveInventoryResult(
        files: [
          DriveBinaryFile(
            id: 'id',
            path: 'item',
            modifiedAt: DateTime.utc(2025),
            size: 1,
            sha256: 'b',
          ),
        ],
        unsupported: const [],
        directories: const ['item/child'],
      ),
      checksum: (_, __) async {
        checksumCalls++;
        return 'b';
      },
      history: history,
    );
    await expectLater(
      preview.inspect(
        pairId: '1',
        direction: SyncDirection.bidirectional,
        networkPermitted: () => true,
      ),
      throwsStateError,
    );
    expect(checksumCalls, 0);
  });
}

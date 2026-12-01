import 'package:sqflite/sqflite.dart';

import '../sync/sync_planner.dart';

/// Durable publication intent; no tokens or upload session URLs belong here.
/// This journal is preliminary and is not connected to the application.
class DownloadPublication {
  const DownloadPublication({
    required this.pairId,
    required this.path,
    required this.operationId,
    required this.stageKey,
    required this.rootId,
    required this.phase,
    this.documentId,
  });
  final String pairId;
  final String path;
  final String operationId;
  final String stageKey;
  final String rootId;
  final String phase;
  final String? documentId;
}

/// State transitions are compare-and-swap updates so stale workers cannot
/// advance a different operation. A row is retained for recovery; this class
/// does not assume that a missing provider response means no file was created.
class SqliteDownloadJournal {
  SqliteDownloadJournal(this.database);
  final Database database;

  Future<void> prepare(DownloadPublication publication) async {
    _validate(publication);
    if (publication.phase != 'prepared' || publication.documentId != null) {
      throw const FormatException('Stato iniziale download non valido');
    }
    await database.insert('download_publications', {
      'pair_id': publication.pairId,
      'path': publication.path,
      'operation_id': publication.operationId,
      'stage_key': publication.stageKey,
      'root_id': publication.rootId,
      'phase': publication.phase,
    });
  }

  Future<DownloadPublication?> load(String pairId, String path) async {
    final rows = await database.query(
      'download_publications',
      where: 'pair_id = ? AND path = ?',
      whereArgs: [pairId, path],
    );
    if (rows.isEmpty) return null;
    return _decode(rows.single);
  }

  /// Pending operations must remain discoverable even if a source file is
  /// removed from the next preview. Never hide invalid rows or partial reads.
  Future<List<DownloadPublication>> listPending(String pairId) async {
    if (pairId.isEmpty) throw const FormatException('ID coppia vuoto');
    final rows = await database.query(
      'download_publications',
      where: 'pair_id = ?',
      whereArgs: [pairId],
      orderBy: 'path',
    );
    return List.unmodifiable(rows.map(_decode));
  }

  DownloadPublication _decode(Map<String, Object?> row) {
    final publication = DownloadPublication(
      pairId: row['pair_id'] as String,
      path: row['path'] as String,
      operationId: row['operation_id'] as String,
      stageKey: row['stage_key'] as String,
      rootId: row['root_id'] as String,
      phase: row['phase'] as String,
      documentId: row['document_id'] as String?,
    );
    _validate(publication);
    return publication;
  }

  Future<void> advance({
    required DownloadPublication current,
    required String nextPhase,
    String? documentId,
  }) async {
    _validate(current);
    final valid =
        (current.phase == 'prepared' && nextPhase == 'creating') ||
        (current.phase == 'creating' && nextPhase == 'created') ||
        (current.phase == 'created' && nextPhase == 'publishing') ||
        (current.phase == 'publishing' && nextPhase == 'published');
    final nextDocument = documentId ?? current.documentId;
    if (!valid ||
        (nextPhase == 'creating' && nextDocument != null) ||
        (nextPhase != 'creating' &&
            (nextDocument == null || nextDocument.isEmpty))) {
      throw const FormatException('Transizione download non valida');
    }
    final changed = await database.update(
      'download_publications',
      {'phase': nextPhase, 'document_id': nextDocument},
      where:
          'pair_id = ? AND path = ? AND operation_id = ? AND phase = ? '
          'AND stage_key = ? AND root_id = ? AND '
          '${current.documentId == null ? 'document_id IS NULL' : 'document_id = ?'}',
      whereArgs: [
        current.pairId,
        current.path,
        current.operationId,
        current.phase,
        current.stageKey,
        current.rootId,
        if (current.documentId != null) current.documentId,
      ],
    );
    if (changed != 1) throw StateError('Operazione download cambiata');
  }

  /// Call only after both endpoints and the published identity were verified.
  /// History insertion and removal of the recovery intent are one transaction.
  /// The verified private stage is cleaned up separately after this succeeds.
  Future<void> complete({
    required DownloadPublication current,
    required FileVersion local,
    required FileVersion remote,
  }) async {
    _validate(current);
    if (current.phase != 'published' ||
        local.fingerprint.isEmpty ||
        local.fingerprint != remote.fingerprint) {
      throw StateError('Download non verificato');
    }
    await database.transaction((txn) async {
      final removed = await txn.delete(
        'download_publications',
        where:
            'pair_id = ? AND path = ? AND operation_id = ? AND phase = ? '
            'AND stage_key = ? AND root_id = ? AND document_id = ?',
        whereArgs: [
          current.pairId,
          current.path,
          current.operationId,
          current.phase,
          current.stageKey,
          current.rootId,
          current.documentId,
        ],
      );
      if (removed != 1) throw StateError('Operazione download cambiata');
      await txn.insert('sync_history', {
        'pair_id': current.pairId,
        'path': current.path,
        'local_hash': local.fingerprint,
        'local_modified': local.modifiedAt.toUtc().microsecondsSinceEpoch,
        'cloud_hash': remote.fingerprint,
        'cloud_modified': remote.modifiedAt.toUtc().microsecondsSinceEpoch,
      });
    });
  }

  void _validate(DownloadPublication value) {
    if (value.pairId.isEmpty ||
        value.rootId.isEmpty ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(value.operationId) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(value.stageKey) ||
        value.path.contains(r'\') ||
        value.path
            .split('/')
            .any((part) => part.isEmpty || part == '.' || part == '..') ||
        ![
          'prepared',
          'creating',
          'created',
          'publishing',
          'published',
        ].contains(value.phase) ||
        (['prepared', 'creating'].contains(value.phase) !=
            (value.documentId == null)) ||
        value.documentId == '') {
      throw const FormatException('Operazione download non valida');
    }
  }
}

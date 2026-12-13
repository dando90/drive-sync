import 'package:sqflite/sqflite.dart';

import '../sync/sync_planner.dart';
import 'private_download_stage.dart';

/// Non-secret source metadata required to re-identify a transfer after restart.
class DownloadPublicationSource {
  const DownloadPublicationSource({
    required this.accountId,
    required this.sourceId,
    required this.sourceRoot,
    required this.sourceParent,
    required this.fingerprint,
    required this.size,
    required this.modifiedAt,
  });
  final String accountId;
  final String sourceId;
  final String sourceRoot;
  final String sourceParent;
  final String fingerprint;
  final int size;
  final DateTime modifiedAt;
}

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
    await _insert(database, publication);
  }

  Future<void> _insert(
    DatabaseExecutor executor,
    DownloadPublication publication,
  ) async {
    await executor.insert('download_publications', {
      'pair_id': publication.pairId,
      'path': publication.path,
      'operation_id': publication.operationId,
      'stage_key': publication.stageKey,
      'root_id': publication.rootId,
      'phase': publication.phase,
    });
  }

  /// New transfers must persist their source and publication in one commit.
  Future<void> prepareRecoverable(
    DownloadPublication publication,
    DownloadPublicationSource source,
  ) async {
    _validate(publication);
    if (publication.phase != 'prepared' || publication.documentId != null) {
      throw const FormatException('Stato iniziale download non valido');
    }
    _validateSource(publication, source);
    await database.transaction((txn) async {
      await _insert(txn, publication);
      await txn.insert('download_publication_sources', {
        'operation_id': publication.operationId,
        'account_id': source.accountId,
        'source_id': source.sourceId,
        'source_root': source.sourceRoot,
        'source_parent': source.sourceParent,
        'fingerprint': source.fingerprint,
        'size': source.size,
        'modified': source.modifiedAt.toUtc().microsecondsSinceEpoch,
      });
    });
  }

  /// A legacy row has no source record and cannot be automatically recovered.
  Future<DownloadPublicationSource?> loadSource(
    DownloadPublication publication,
  ) async {
    _validate(publication);
    return _loadSource(database, publication);
  }

  Future<DownloadPublicationSource?> _loadSource(
    DatabaseExecutor executor,
    DownloadPublication publication,
  ) async {
    final rows = await executor.query(
      'download_publication_sources',
      where: 'operation_id = ?',
      whereArgs: [publication.operationId],
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    final source = DownloadPublicationSource(
      accountId: row['account_id'] as String,
      sourceId: row['source_id'] as String,
      sourceRoot: row['source_root'] as String,
      sourceParent: row['source_parent'] as String,
      fingerprint: row['fingerprint'] as String,
      size: row['size'] as int,
      modifiedAt: DateTime.fromMicrosecondsSinceEpoch(
        row['modified'] as int,
        isUtc: true,
      ),
    );
    _validateSource(publication, source);
    return source;
  }

  void _validateSource(
    DownloadPublication publication,
    DownloadPublicationSource source,
  ) {
    if (source.sourceRoot.isEmpty ||
        source.sourceParent.isEmpty ||
        DownloadStageIdentity(
              pairId: publication.pairId,
              accountId: source.accountId,
              remoteId: source.sourceId,
              fingerprint: source.fingerprint,
              size: source.size,
              destinationRoot: publication.rootId,
              destinationPath: publication.path,
            ).key !=
            publication.stageKey) {
      throw const FormatException('Identità download non valida');
    }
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
        (current.phase == 'created' && nextDocument != current.documentId) ||
        (nextPhase == 'creating' && nextDocument != null) ||
        (nextPhase != 'creating' &&
            (nextDocument == null || nextDocument.isEmpty))) {
      throw const FormatException('Transizione download non valida');
    }
    await database.transaction((txn) async {
      if (await _loadSource(txn, current) == null) {
        throw StateError('Identità della sorgente non disponibile');
      }
      final changed = await txn.update(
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
    });
  }

  /// Only the worker that just entered 'creating' may call this, and only
  /// while it knows it has not invoked the provider. A resumed worker cannot
  /// infer that from the missing claim alone.
  Future<void> cancelBeforeCreationDispatch(DownloadPublication current) async {
    _validate(current);
    if (current.phase != 'creating') throw StateError('Creazione non pronta');
    final changed = await database.rawUpdate(
      '''
      UPDATE download_publications SET phase = 'prepared'
      WHERE pair_id = ? AND path = ? AND operation_id = ?
        AND phase = 'creating' AND stage_key = ? AND root_id = ?
        AND document_id IS NULL
        AND NOT EXISTS (
          SELECT 1 FROM download_creation_attempts
          WHERE operation_id = download_publications.operation_id
        )
    ''',
      [
        current.pairId,
        current.path,
        current.operationId,
        current.stageKey,
        current.rootId,
      ],
    );
    if (changed != 1) throw StateError('Operazione download cambiata');
  }

  /// Abandon only an intent that has never been dispatched to a provider.
  /// The private stage is deliberately retained for separate safe cleanup.
  Future<void> cancelPrepared(DownloadPublication current) async {
    _validate(current);
    if (current.phase != 'prepared' || current.documentId != null) {
      throw StateError('Download non annullabile');
    }
    await database.transaction((txn) async {
      final removed = await txn.rawDelete(
        '''
        DELETE FROM download_publications
        WHERE pair_id = ? AND path = ? AND operation_id = ? AND phase = 'prepared'
          AND stage_key = ? AND root_id = ? AND document_id IS NULL
          AND NOT EXISTS (SELECT 1 FROM download_creation_attempts
            WHERE operation_id = download_publications.operation_id)
      ''',
        [
          current.pairId,
          current.path,
          current.operationId,
          current.stageKey,
          current.rootId,
        ],
      );
      if (removed != 1) throw StateError('Operazione download cambiata');
      await txn.delete(
        'download_publication_sources',
        where: 'operation_id = ?',
        whereArgs: [current.operationId],
      );
    });
  }

  /// The caller holds the shared run lease, has obtained explicit user intent,
  /// and just verified the target path absent through the selected provider.
  /// This removes only bookkeeping; no local or remote file is modified.
  Future<void> forgetUncertainCreation(DownloadPublication current) async {
    _validate(current);
    if (current.phase != 'creating' || current.documentId != null) {
      throw StateError('Creazione non incerta');
    }
    await database.transaction((txn) async {
      final removed = await txn.delete(
        'download_publications',
        where:
            'pair_id = ? AND path = ? AND operation_id = ? AND phase = ? '
            'AND stage_key = ? AND root_id = ? AND document_id IS NULL',
        whereArgs: [
          current.pairId,
          current.path,
          current.operationId,
          'creating',
          current.stageKey,
          current.rootId,
        ],
      );
      if (removed != 1) throw StateError('Operazione download cambiata');
      await txn.delete(
        'download_publication_sources',
        where: 'operation_id = ?',
        whereArgs: [current.operationId],
      );
      await txn.delete(
        'download_creation_attempts',
        where: 'operation_id = ?',
        whereArgs: [current.operationId],
      );
    });
  }

  /// Irrevocably reserve the single provider creation attempt. If the process
  /// stops after this commit, the result is uncertain and requires recovery;
  /// neither elapsed time nor an absent file authorizes an automatic retry.
  Future<void> claimCreation(DownloadPublication current) async {
    _validate(current);
    if (current.phase != 'creating') throw StateError('Creazione non pronta');
    await database.transaction((txn) async {
      final rows = await txn.query(
        'download_publications',
        columns: ['operation_id'],
        where:
            'pair_id = ? AND path = ? AND operation_id = ? AND phase = ? AND stage_key = ? AND root_id = ? AND document_id IS NULL',
        whereArgs: [
          current.pairId,
          current.path,
          current.operationId,
          'creating',
          current.stageKey,
          current.rootId,
        ],
      );
      if (rows.length != 1 || await _loadSource(txn, current) == null) {
        throw StateError('Operazione download cambiata');
      }
      await txn.insert('download_creation_attempts', {
        'operation_id': current.operationId,
      });
    });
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
      final source = await _loadSource(txn, current);
      if (source == null ||
          source.fingerprint != remote.fingerprint ||
          !source.modifiedAt.isAtSameMomentAs(remote.modifiedAt)) {
        throw StateError('Identità della sorgente non verificata');
      }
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
      await txn.delete(
        'download_publication_sources',
        where: 'operation_id = ?',
        whereArgs: [current.operationId],
      );
      await txn.delete(
        'download_creation_attempts',
        where: 'operation_id = ?',
        whereArgs: [current.operationId],
      );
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

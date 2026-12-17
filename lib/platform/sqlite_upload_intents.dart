import 'package:sqflite/sqflite.dart';

import '../sync/upload_intent_store.dart';

/// Callers must hold the shared run lease across checks and mutations.
class SqliteUploadIntents implements UploadIntentStore {
  SqliteUploadIntents(this.database);
  final Database database;

  void _validate(
    String pairId,
    String path,
    String identityHash,
    String sourceHash,
  ) {
    if (pairId.isEmpty ||
        path.isEmpty ||
        path.contains(r'\') ||
        path
            .split('/')
            .any((part) => part.isEmpty || part == '.' || part == '..') ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(identityHash) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(sourceHash)) {
      throw const FormatException('Registrazione upload non valida');
    }
  }

  @override
  Future<void> prepareUpload({
    required String pairId,
    required String path,
    required String identityHash,
    required String sourceHash,
    DateTime? sourceModifiedAt,
  }) async {
    _validate(pairId, path, identityHash, sourceHash);
    await database.transaction((txn) async {
      final rows = await txn.query(
        'upload_intents',
        where: 'pair_id = ? AND path = ?',
        whereArgs: [pairId, path],
      );
      if (rows.isNotEmpty) {
        if (rows.single['identity_hash'] != identityHash ||
            rows.single['source_hash'] != sourceHash) {
          throw StateError('Un caricamento precedente richiede recupero');
        }
        return;
      }
      await txn.insert('upload_intents', {
        'pair_id': pairId,
        'path': path,
        'identity_hash': identityHash,
        'source_hash': sourceHash,
        'source_modified_at_us': sourceModifiedAt
            ?.toUtc()
            .microsecondsSinceEpoch,
      });
    });
  }

  @override
  Future<bool> hasPendingUpload(String pairId, String path) async {
    if (pairId.isEmpty ||
        path.isEmpty ||
        path.contains(r'\') ||
        path
            .split('/')
            .any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Percorso upload non valido');
    }
    return (await database.query(
      'upload_intents',
      columns: ['pair_id'],
      where: 'pair_id = ? AND path = ?',
      whereArgs: [pairId, path],
      limit: 1,
    )).isNotEmpty;
  }

  @override
  Future<List<String>> pendingUploadPaths(String pairId) async {
    if (pairId.isEmpty) throw const FormatException('Coppia upload non valida');
    final rows = await database.query(
      'upload_intents',
      columns: ['path'],
      where: 'pair_id = ?',
      whereArgs: [pairId],
      orderBy: 'path',
    );
    return rows.map((row) => row['path'] as String).toList(growable: false);
  }

  @override
  Future<PendingUploadVersion?> pendingUploadVersion(
    String pairId,
    String path,
  ) async {
    if (!await hasPendingUpload(pairId, path)) return null;
    final rows = await database.query(
      'upload_intents',
      columns: ['identity_hash', 'source_hash', 'source_modified_at_us'],
      where: 'pair_id = ? AND path = ?',
      whereArgs: [pairId, path],
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    final micros = row['source_modified_at_us'];
    if (micros != null && micros is! int) {
      throw const FormatException('Data upload non valida');
    }
    return PendingUploadVersion(
      identityHash: row['identity_hash'] as String,
      sourceHash: row['source_hash'] as String,
      sourceModifiedAt: micros == null
          ? null
          : DateTime.fromMicrosecondsSinceEpoch(micros as int, isUtc: true),
    );
  }

  @override
  Future<void> finishUpload({
    required String pairId,
    required String path,
    required String identityHash,
    required String sourceHash,
  }) async {
    _validate(pairId, path, identityHash, sourceHash);
    final deleted = await database.delete(
      'upload_intents',
      where:
          'pair_id = ? AND path = ? AND identity_hash = ? AND source_hash = ?',
      whereArgs: [pairId, path, identityHash, sourceHash],
    );
    if (deleted != 1) throw StateError('Registrazione upload cambiata');
  }
}

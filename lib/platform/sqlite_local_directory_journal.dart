import 'package:sqflite/sqflite.dart';

/// Durable intent for one local directory creation. An uncertain `creating`
/// record must not be retried automatically: SAF may already have created it.
class LocalDirectoryCreation {
  const LocalDirectoryCreation({
    required this.pairId,
    required this.path,
    required this.rootId,
    required this.operationId,
    required this.phase,
    this.documentId,
  });
  final String pairId;
  final String path;
  final String rootId;
  final String operationId;
  final String phase;
  final String? documentId;
}

class SqliteLocalDirectoryJournal {
  SqliteLocalDirectoryJournal(this.database);
  final Database database;

  void _validate(LocalDirectoryCreation value) {
    if (value.pairId.isEmpty ||
        value.rootId.isEmpty ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(value.operationId) ||
        value.path.contains(r'\') ||
        value.path.split('/').any((p) => p.isEmpty || p == '.' || p == '..') ||
        !{'creating', 'created'}.contains(value.phase) ||
        (value.phase == 'creating' && value.documentId != null) ||
        (value.phase == 'created' &&
            (value.documentId == null || value.documentId!.isEmpty))) {
      throw const FormatException('Operazione cartella non valida');
    }
  }

  /// Persist before dispatch. A duplicate path or operation ID must fail.
  Future<void> begin(LocalDirectoryCreation value) async {
    _validate(value);
    if (value.phase != 'creating') throw StateError('Fase non valida');
    await database.insert('local_directory_creations', {
      'pair_id': value.pairId,
      'path': value.path,
      'root_id': value.rootId,
      'operation_id': value.operationId,
      'phase': value.phase,
    });
  }

  Future<List<LocalDirectoryCreation>> listPending(String pairId) async {
    if (pairId.isEmpty) throw const FormatException('ID coppia vuoto');
    final rows = await database.query(
      'local_directory_creations',
      where: 'pair_id = ?',
      whereArgs: [pairId],
      orderBy: 'path',
    );
    return List.unmodifiable(
      rows.map((row) {
        final result = LocalDirectoryCreation(
          pairId: row['pair_id'] as String,
          path: row['path'] as String,
          rootId: row['root_id'] as String,
          operationId: row['operation_id'] as String,
          phase: row['phase'] as String,
          documentId: row['document_id'] as String?,
        );
        _validate(result);
        return result;
      }),
    );
  }

  /// One durable claim immediately before dispatch; never repeat on recovery.
  Future<void> claim(LocalDirectoryCreation value) async {
    _validate(value);
    if (value.phase != 'creating') throw StateError('Fase non valida');
    await database.transaction((txn) async {
      await txn.rawInsert(
        '''
        INSERT INTO local_directory_attempts (operation_id)
        SELECT operation_id FROM local_directory_creations
        WHERE pair_id = ? AND path = ? AND root_id = ? AND operation_id = ?
          AND phase = 'creating' AND document_id IS NULL
      ''',
        [value.pairId, value.path, value.rootId, value.operationId],
      );
      final changes = Sqflite.firstIntValue(
        await txn.rawQuery('SELECT changes()'),
      );
      if (changes != 1) throw StateError('Operazione cartella cambiata');
    });
  }

  /// Only the current worker, before invoking the platform bridge, knows that
  /// no request was dispatched. Never use this to infer an interrupted result.
  Future<void> cancelBeforeDispatch(LocalDirectoryCreation value) async {
    _validate(value);
    if (value.phase != 'creating') throw StateError('Fase non valida');
    final removed = await database.rawDelete(
      '''
      DELETE FROM local_directory_creations
      WHERE pair_id = ? AND path = ? AND root_id = ? AND operation_id = ?
        AND phase = 'creating' AND document_id IS NULL
        AND NOT EXISTS (SELECT 1 FROM local_directory_attempts
          WHERE operation_id = local_directory_creations.operation_id)
    ''',
      [value.pairId, value.path, value.rootId, value.operationId],
    );
    if (removed != 1) throw StateError('Operazione cartella cambiata');
  }

  /// Only call after verifying the provider's returned identity and path.
  Future<void> markCreated(
    LocalDirectoryCreation value,
    String documentId,
  ) async {
    _validate(value);
    if (value.phase != 'creating' || documentId.isEmpty) {
      throw StateError('Fase non valida');
    }
    final changed = await database.rawUpdate(
      '''
      UPDATE local_directory_creations SET phase = 'created', document_id = ?
      WHERE pair_id = ? AND path = ? AND root_id = ? AND operation_id = ?
        AND phase = 'creating' AND document_id IS NULL
        AND EXISTS (SELECT 1 FROM local_directory_attempts
          WHERE operation_id = local_directory_creations.operation_id)
    ''',
      [documentId, value.pairId, value.path, value.rootId, value.operationId],
    );
    if (changed != 1) throw StateError('Operazione cartella cambiata');
  }

  /// Only call after rechecking the created folder and its complete path.
  Future<void> complete(LocalDirectoryCreation value) async {
    _validate(value);
    if (value.phase != 'created') throw StateError('Cartella non verificata');
    await database.transaction((txn) async {
      final changed = await txn.delete(
        'local_directory_creations',
        where:
            'pair_id = ? AND path = ? AND root_id = ? AND operation_id = ? AND phase = ? AND document_id = ?',
        whereArgs: [
          value.pairId,
          value.path,
          value.rootId,
          value.operationId,
          'created',
          value.documentId,
        ],
      );
      if (changed != 1) throw StateError('Operazione cartella cambiata');
      await txn.delete(
        'local_directory_attempts',
        where: 'operation_id = ?',
        whereArgs: [value.operationId],
      );
    });
  }

  /// Explicit user resolution after confirming the intended path is absent.
  /// This touches bookkeeping only; no provider file is removed or changed.
  Future<void> forgetUncertain(LocalDirectoryCreation value) async {
    _validate(value);
    if (value.phase != 'creating') throw StateError('Creazione non incerta');
    await database.transaction((txn) async {
      final removed = await txn.delete(
        'local_directory_creations',
        where:
            'pair_id = ? AND path = ? AND root_id = ? AND operation_id = ? AND phase = ? AND document_id IS NULL',
        whereArgs: [
          value.pairId,
          value.path,
          value.rootId,
          value.operationId,
          'creating',
        ],
      );
      if (removed != 1) throw StateError('Operazione cartella cambiata');
      await txn.delete(
        'local_directory_attempts',
        where: 'operation_id = ?',
        whereArgs: [value.operationId],
      );
    });
  }
}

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

  /// Only call after verifying the provider's returned identity and path.
  Future<void> markCreated(
    LocalDirectoryCreation value,
    String documentId,
  ) async {
    _validate(value);
    if (value.phase != 'creating' || documentId.isEmpty) {
      throw StateError('Fase non valida');
    }
    final changed = await database.update(
      'local_directory_creations',
      {'phase': 'created', 'document_id': documentId},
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
    if (changed != 1) throw StateError('Operazione cartella cambiata');
  }

  /// Only call after rechecking the created folder and its complete path.
  Future<void> complete(LocalDirectoryCreation value) async {
    _validate(value);
    if (value.phase != 'created') throw StateError('Cartella non verificata');
    final changed = await database.delete(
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
  }
}

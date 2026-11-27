import 'dart:math';

import 'package:sqflite/sqflite.dart';

import '../sync/run_guard.dart';

/// Global SQLite-backed guard across app instances/isolates. A crash leaves a lease
/// behind: recovery must explicitly establish that no run is active before
/// clearing it. Never silently expire a lease based solely on elapsed time.
class SqliteRunGuard implements SyncRunGuard {
  SqliteRunGuard(this.database, {Random? random})
    : _random = random ?? Random.secure();
  final Database database;
  final Random _random;

  @override
  Future<SyncRunLease?> tryAcquire(String pairId) async {
    if (pairId.isEmpty) throw const FormatException('ID coppia vuoto');
    final token = List.generate(
      16,
      (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final startedAt = DateTime.now().toUtc().microsecondsSinceEpoch;
    for (var attempt = 0; ; attempt++) {
      try {
        // A single atomic INSERT enforces the global slot constraint. Keeping
        // the read outside a long transaction avoids deadlocks between isolates.
        await database.rawInsert(
          'INSERT OR IGNORE INTO sync_run_leases (slot, pair_id, owner_token, started_at) VALUES (1, ?, ?, ?)',
          [pairId, token, startedAt],
        );
        final rows = await database.query(
          'sync_run_leases',
          columns: ['owner_token'],
          where: 'slot = 1',
          limit: 1,
        );
        return rows.isNotEmpty && rows.single['owner_token'] == token
            ? _SqliteLease(database, pairId, token)
            : null;
      } on DatabaseException catch (error) {
        final code = error.getResultCode();
        final primary = code == null ? null : code & 0xff;
        if ((primary != 5 && primary != 6) || attempt >= 4) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 25 * (attempt + 1)));
      }
    }
  }
}

class _SqliteLease implements SyncRunLease {
  _SqliteLease(this.database, this.pairId, this.token);
  final Database database;
  final String pairId;
  final String token;
  bool _released = false;

  @override
  Future<void> release() async {
    if (_released) return;
    final count = await database.delete(
      'sync_run_leases',
      where: 'pair_id = ? AND owner_token = ?',
      whereArgs: [pairId, token],
    );
    if (count != 1) {
      throw StateError('Blocco di sincronizzazione non più valido');
    }
    _released = true;
  }
}

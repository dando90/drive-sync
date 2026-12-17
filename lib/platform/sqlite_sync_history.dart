import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';

import '../sync/storage.dart';
import '../sync/sync_planner.dart';
import '../sync/run_guard.dart';
import '../sync/recover_published_download.dart';
import '../sync/upload_intent_store.dart';
import '../ports/download_recovery.dart';
import 'sqlite_download_journal.dart';
import 'sqlite_download_recovery.dart';
import 'sqlite_local_directory_journal.dart';
import 'sqlite_upload_intents.dart';

/// SQLite adapter for verified per-pair baselines. A failed transaction never
/// replaces the previous snapshot. Only Android is composed for now; the same
/// database API has desktop adapters that can be selected for future ports.
class SqliteSyncHistory
    implements
        HistoryStore,
        DownloadRecoveryStore,
        LocalDirectoryRecoveryStore,
        UploadIntentStore {
  SqliteSyncHistory(this.database);
  final Database database;

  @override
  Future<void> prepareUpload({
    required String pairId,
    required String path,
    required String identityHash,
    required String sourceHash,
    DateTime? sourceModifiedAt,
  }) => SqliteUploadIntents(database).prepareUpload(
    pairId: pairId,
    path: path,
    identityHash: identityHash,
    sourceHash: sourceHash,
    sourceModifiedAt: sourceModifiedAt,
  );

  @override
  Future<bool> hasPendingUpload(String pairId, String path) =>
      SqliteUploadIntents(database).hasPendingUpload(pairId, path);

  @override
  Future<List<String>> pendingUploadPaths(String pairId) =>
      SqliteUploadIntents(database).pendingUploadPaths(pairId);

  @override
  Future<PendingUploadVersion?> pendingUploadVersion(
    String pairId,
    String path,
  ) => SqliteUploadIntents(database).pendingUploadVersion(pairId, path);

  @override
  Future<void> finishUpload({
    required String pairId,
    required String path,
    required String identityHash,
    required String sourceHash,
  }) => SqliteUploadIntents(database).finishUpload(
    pairId: pairId,
    path: path,
    identityHash: identityHash,
    sourceHash: sourceHash,
  );

  @override
  Future<List<PendingLocalDirectory>> pendingLocalDirectories(
    String pairId,
  ) async => (await SqliteLocalDirectoryJournal(database).listPending(pairId))
      .map((row) => PendingLocalDirectory(path: row.path, phase: row.phase))
      .toList(growable: false);

  @override
  Future<List<PendingDownload>> pendingDownloads(String pairId) async =>
      (await SqliteDownloadJournal(database).listPending(pairId))
          .map((row) => PendingDownload(path: row.path, phase: row.phase))
          .toList(growable: false);

  @override
  Future<void> resolvePendingDirectory({
    required String pairId,
    required String path,
    required String localRoot,
    required bool expectAbsent,
    required SyncRunGuard guard,
    required Future<String?> Function(String root, String path) inspect,
  }) async {
    final lease = await guard.tryAcquire(pairId);
    if (lease == null) throw StateError('Sincronizzazione già attiva');
    try {
      final journal = SqliteLocalDirectoryJournal(database);
      final records = (await journal.listPending(
        pairId,
      )).where((row) => row.path == path).toList();
      if (records.length != 1 || records.single.rootId != localRoot) {
        throw StateError('Operazione cartella non disponibile');
      }
      final record = records.single;
      if (expectAbsent && record.phase == 'creating') {
        if (await inspect(localRoot, path) != null) {
          throw StateError('Cartella ancora presente');
        }
        await journal.forgetUncertain(record);
      } else if (!expectAbsent &&
          record.phase == 'created' &&
          record.documentId != null) {
        if (await inspect(localRoot, path) != record.documentId ||
            await inspect(localRoot, path) != record.documentId) {
          throw StateError('Cartella cambiata o non disponibile');
        }
        await journal.complete(record);
      } else {
        throw StateError('Stato cartella cambiato');
      }
    } finally {
      await lease.release();
    }
  }

  @override
  Future<void> cancelPreparedDownload({
    required String pairId,
    required String path,
    required SyncRunGuard guard,
  }) async {
    final lease = await guard.tryAcquire(pairId);
    if (lease == null) throw StateError('Sincronizzazione già attiva');
    try {
      final journal = SqliteDownloadJournal(database);
      final pending = await journal.load(pairId, path);
      if (pending == null) throw StateError('Download non disponibile');
      await journal.cancelPrepared(pending);
    } finally {
      await lease.release();
    }
  }

  @override
  Future<void> forgetUncertainDownload({
    required String pairId,
    required String path,
    required String localRoot,
    required SyncRunGuard guard,
    required Future<bool> Function(String root, String path) isAbsent,
  }) async {
    final lease = await guard.tryAcquire(pairId);
    if (lease == null) throw StateError('Sincronizzazione già attiva');
    try {
      final journal = SqliteDownloadJournal(database);
      final pending = await journal.load(pairId, path);
      if (pending == null ||
          pending.phase != 'creating' ||
          pending.rootId != localRoot) {
        throw StateError('Creazione non disponibile');
      }
      if (!await isAbsent(localRoot, path)) {
        throw StateError('File locale ancora presente');
      }
      await journal.forgetUncertainCreation(pending);
    } finally {
      await lease.release();
    }
  }

  @override
  Future<void> recoverPublishedDownload({
    required String pairId,
    required String path,
    required SyncRunGuard guard,
    required String? Function() currentAccountId,
    required bool Function() permitted,
    required Future<RecoveredFile> Function(PublishedDownload) inspectLocal,
    required Future<RecoveredFile> Function(PublishedDownload) inspectRemote,
  }) =>
      SqliteDownloadRecovery(
        journal: SqliteDownloadJournal(database),
        guard: guard,
      ).run(
        pairId: pairId,
        path: path,
        currentAccountId: currentAccountId,
        permitted: permitted,
        inspectLocal: inspectLocal,
        inspectRemote: inspectRemote,
      );

  static Future<SqliteSyncHistory> open() async {
    final directory = await getDatabasesPath();
    final database = await openDatabase(
      path.join(directory, 'drivesync_history.sqlite'),
      version: 10,
      singleInstance: false,
      onCreate: (db, _) => createSchema(db),
      onUpgrade: (db, oldVersion, newVersion) =>
          upgradeSchema(db, oldVersion, newVersion),
    );
    return SqliteSyncHistory(database);
  }

  static Future<void> createSchema(DatabaseExecutor database) async {
    await createHistorySchema(database);
    await createRunLeaseSchema(database);
    await createDownloadJournalSchema(database);
    await createDownloadSourceSchema(database);
    await createDownloadCreationAttemptSchema(database);
    await addDownloadCreationIdentity(database);
    await createLocalDirectoryCreationSchema(database);
    await createLocalDirectoryAttemptSchema(database);
    await createUploadIntentSchema(database);
    await addUploadSourceTimestamp(database);
  }

  static Future<void> upgradeSchema(
    DatabaseExecutor database,
    int oldVersion, [
    int newVersion = 10,
  ]) async {
    if (oldVersion < 2 && newVersion >= 2) await createRunLeaseSchema(database);
    if (oldVersion < 3 && newVersion >= 3) {
      await createDownloadJournalSchema(database);
    }
    if (oldVersion < 4 && newVersion >= 4) {
      await createDownloadSourceSchema(database);
    }
    if (oldVersion < 5 && newVersion >= 5) {
      await createDownloadCreationAttemptSchema(database);
      // Older creating rows may already have reached the provider. Treat all
      // as attempted; migration must never authorize an automatic retry.
      await database.execute('''
        INSERT INTO download_creation_attempts (operation_id)
        SELECT operation_id FROM download_publications WHERE phase = 'creating'
      ''');
    }
    if (oldVersion < 6 && newVersion >= 6) {
      await addDownloadCreationIdentity(database);
    }
    if (oldVersion < 7 && newVersion >= 7) {
      await createLocalDirectoryCreationSchema(database);
    }
    if (oldVersion < 8 && newVersion >= 8) {
      await createLocalDirectoryAttemptSchema(database);
      // Earlier pending rows might already have reached the provider.
      await database.execute('''
        INSERT INTO local_directory_attempts (operation_id)
        SELECT operation_id FROM local_directory_creations
      ''');
    }
    if (oldVersion < 9 && newVersion >= 9) {
      await createUploadIntentSchema(database);
    }
    if (oldVersion < 10 && newVersion >= 10) {
      await addUploadSourceTimestamp(database);
    }
  }

  static Future<void> addUploadSourceTimestamp(DatabaseExecutor database) =>
      database.execute(
        'ALTER TABLE upload_intents ADD COLUMN source_modified_at_us INTEGER',
      );

  static Future<void> createUploadIntentSchema(DatabaseExecutor database) =>
      database.execute('''
    CREATE TABLE upload_intents (
      pair_id TEXT NOT NULL,
      path TEXT NOT NULL,
      identity_hash TEXT NOT NULL,
      source_hash TEXT NOT NULL,
      PRIMARY KEY (pair_id, path)
    )
  ''');

  static Future<void> createLocalDirectoryAttemptSchema(
    DatabaseExecutor database,
  ) => database.execute(
    'CREATE TABLE local_directory_attempts (operation_id TEXT PRIMARY KEY NOT NULL)',
  );

  static Future<void> createLocalDirectoryCreationSchema(
    DatabaseExecutor database,
  ) => database.execute('''
    CREATE TABLE local_directory_creations (
      pair_id TEXT NOT NULL,
      path TEXT NOT NULL,
      root_id TEXT NOT NULL,
      operation_id TEXT NOT NULL UNIQUE,
      phase TEXT NOT NULL CHECK (phase IN ('creating', 'created')),
      document_id TEXT,
      PRIMARY KEY (pair_id, path),
      CHECK ((phase = 'creating' AND document_id IS NULL)
          OR (phase = 'created' AND document_id IS NOT NULL))
    )
  ''');

  static Future<void> createHistorySchema(DatabaseExecutor database) =>
      database.execute('''
    CREATE TABLE sync_history (
      pair_id TEXT NOT NULL,
      path TEXT NOT NULL,
      local_hash TEXT,
      local_modified INTEGER,
      cloud_hash TEXT,
      cloud_modified INTEGER,
      PRIMARY KEY (pair_id, path),
      CHECK ((local_hash IS NULL) = (local_modified IS NULL)),
      CHECK ((cloud_hash IS NULL) = (cloud_modified IS NULL)),
      CHECK (local_hash IS NOT NULL OR cloud_hash IS NOT NULL)
    )
  ''');

  static Future<void> createRunLeaseSchema(DatabaseExecutor database) =>
      database.execute('''
    CREATE TABLE sync_run_leases (
      slot INTEGER PRIMARY KEY CHECK (slot = 1),
      pair_id TEXT NOT NULL,
      owner_token TEXT NOT NULL,
      started_at INTEGER NOT NULL
    )
  ''');

  static Future<void> createDownloadJournalSchema(DatabaseExecutor database) =>
      database.execute('''
    CREATE TABLE download_publications (
      pair_id TEXT NOT NULL,
      path TEXT NOT NULL,
      operation_id TEXT NOT NULL UNIQUE,
      stage_key TEXT NOT NULL,
      root_id TEXT NOT NULL,
      phase TEXT NOT NULL CHECK (phase IN ('prepared', 'creating', 'created', 'publishing', 'published')),
      document_id TEXT,
      PRIMARY KEY (pair_id, path),
      CHECK ((phase IN ('prepared', 'creating') AND document_id IS NULL)
          OR (phase IN ('created', 'publishing', 'published') AND document_id IS NOT NULL))
    )
  ''');

  static Future<void> createDownloadSourceSchema(DatabaseExecutor database) =>
      database.execute('''
    CREATE TABLE download_publication_sources (
      operation_id TEXT PRIMARY KEY NOT NULL,
      account_id TEXT NOT NULL,
      source_id TEXT NOT NULL,
      source_root TEXT NOT NULL,
      source_parent TEXT NOT NULL,
      fingerprint TEXT NOT NULL,
      size INTEGER NOT NULL CHECK (size >= 0),
      modified INTEGER NOT NULL
    )
  ''');

  static Future<void> createDownloadCreationAttemptSchema(
    DatabaseExecutor database,
  ) => database.execute('''
    CREATE TABLE download_creation_attempts (
      operation_id TEXT PRIMARY KEY NOT NULL
    )
  ''');

  static Future<void> addDownloadCreationIdentity(
    DatabaseExecutor database,
  ) async {
    await database.execute(
      'ALTER TABLE download_creation_attempts ADD COLUMN document_uri TEXT',
    );
    await database.execute(
      'ALTER TABLE download_creation_attempts ADD COLUMN device INTEGER',
    );
    await database.execute(
      'ALTER TABLE download_creation_attempts ADD COLUMN inode INTEGER',
    );
  }

  @override
  Future<Map<String, PreviousVersions>> load(String pairId) async {
    _validatePairId(pairId);
    final rows = await database.query(
      'sync_history',
      where: 'pair_id = ?',
      whereArgs: [pairId],
    );
    final result = <String, PreviousVersions>{};
    for (final row in rows) {
      final storedPath = row['path'];
      if (storedPath is! String) {
        throw const FormatException('Percorso storico non valido');
      }
      _validatePath(storedPath);
      final local = _readVersion(row['local_hash'], row['local_modified']);
      final cloud = _readVersion(row['cloud_hash'], row['cloud_modified']);
      if (local == null && cloud == null) {
        throw const FormatException('Voce storico vuota');
      }
      result[storedPath] = PreviousVersions(local: local, cloud: cloud);
    }
    return result;
  }

  @override
  Future<void> save(
    String pairId,
    Map<String, PreviousVersions> versions,
  ) async {
    _validatePairId(pairId);
    for (final entry in versions.entries) {
      _validatePath(entry.key);
      if (entry.value.local == null && entry.value.cloud == null) {
        throw const FormatException('Voce storico vuota');
      }
      _validateVersion(entry.value.local);
      _validateVersion(entry.value.cloud);
    }
    await database.transaction((transaction) async {
      await transaction.delete(
        'sync_history',
        where: 'pair_id = ?',
        whereArgs: [pairId],
      );
      final batch = transaction.batch();
      for (final entry in versions.entries) {
        final local = entry.value.local;
        final cloud = entry.value.cloud;
        batch.insert('sync_history', {
          'pair_id': pairId,
          'path': entry.key,
          'local_hash': local?.fingerprint,
          'local_modified': local?.modifiedAt.toUtc().microsecondsSinceEpoch,
          'cloud_hash': cloud?.fingerprint,
          'cloud_modified': cloud?.modifiedAt.toUtc().microsecondsSinceEpoch,
        });
      }
      await batch.commit(noResult: true);
    });
  }

  @override
  Future<void> close() => database.close();

  static void _validatePairId(String pairId) {
    if (pairId.isEmpty) throw const FormatException('ID coppia vuoto');
  }

  static void _validatePath(String value) {
    if (value.isEmpty ||
        value.contains(r'\') ||
        value
            .split('/')
            .any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Percorso storico non valido');
    }
  }

  static void _validateVersion(FileVersion? version) {
    if (version != null && version.fingerprint.isEmpty) {
      throw const FormatException('Impronta storica vuota');
    }
  }

  static FileVersion? _readVersion(Object? hash, Object? modified) {
    if (hash == null && modified == null) return null;
    if (hash is! String || hash.isEmpty || modified is! int) {
      throw const FormatException('Versione storica non valida');
    }
    return FileVersion(
      fingerprint: hash,
      modifiedAt: DateTime.fromMicrosecondsSinceEpoch(modified, isUtc: true),
    );
  }
}

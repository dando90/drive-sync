import 'dart:io';

import 'package:crypto/crypto.dart';

import '../ports/new_file_destination.dart';
import 'sqlite_download_journal.dart';

/// Coordinates a direct new-file publication against a capable destination.
/// The caller must hold the global run guard and keep [verifiedSource] private.
/// This prototype is not composed with the Android UI or an Android writer.
/// It does not provide atomic visibility: do not use it as an implementation
/// of DownloadStage.verifyAndCommit until that contract and the UI explicitly
/// account for an incomplete file visible at its final name.
class SqliteNewFilePublication {
  SqliteNewFilePublication({
    required this.journal,
    required NewFileDestination this.destination,
  });

  /// Only for disposable, explicitly selected test data. SAF may race with
  /// other applications; this constructor does not make writes atomic.
  SqliteNewFilePublication.experimental({
    required this.journal,
    required this.destination,
  });
  final SqliteDownloadJournal journal;
  final ExperimentalFileDestination destination;

  Future<void> publish({
    required String pairId,
    required String path,
    required String accountId,
    required File verifiedSource,
    required bool Function() permitted,
    required Future<void> Function() verifyRemote,
  }) async {
    void check() {
      if (!permitted()) throw StateError('Trasferimento non consentito');
    }

    check();
    var pending = await journal.load(pairId, path);
    if (pending == null) throw StateError('Operazione non registrata');
    final source = await journal.loadSource(pending);
    if (source == null || source.accountId != accountId) {
      throw StateError('Identità della sorgente non disponibile');
    }
    final before = await verifiedSource.stat();
    if (await FileSystemEntity.type(verifiedSource.path, followLinks: false) !=
            FileSystemEntityType.file ||
        before.type != FileSystemEntityType.file ||
        before.size != source.size ||
        (await sha256.bind(verifiedSource.openRead()).first).toString() !=
            source.fingerprint) {
      throw StateError('File temporaneo non verificato');
    }
    Future<DestinationFile> inspectOwned() async {
      final current = await destination.inspect(pending!.rootId, pending.path);
      if (current == null ||
          current.id != pending.documentId ||
          current.root != pending.rootId ||
          current.path != pending.path ||
          current.size < 0 ||
          current.size > source.size) {
        throw StateError('File locale non riconoscibile');
      }
      return current;
    }

    await verifyRemote();
    check();
    if (pending.phase == 'prepared') {
      if (await destination.inspect(pending.rootId, pending.path) != null) {
        throw StateError('Esiste già un elemento locale con questo nome');
      }
      check();
      final prepared = pending;
      await journal.advance(current: pending, nextPhase: 'creating');
      final creating = await journal.load(pairId, path);
      if (creating == null ||
          creating.phase != 'creating' ||
          creating.operationId != prepared.operationId ||
          creating.rootId != prepared.rootId ||
          creating.stageKey != prepared.stageKey) {
        throw StateError('Operazione download cambiata');
      }
      pending = creating;
      try {
        check();
      } catch (_) {
        await journal.cancelBeforeCreationDispatch(creating);
        rethrow;
      }
      // If the provider succeeds but its response is lost, the durable state
      // remains 'creating': no further create is attempted automatically.
      final created = await destination.createNew(pending.rootId, pending.path);
      if (created.id.isEmpty ||
          created.root != pending.rootId ||
          created.path != pending.path ||
          created.size != 0) {
        throw StateError('Creazione locale non verificabile');
      }
      await journal.advance(
        current: pending,
        nextPhase: 'created',
        documentId: created.id,
      );
      pending = (await journal.load(pairId, path))!;
    }
    if (pending.phase == 'creating') {
      throw StateError('Creazione locale incerta: recupero manuale necessario');
    }
    if (pending.phase == 'created') {
      final current = await inspectOwned();
      check();
      await destination.appendVerified(current, verifiedSource);
      check();
      final afterSource = await verifiedSource.stat();
      if (afterSource.size != before.size ||
          afterSource.modified != before.modified ||
          (await sha256.bind(verifiedSource.openRead()).first).toString() !=
              source.fingerprint) {
        throw StateError('File temporaneo modificato');
      }
      final written = await inspectOwned();
      if (written.size != source.size ||
          written.version.fingerprint != source.fingerprint) {
        throw StateError('File locale incompleto o modificato');
      }
      await verifyRemote();
      check();
      await journal.advance(current: pending, nextPhase: 'publishing');
      pending = (await journal.load(pairId, path))!;
    }
    if (pending.phase == 'publishing') {
      final written = await inspectOwned();
      if (written.size != source.size ||
          written.version.fingerprint != source.fingerprint) {
        throw StateError('File locale incompleto o modificato');
      }
      await verifyRemote();
      check();
      await journal.advance(current: pending, nextPhase: 'published');
      return;
    }
    if (pending.phase == 'published') {
      final written = await inspectOwned();
      if (written.size != source.size ||
          written.version.fingerprint != source.fingerprint) {
        throw StateError('File locale incompleto o modificato');
      }
      check();
      return;
    }
    throw StateError('Stato download non valido');
  }
}

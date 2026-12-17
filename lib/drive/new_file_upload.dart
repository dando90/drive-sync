import 'dart:convert';
import 'package:crypto/crypto.dart';

import '../sync/run_guard.dart';
import '../sync/storage.dart';
import '../sync/sync_planner.dart';
import '../sync/upload_intent_store.dart';
import 'drive_checksum_resolver.dart';
import 'drive_id_reservations.dart';
import 'drive_lookup.dart';
import 'resumable_upload.dart';

String newUploadIdentity(
  String pairId,
  String accountId,
  String canonicalParent,
  String relativePath,
  String fingerprint,
) =>
    jsonEncode([pairId, accountId, canonicalParent, relativePath, fingerprint]);

class NewUploadResult {
  const NewUploadResult({
    required this.fileId,
    required this.recovered,
    required this.cleanupPending,
  });
  final String fileId;
  final bool recovered;
  final bool cleanupPending;
}

/// First-transfer building block: creates only a previously absent binary file.
/// It never replaces or deletes an existing Drive object. Used by the manual
/// upload flow; the broader synchronization engine remains separate.
class NewFileUpload {
  NewFileUpload({
    required this.guard,
    required this.history,
    required this.lookup,
    required this.ids,
    required this.uploader,
    required this.checksum,
    required this.intents,
  });
  final SyncRunGuard guard;
  final SyncHistory history;
  final DriveLookup lookup;
  final DriveIdReservations ids;
  final ResumableDriveUpload uploader;
  final DriveChecksumResolver checksum;
  final UploadIntentStore intents;

  /// Reconcile an already uploaded old version when the local source changed.
  /// No file is written: the prior common baseline is recorded only after the
  /// reserved Drive object and the still-present local file are verified.
  Future<NewUploadResult> recoverUploadedVersion({
    required String pairId,
    required String expectedAccountId,
    required String? Function() currentAccountId,
    required String parentId,
    required String relativePath,
    required bool Function() networkPermitted,
    required Future<bool> Function() verifyParent,
    required Future<FileVersion?> Function() verifyLocal,
  }) async {
    bool allowed() =>
        networkPermitted() &&
        expectedAccountId.isNotEmpty &&
        currentAccountId() == expectedAccountId;
    if (!allowed()) throw StateError('Rete o account non consentiti');
    final lease = await guard.tryAcquire(pairId);
    if (lease == null) throw StateError('Sincronizzazione già attiva');
    try {
      final pending = await intents.pendingUploadVersion(pairId, relativePath);
      if (pending == null ||
          pending.sourceModifiedAt == null ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(pending.sourceHash)) {
        throw StateError('Versione originale non disponibile per il recupero');
      }
      if ((await history.load(pairId)).containsKey(relativePath)) {
        throw StateError('Il file è già presente nello storico');
      }
      final current = await verifyLocal();
      if (current == null || !allowed()) {
        throw StateError('File locale non disponibile per il recupero');
      }
      final parent = await lookup.canonicalFolderId(parentId);
      if (!allowed() || !await verifyParent() || !allowed()) {
        throw StateError('Cartella Drive o account non disponibili');
      }
      final identity = newUploadIdentity(
        pairId,
        expectedAccountId,
        parent,
        relativePath,
        pending.sourceHash,
      );
      if (sha256.convert(utf8.encode(identity)).toString() !=
          pending.identityHash) {
        throw StateError('Identità del caricamento non corrispondente');
      }
      final id = await ids.findReserved(identity);
      if (id == null) throw StateError('ID del caricamento non disponibile');
      final name = relativePath.split('/').last;
      final matches = await lookup.findByName(parent, name);
      if (matches.length != 1 || matches.single.id != id) {
        throw StateError('File Drive non disponibile o nome ambiguo');
      }
      final remote = await lookup.verifyIdentity(
        fileId: id,
        parentId: parent,
        name: name,
      );
      final digest = await checksum.resolve(remote, networkPermitted: allowed);
      if (digest != pending.sourceHash) {
        throw StateError('Contenuto Drive cambiato');
      }
      final remoteAgain = await lookup.verifyIdentity(
        fileId: id,
        parentId: parent,
        name: name,
      );
      if (remoteAgain.size != remote.size ||
          !remoteAgain.modifiedAt.isAtSameMomentAs(remote.modifiedAt) ||
          (remoteAgain.sha256 != null &&
              remoteAgain.sha256!.toLowerCase() != digest)) {
        throw StateError('File Drive cambiato durante il recupero');
      }
      final finalMatches = await lookup.findByName(parent, name);
      if (finalMatches.length != 1 || finalMatches.single.id != id) {
        throw StateError('Nome Drive diventato ambiguo');
      }
      final again = await verifyLocal();
      if (again == null ||
          again.fingerprint != current.fingerprint ||
          !again.modifiedAt.isAtSameMomentAs(current.modifiedAt) ||
          !allowed() ||
          !await verifyParent() ||
          !allowed()) {
        throw StateError('File locale o cartella cambiati durante il recupero');
      }
      final saved = await history.load(pairId);
      if (!allowed() || saved.containsKey(relativePath)) {
        throw StateError('Storico o account cambiati durante il recupero');
      }
      saved[relativePath] = PreviousVersions(
        local: FileVersion(
          fingerprint: pending.sourceHash,
          modifiedAt: pending.sourceModifiedAt!,
        ),
        cloud: FileVersion(
          fingerprint: digest,
          modifiedAt: remoteAgain.modifiedAt,
        ),
      );
      await history.save(pairId, saved);
      var cleanupPending = false;
      try {
        await uploader.sessions.remove(identity);
      } catch (_) {
        cleanupPending = true;
      }
      try {
        await ids.release(identity);
      } catch (_) {
        cleanupPending = true;
      }
      if (!cleanupPending) {
        try {
          await intents.finishUpload(
            pairId: pairId,
            path: relativePath,
            identityHash: pending.identityHash,
            sourceHash: pending.sourceHash,
          );
        } catch (_) {
          cleanupPending = true;
        }
      }
      return NewUploadResult(
        fileId: id,
        recovered: true,
        cleanupPending: cleanupPending,
      );
    } finally {
      await lease.release();
    }
  }

  /// Complete only the local cleanup of an upload already recorded as
  /// successful. Never creates, overwrites or removes a Drive file.
  Future<void> recoverCompletedCleanup({
    required String pairId,
    required String expectedAccountId,
    required String? Function() currentAccountId,
    required String parentId,
    required String relativePath,
    required bool Function() networkPermitted,
    required Future<bool> Function() verifyParent,
  }) async {
    bool allowed() =>
        networkPermitted() &&
        expectedAccountId.isNotEmpty &&
        currentAccountId() == expectedAccountId;
    if (!allowed()) throw StateError('Rete o account non consentiti');
    final lease = await guard.tryAcquire(pairId);
    if (lease == null) throw StateError('Sincronizzazione già attiva');
    try {
      final previous = (await history.load(pairId))[relativePath];
      final local = previous?.local;
      final cloud = previous?.cloud;
      if (local == null ||
          cloud == null ||
          local.fingerprint != cloud.fingerprint ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(local.fingerprint) ||
          !await intents.hasPendingUpload(pairId, relativePath)) {
        throw StateError('Pulizia non disponibile per questo caricamento');
      }
      if (!allowed()) throw StateError('Rete o account non consentiti');
      final parent = await lookup.canonicalFolderId(parentId);
      if (!allowed() || !await verifyParent() || !allowed()) {
        throw StateError('Cartella Drive o account non disponibili');
      }
      final identity = newUploadIdentity(
        pairId,
        expectedAccountId,
        parent,
        relativePath,
        local.fingerprint,
      );
      final identityHash = sha256.convert(utf8.encode(identity)).toString();
      // Under the pair lease this verifies the exact existing intent. It does
      // not allocate a new Drive ID or make a remote mutation.
      await intents.prepareUpload(
        pairId: pairId,
        path: relativePath,
        identityHash: identityHash,
        sourceHash: local.fingerprint,
      );
      if (!allowed()) throw StateError('Rete o account non consentiti');
      await uploader.sessions.remove(identity);
      await ids.release(identity);
      await intents.finishUpload(
        pairId: pairId,
        path: relativePath,
        identityHash: identityHash,
        sourceHash: local.fingerprint,
      );
    } finally {
      await lease.release();
    }
  }

  Future<NewUploadResult> run({
    required String pairId,
    required String expectedAccountId,
    required String? Function() currentAccountId,
    required String parentId,
    required String relativePath,
    required FileVersion expectedLocal,
    required UploadSource source,
    required Future<FileVersion?> Function() verifyLocal,
    Future<bool> Function()? verifyParent,
    void Function(int sent, int total)? onProgress,
    required bool Function() networkPermitted,
  }) async {
    if (pairId.isEmpty ||
        expectedAccountId.isEmpty ||
        expectedAccountId != currentAccountId()) {
      throw StateError('Account Google non corrispondente alla coppia');
    }
    bool allowed() =>
        networkPermitted() && currentAccountId() == expectedAccountId;
    final parts = relativePath.split('/');
    if (relativePath.isEmpty ||
        relativePath.contains(r'\') ||
        parts.any((p) => p.isEmpty || p == '.' || p == '..')) {
      throw const FormatException('Percorso locale non valido');
    }
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(expectedLocal.fingerprint) ||
        source.length < 0 ||
        (source.length == 0 &&
            expectedLocal.fingerprint !=
                'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855')) {
      throw const FormatException('File non supportato o impronta non valida');
    }
    if (!allowed()) throw StateError('Rete o account non consentiti');
    final lease = await guard.tryAcquire(pairId);
    if (lease == null) {
      throw StateError(
        'Un’altra sincronizzazione è già attiva o richiede recupero',
      );
    }
    try {
      final previous = await history.load(pairId);
      if (previous.containsKey(relativePath)) {
        throw StateError(
          'Il file è già presente nello storico: usare la sincronizzazione completa',
        );
      }
      final initialLocal = await verifyLocal();
      if (initialLocal == null ||
          initialLocal.fingerprint != expectedLocal.fingerprint) {
        throw StateError('Il file locale è cambiato prima del trasferimento');
      }
      if (!allowed()) throw StateError('Rete o account non consentiti');
      final canonicalParent = await lookup.canonicalFolderId(parentId);
      if (verifyParent != null && !await verifyParent()) {
        throw StateError('Percorso della cartella Drive cambiato');
      }
      final name = parts.last;
      final identity = newUploadIdentity(
        pairId,
        expectedAccountId,
        canonicalParent,
        relativePath,
        expectedLocal.fingerprint,
      );
      final identityHash = sha256.convert(utf8.encode(identity)).toString();
      if (await intents.hasPendingUpload(pairId, relativePath)) {
        await intents.prepareUpload(
          pairId: pairId,
          path: relativePath,
          identityHash: identityHash,
          sourceHash: expectedLocal.fingerprint,
        );
      }
      if (!allowed()) throw StateError('Rete o account non consentiti');
      final fileId = await ids.reserve(identity, networkPermitted: allowed);
      final before = await lookup.findByName(canonicalParent, name);
      if (before.any((entry) => entry.id != fileId) || before.length > 1) {
        throw StateError('Esiste già un elemento Drive con questo nome');
      }
      await intents.prepareUpload(
        pairId: pairId,
        path: relativePath,
        identityHash: identityHash,
        sourceHash: expectedLocal.fingerprint,
        sourceModifiedAt: initialLocal.modifiedAt,
      );
      if (!allowed()) throw StateError('Rete o account non consentiti');
      var recovered = before.isNotEmpty;
      if (!recovered) {
        Future<void> transfer() async {
          await uploader.upload(
            key: identity,
            name: name,
            parentId: canonicalParent,
            newFileId: fileId,
            source: source,
            networkPermitted: allowed,
            onProgress: onProgress,
          );
        }

        try {
          await transfer();
        } on ExpiredUploadSession {
          if (!allowed()) throw StateError('Rete o account non consentiti');
          final now = await lookup.findByName(canonicalParent, name);
          if (now.length > 1 || now.any((entry) => entry.id != fileId)) {
            throw StateError('Esiste già un elemento Drive con questo nome');
          }
          if (now.isNotEmpty) {
            recovered = true;
          } else {
            final currentLocal = await verifyLocal();
            if (currentLocal == null ||
                currentLocal.fingerprint != expectedLocal.fingerprint) {
              throw StateError(
                'Il file locale è cambiato prima del trasferimento',
              );
            }
            if (verifyParent != null && !await verifyParent()) {
              throw StateError('Percorso della cartella Drive cambiato');
            }
            if (!allowed()) throw StateError('Rete o account non consentiti');
            // Reuse the same reserved ID. Drive rejects an already-used ID;
            // never allocate a replacement after an ambiguous response.
            await uploader.sessions.remove(identity);
            await transfer();
          }
        }
      }
      final after = await lookup.findByName(canonicalParent, name);
      if (after.length != 1 || after.single.id != fileId) {
        throw StateError('Collisione o verifica del nome Drive non riuscita');
      }
      final remote = await lookup.verifyIdentity(
        fileId: fileId,
        parentId: canonicalParent,
        name: name,
      );
      if (remote.size != source.length) {
        throw StateError('Dimensione del file Drive non corrispondente');
      }
      final digest = await checksum.resolve(remote, networkPermitted: allowed);
      if (digest != expectedLocal.fingerprint) {
        throw StateError(
          'Il contenuto su Drive non coincide: verifica manuale necessaria',
        );
      }
      final finalLocal = await verifyLocal();
      if (finalLocal == null ||
          finalLocal.fingerprint != expectedLocal.fingerprint) {
        throw StateError('Il file locale è cambiato durante il trasferimento');
      }
      if (verifyParent != null && !await verifyParent()) {
        throw StateError('Percorso della cartella Drive cambiato');
      }
      if (!allowed()) throw StateError('Rete o account non consentiti');
      final current = await history.load(pairId);
      if (!allowed()) throw StateError('Rete o account non consentiti');
      if (current.containsKey(relativePath)) {
        throw StateError('Lo storico è cambiato durante il trasferimento');
      }
      current[relativePath] = PreviousVersions(
        local: finalLocal,
        cloud: FileVersion(fingerprint: digest, modifiedAt: remote.modifiedAt),
      );
      await history.save(pairId, current);
      var cleanupPending = false;
      try {
        await uploader.sessions.remove(identity);
      } catch (_) {
        cleanupPending = true;
      }
      try {
        await ids.release(identity);
      } catch (_) {
        // The baseline is already durable; leaving the reservation is safe.
        cleanupPending = true;
      }
      if (!cleanupPending) {
        try {
          await intents.finishUpload(
            pairId: pairId,
            path: relativePath,
            identityHash: identityHash,
            sourceHash: expectedLocal.fingerprint,
          );
        } catch (_) {
          cleanupPending = true;
        }
      }
      return NewUploadResult(
        fileId: fileId,
        recovered: recovered,
        cleanupPending: cleanupPending,
      );
    } finally {
      await lease.release();
    }
  }
}

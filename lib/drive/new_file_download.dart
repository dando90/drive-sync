import '../sync/run_guard.dart';
import '../sync/storage.dart';
import '../sync/sync_planner.dart';
import 'drive_checksum_resolver.dart';
import 'drive_download.dart';
import 'drive_lookup.dart';

/// A new-file-only download coordinator; not connected to the application.
/// The stage publisher MUST atomically refuse replacement and be recoverable.
/// inspectLocal must throw on permission loss, ambiguous names or directories;
/// null means a confirmed absence, not an incomplete scan.
class NewFileDownload {
  NewFileDownload({
    required this.guard,
    required this.history,
    required this.lookup,
    required this.checksum,
    required this.downloader,
  });
  final SyncRunGuard guard;
  final SyncHistory history;
  final DriveLookup lookup;
  final DriveChecksumResolver checksum;
  final DriveDownload downloader;

  Future<void> run({
    required String pairId,
    required String expectedAccountId,
    required String currentAccountId,
    required String parentId,
    required String fileId,
    required String relativePath,
    required FileVersion expectedRemote,
    required int expectedSize,
    required DownloadStage stage,
    required bool Function() networkPermitted,
    required Future<FileVersion?> Function() inspectLocal,
    Future<bool> Function()? verifyParent,
  }) async {
    if (pairId.isEmpty ||
        expectedAccountId.isEmpty ||
        expectedAccountId != currentAccountId) {
      throw StateError('Account Google non corrispondente alla coppia');
    }
    final parts = relativePath.split('/');
    if (relativePath.contains(r'\') ||
        parts.any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Percorso locale non valido');
    }
    if (parts.length > 1 && verifyParent == null) {
      throw StateError('Verifica del percorso Drive necessaria');
    }
    if (!networkPermitted()) throw StateError('Rete non consentita');
    final lease = await guard.tryAcquire(pairId);
    if (lease == null) {
      throw StateError(
        'Un’altra sincronizzazione è già attiva o richiede recupero',
      );
    }
    try {
      final previous = await history.load(pairId);
      if (previous.containsKey(relativePath)) {
        throw StateError('File già presente nello storico');
      }
      if (await inspectLocal() != null) {
        throw StateError('Esiste già un elemento locale con questo nome');
      }
      final parent = await lookup.canonicalFolderId(parentId);
      Future<void> verifyRemote() async {
        if (verifyParent != null && !await verifyParent()) {
          throw StateError('Percorso della cartella Drive cambiato');
        }
        final matches = await lookup.findByName(parent, parts.last);
        if (matches.length != 1 || matches.single.id != fileId) {
          throw StateError('Identità Drive cambiata o ambigua');
        }
        final file = await lookup.verifyIdentity(
          fileId: fileId,
          parentId: parent,
          name: parts.last,
        );
        if (file.size != expectedSize ||
            !file.modifiedAt.isAtSameMomentAs(expectedRemote.modifiedAt)) {
          throw StateError('File Drive modificato');
        }
        final hash = await checksum.resolve(
          file,
          networkPermitted: networkPermitted,
        );
        if (hash != expectedRemote.fingerprint) {
          throw StateError('File Drive modificato');
        }
      }

      await verifyRemote();
      await downloader.download(
        fileId: fileId,
        expectedSize: expectedSize,
        sha256: expectedRemote.fingerprint,
        stage: stage,
        networkPermitted: networkPermitted,
        verifyRemote: verifyRemote,
      );
      final local = await inspectLocal();
      if (local == null || local.fingerprint != expectedRemote.fingerprint) {
        throw StateError('Verifica file locale non riuscita');
      }
      await verifyRemote();
      if (!networkPermitted()) throw StateError('Rete non consentita');
      final current = await history.load(pairId);
      if (current.containsKey(relativePath)) {
        throw StateError('Lo storico è cambiato durante il trasferimento');
      }
      current[relativePath] = PreviousVersions(
        local: local,
        cloud: expectedRemote,
      );
      await history.save(pairId, current);
    } finally {
      await lease.release();
    }
  }
}

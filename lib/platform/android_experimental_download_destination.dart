import 'dart:io';

import '../ports/new_file_destination.dart';
import '../sync/run_guard.dart';
import 'android_download_target.dart';
import 'android_foreground_guard.dart';
import 'android_tree_scanner.dart';
import 'sqlite_download_journal.dart';

/// Experimental bridge for the system external-storage provider. It does not
/// implement NewFileDestination: SAF does not establish that its creation is
/// atomic with respect to other apps. Callers must retain the journal and must
/// not retry an uncertain create. Incomplete files can be visible.
class AndroidExperimentalDownloadDestination
    implements ExperimentalFileDestination {
  AndroidExperimentalDownloadDestination({
    required this.pairId,
    required this.lease,
    required this.journal,
    required this.scanner,
    required this.permitted,
    AndroidDownloadTargetInspector? targetInspector,
  }) : _targetInspector = targetInspector ?? AndroidDownloadTargetInspector();

  final String pairId;
  final SyncRunLease lease;
  final SqliteDownloadJournal journal;
  final AndroidTreeScanner scanner;
  final bool Function() permitted;
  final AndroidDownloadTargetInspector _targetInspector;

  void _check() {
    if (!permitted()) throw StateError('Trasferimento non consentito');
  }

  @override
  Future<DestinationFile?> inspect(String root, String path) async {
    _check();
    final file = await scanner.inspectRelativeFileIfPresent(root, path);
    _check();
    if (file == null) {
      // The scanner can report an absent nested file even when an ancestor is
      // missing. Resolve the parent before recording any creation intent.
      final target = await _targetInspector.inspect(root, path);
      _check();
      if (target.exists) throw StateError('Destinazione locale cambiata');
      return null;
    }
    return DestinationFile(
      id: file.uri,
      root: root,
      path: path,
      size: file.size,
      version: file.version,
    );
  }

  @override
  Future<DestinationFile> createNew(String root, String path) async {
    final pending = await journal.load(pairId, path);
    if (pending == null || pending.rootId != root) {
      throw StateError('Operazione download cambiata');
    }
    return create(pending);
  }

  @override
  Future<void> appendVerified(DestinationFile file, File verifiedSource) async {
    final pending = await journal.load(pairId, file.path);
    if (pending == null ||
        pending.rootId != file.root ||
        pending.documentId != file.id) {
      throw StateError('Operazione download cambiata');
    }
    // The native bridge independently opens and hashes the private stage
    // identified by this operation. It does not trust a caller-supplied path.
    await append(pending);
  }

  Future<DestinationFile> create(DownloadPublication pending) async {
    _check();
    final current = await journal.load(pairId, pending.path);
    if (current == null ||
        current.phase != 'creating' ||
        current.documentId != null ||
        current.operationId != pending.operationId ||
        current.rootId != pending.rootId ||
        current.stageKey != pending.stageKey ||
        pending.pairId != pairId) {
      throw StateError('Operazione download cambiata');
    }
    final source = await journal.loadSource(current);
    if (source == null) throw StateError('Sorgente download non disponibile');
    _check();
    final created = await requireAndroidRunLease(lease).createExperimental(
      path: current.path,
      operationId: current.operationId,
      expectedRoot: current.rootId,
      expectedSize: source.size,
    );
    // A failure from this point is uncertain. Do not retry creation.
    final file = await inspect(current.rootId, current.path);
    if (file == null || file.id != created.uri || file.size != 0) {
      throw StateError('Documento creato non verificabile');
    }
    return file;
  }

  Future<DestinationFile> append(DownloadPublication pending) async {
    _check();
    final current = await journal.load(pairId, pending.path);
    if (current == null ||
        current.phase != 'created' ||
        current.documentId == null ||
        current.operationId != pending.operationId ||
        current.rootId != pending.rootId ||
        current.stageKey != pending.stageKey ||
        current.documentId != pending.documentId ||
        pending.pairId != pairId) {
      throw StateError('Operazione download cambiata');
    }
    final source = await journal.loadSource(current);
    if (source == null) throw StateError('Sorgente download non disponibile');
    final before = await inspect(current.rootId, current.path);
    if (before == null ||
        before.id != current.documentId ||
        before.size > source.size) {
      throw StateError('File locale non riconoscibile');
    }
    await requireAndroidRunLease(lease).appendAllExperimental(
      path: current.path,
      operationId: current.operationId,
      offset: before.size,
      expectedSize: source.size,
      permitted: permitted,
    );
    final after = await inspect(current.rootId, current.path);
    if (after == null ||
        after.id != current.documentId ||
        after.size != source.size ||
        after.version.fingerprint != source.fingerprint) {
      throw StateError('File locale incompleto o modificato');
    }
    return after;
  }
}

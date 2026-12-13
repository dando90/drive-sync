import '../sync/recover_published_download.dart';
import '../sync/sync_planner.dart';
import 'drive_checksum_resolver.dart';
import 'drive_folder_path.dart';
import 'drive_lookup.dart';

/// Re-checks the configured folder chain, exact name, ID, version and content.
class DriveRecoveryInspector {
  DriveRecoveryInspector({
    required this.lookup,
    required this.checksum,
    required this.permitted,
  });
  final DriveLookup lookup;
  final DriveChecksumResolver checksum;
  final bool Function() permitted;

  Future<RecoveredFile> inspect(PublishedDownload record) => inspectSource(
    path: record.path,
    root: record.remoteRoot,
    parentId: record.remoteParent,
    fileId: record.remoteId,
  );

  Future<RecoveredFile> inspectSource({
    required String path,
    required String root,
    required String parentId,
    required String fileId,
  }) async {
    final parts = path.split('/');
    if (path.contains(r'\') ||
        parts.any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Percorso Drive non valido');
    }
    final parent = await DriveFolderPath(lookup).resolveVerified(
      rootId: root,
      relativePath: parts.take(parts.length - 1).join('/'),
      networkPermitted: permitted,
    );
    if (parent == null || parent != parentId) {
      throw StateError('Percorso Drive cambiato');
    }
    final matches = await lookup.findByName(parent, parts.last);
    if (matches.length != 1 || matches.single.id != fileId) {
      throw StateError('File Drive ambiguo o cambiato');
    }
    final file = await lookup.verifyIdentity(
      fileId: fileId,
      parentId: parent,
      name: parts.last,
    );
    final digest = await checksum.resolve(file, networkPermitted: permitted);
    final finalParent = await DriveFolderPath(lookup).resolveVerified(
      rootId: root,
      relativePath: parts.take(parts.length - 1).join('/'),
      networkPermitted: permitted,
    );
    if (finalParent != parent) {
      throw StateError('Percorso Drive cambiato durante la verifica');
    }
    final finalMatches = await lookup.findByName(parent, parts.last);
    if (finalMatches.length != 1 || finalMatches.single.id != fileId) {
      throw StateError('File Drive ambiguo o cambiato durante la verifica');
    }
    return RecoveredFile(
      id: file.id,
      size: file.size,
      version: FileVersion(fingerprint: digest, modifiedAt: file.modifiedAt),
    );
  }
}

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

  Future<RecoveredFile> inspect(PublishedDownload record) async {
    final parts = record.path.split('/');
    if (record.path.contains(r'\') ||
        parts.any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Percorso Drive non valido');
    }
    final parent = await DriveFolderPath(lookup).resolve(
      rootId: record.remoteRoot,
      relativePath: parts.take(parts.length - 1).join('/'),
      networkPermitted: permitted,
    );
    if (parent == null || parent != record.remoteParent) {
      throw StateError('Percorso Drive cambiato');
    }
    final matches = await lookup.findByName(parent, parts.last);
    if (matches.length != 1 || matches.single.id != record.remoteId) {
      throw StateError('File Drive ambiguo o cambiato');
    }
    final file = await lookup.verifyIdentity(
      fileId: record.remoteId,
      parentId: parent,
      name: parts.last,
    );
    final digest = await checksum.resolve(file, networkPermitted: permitted);
    return RecoveredFile(
      id: file.id,
      size: file.size,
      version: FileVersion(fingerprint: digest, modifiedAt: file.modifiedAt),
    );
  }
}

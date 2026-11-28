import 'drive_folder_creator.dart';
import 'drive_lookup.dart';

/// Resolves an existing folder chain without creating or modifying anything.
/// Returns null when a component is absent; ambiguous names are errors.
class DriveFolderPath {
  DriveFolderPath(this.lookup);
  final DriveLookup lookup;

  Future<String?> resolve({
    required String rootId,
    required String relativePath,
    required bool Function() networkPermitted,
  }) async {
    if (relativePath.isEmpty) {
      if (!networkPermitted()) throw StateError('Rete non consentita');
      return lookup.canonicalFolderId(rootId);
    }
    final parts = relativePath.split('/');
    if (relativePath.contains(r'\') ||
        parts.any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Percorso cartella non valido');
    }
    if (!networkPermitted()) throw StateError('Rete non consentita');
    var parent = await lookup.canonicalFolderId(rootId);
    for (final part in parts) {
      if (!networkPermitted()) throw StateError('Rete non consentita');
      final matches = await lookup.findByName(parent, part);
      if (matches.isEmpty) return null;
      if (matches.length != 1 ||
          matches.single.mimeType != DriveFolderCreator.folderMime) {
        throw StateError('Percorso Drive ambiguo o non è una cartella');
      }
      final child = matches.single.id;
      await lookup.verifyFolderIdentity(
        folderId: child,
        parentId: parent,
        name: part,
      );
      parent = child;
    }
    if (!networkPermitted()) throw StateError('Rete non consentita');
    return parent;
  }
}

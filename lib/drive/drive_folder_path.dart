import 'drive_folder_creator.dart';
import 'drive_lookup.dart';
import 'drive_folder_verifier.dart';

/// Resolves an existing folder chain without creating or modifying anything.
/// Returns null when a component is absent; ambiguous names are errors.
class DriveFolderPath {
  DriveFolderPath(this.lookup);
  final DriveLookup lookup;

  /// Confirms the configured root is still a live folder before resolving the
  /// path. A children listing alone cannot prove that the root is accessible.
  Future<String?> resolveVerified({
    required String rootId,
    required String relativePath,
    required bool Function() networkPermitted,
  }) async {
    final root = await DriveFolderVerifier(
      client: lookup.client,
      headers: lookup.headers,
      permitted: networkPermitted,
    ).verify(rootId);
    return resolve(
      rootId: root,
      relativePath: relativePath,
      networkPermitted: networkPermitted,
    );
  }

  /// Verify the selected root before creation and re-check the complete path
  /// afterwards. A failure can still mean that a folder was created on Drive.
  Future<String> ensureVerified({
    required String rootId,
    required String relativePath,
    required bool Function() networkPermitted,
    required Future<String> Function(String parentId, String name) ensureFolder,
  }) async {
    final root = await resolveVerified(
      rootId: rootId,
      relativePath: '',
      networkPermitted: networkPermitted,
    );
    if (root == null) throw StateError('Cartella Drive non disponibile');
    final created = await ensure(
      rootId: root,
      relativePath: relativePath,
      networkPermitted: networkPermitted,
      ensureFolder: ensureFolder,
    );
    final checked = await resolveVerified(
      rootId: rootId,
      relativePath: '',
      networkPermitted: networkPermitted,
    );
    if (checked != root) throw StateError('Cartella Drive cambiata');
    return created;
  }

  Future<String> ensure({
    required String rootId,
    required String relativePath,
    required bool Function() networkPermitted,
    required Future<String> Function(String parentId, String name) ensureFolder,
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
    for (final name in parts) {
      if (!networkPermitted()) throw StateError('Rete non consentita');
      parent = await ensureFolder(parent, name);
    }
    if (!networkPermitted()) throw StateError('Rete non consentita');
    final verified = await resolve(
      rootId: rootId,
      relativePath: relativePath,
      networkPermitted: networkPermitted,
    );
    if (verified != parent) {
      throw StateError('Percorso Drive cambiato durante la creazione');
    }
    return parent;
  }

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

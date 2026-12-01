import 'storage.dart';

/// A read-only local recheck precedes each remote directory creation.
class EmptyDirectoryUpload {
  const EmptyDirectoryUpload();

  Future<void> run({
    required String path,
    required Future<LocalSnapshot> Function() scan,
    required bool Function() permitted,
    required Future<void> Function(String path) create,
  }) async {
    if (path.contains(r'\') ||
        path
            .split('/')
            .any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Percorso cartella non valido');
    }
    if (!permitted()) throw StateError('Rete non consentita');
    final snapshot = await scan();
    final count = snapshot.directories
        .where((directory) => directory == path)
        .length;
    if (count != 1 ||
        snapshot.files.any(
          (file) => file.path == path || file.path.startsWith('$path/'),
        ) ||
        snapshot.directories.any(
          (directory) => directory.startsWith('$path/'),
        )) {
      throw StateError(
        'La cartella non è più vuota o non è disponibile: ricalcola l’anteprima',
      );
    }
    if (!permitted()) throw StateError('Rete non consentita');
    await create(path);
  }
}

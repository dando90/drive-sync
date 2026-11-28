/// User-facing labels are descriptive only and are never used for file access.
String localFolderLabel(String treeUri) {
  final uri = Uri.tryParse(treeUri);
  if (uri?.scheme == 'content' &&
      uri?.host == 'com.android.externalstorage.documents') {
    final segments = uri!.pathSegments;
    final index = segments.indexOf('tree');
    if (index >= 0 && index + 1 < segments.length) {
      final id = segments[index + 1];
      final separator = id.indexOf(':');
      if (separator > 0 && separator + 1 < id.length) {
        final volume = id.substring(0, separator);
        final path = id.substring(separator + 1);
        final prefix = volume == 'primary'
            ? 'Memoria interna'
            : 'Archivio esterno';
        return '$prefix / ${path.replaceAll('/', ' / ')}';
      }
    }
  }
  return 'Cartella locale selezionata';
}

String driveFolderLabel(String id, String? label) =>
    label ??
    (id == 'root'
        ? 'Il mio Drive'
        : 'Nome non disponibile: riseleziona la cartella');

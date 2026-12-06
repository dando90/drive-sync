/// Drive may return a successful HTTP response with incomplete search results.
/// A missing flag is accepted because it is optional in the API response.
void requireCompleteDriveSearch(Map<String, dynamic> page) {
  final incomplete = page['incompleteSearch'];
  if (page.containsKey('incompleteSearch') && incomplete is! bool) {
    throw const FormatException('Stato ricerca Drive non valido');
  }
  if (incomplete == true) throw StateError('Ricerca Drive incompleta');
}

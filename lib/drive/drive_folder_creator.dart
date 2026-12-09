import 'dart:convert';

import 'package:http/http.dart' as http;

import '../sync/run_guard.dart';
import 'drive_id_reservations.dart';
import 'drive_lookup.dart';

/// Creates or reuses a single folder for the manual upload flow.
/// A stable reserved ID prevents retrying a lost response with a different ID.
class DriveFolderCreator {
  DriveFolderCreator({
    required this.client,
    required this.headers,
    required this.lookup,
    required this.ids,
    required this.guard,
  });
  final http.Client client;
  final Future<Map<String, String>> Function() headers;
  final DriveLookup lookup;
  final DriveIdReservations ids;
  final SyncRunGuard guard;
  static const folderMime = 'application/vnd.google-apps.folder';

  Future<String> ensureFolder({
    required String pairId,
    required String expectedAccountId,
    required String currentAccountId,
    required String parentId,
    required String name,
    required bool Function() networkPermitted,
  }) async {
    if (pairId.isEmpty ||
        expectedAccountId.isEmpty ||
        expectedAccountId != currentAccountId) {
      throw StateError('Account Google non corrispondente alla coppia');
    }
    if (name.isEmpty ||
        name == '.' ||
        name == '..' ||
        name.contains('/') ||
        name.contains(r'\')) {
      throw const FormatException('Nome cartella non valido');
    }
    void checkNetwork() {
      if (!networkPermitted()) throw StateError('Rete non consentita');
    }

    checkNetwork();
    final lease = await guard.tryAcquire(pairId);
    if (lease == null) {
      throw StateError(
        'Un’altra sincronizzazione è già attiva o richiede recupero',
      );
    }
    try {
      final parent = await lookup.canonicalFolderId(parentId);
      final identity = jsonEncode([
        'folder',
        pairId,
        expectedAccountId,
        parent,
        name,
      ]);
      var reserved = await ids.findReserved(identity);
      var matches = await lookup.findByName(parent, name);
      if (matches.length > 1 ||
          (matches.isNotEmpty && matches.single.mimeType != folderMime)) {
        throw StateError('Esiste un elemento ambiguo con questo nome');
      }
      if (matches.isNotEmpty &&
          reserved != null &&
          matches.single.id != reserved) {
        throw StateError(
          'La cartella trovata non corrisponde alla prenotazione',
        );
      }
      if (matches.isEmpty) {
        reserved ??= await ids.reserve(
          identity,
          networkPermitted: networkPermitted,
        );
        checkNetwork();
        final requestHeaders = await headers();
        checkNetwork();
        final response = await client.post(
          Uri.https('www.googleapis.com', '/drive/v3/files', {'fields': 'id'}),
          headers: {
            ...requestHeaders,
            'Content-Type': 'application/json; charset=UTF-8',
          },
          body: jsonEncode({
            'id': reserved,
            'name': name,
            'mimeType': folderMime,
            'parents': [parent],
          }),
        );
        if (response.statusCode != 200 &&
            response.statusCode != 201 &&
            response.statusCode != 409) {
          throw StateError(
            'Creazione cartella Drive fallita (HTTP ${response.statusCode})',
          );
        }
        checkNetwork();
        matches = await lookup.findByName(parent, name);
        if (matches.length != 1 ||
            matches.single.id != reserved ||
            matches.single.mimeType != folderMime) {
          throw StateError('Collisione o verifica cartella Drive non riuscita');
        }
      }
      final folderId = matches.single.id;
      await lookup.verifyFolderIdentity(
        folderId: folderId,
        parentId: parent,
        name: name,
      );
      checkNetwork();
      if (reserved != null) await ids.release(identity);
      return folderId;
    } finally {
      await lease.release();
    }
  }
}

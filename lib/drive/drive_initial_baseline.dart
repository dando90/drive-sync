import 'package:http/http.dart' as http;

import '../platform/local_folder_snapshot_source.dart';
import '../ports/drive_auth.dart';
import '../ports/local_folders.dart';
import '../ports/secret_vault.dart';
import '../sync/initial_baseline.dart';
import '../sync/run_guard.dart';
import '../sync/storage.dart';
import '../sync/upload_intent_store.dart';
import 'drive_checksum_resolver.dart';
import 'drive_inventory.dart';
import 'drive_lookup.dart';
import 'drive_folder_path.dart';
import 'drive_id_reservations.dart';
import 'new_file_upload.dart';
import 'drive_snapshot_source.dart';

class PendingUploadRecovery extends StateError {
  PendingUploadRecovery() : super('Un caricamento richiede recupero');
}

/// Composes the read-only local/Drive scans with durable history. This does not
/// transfer, replace or delete files; callers must use an abortable client and
/// the same cross-process guard as all other operations on the pair.
class DriveInitialBaseline {
  DriveInitialBaseline({
    required this.client,
    required this.auth,
    required this.local,
    required this.history,
    required this.guard,
    required this.vault,
    required this.intents,
  });
  final http.Client client;
  final DriveAuth auth;
  final LocalFolders local;
  final SyncHistory history;
  final SyncRunGuard guard;
  final SecretVault vault;
  final UploadIntentStore intents;

  Future<List<String>> recordMatches({
    required String pairId,
    required String localTree,
    required String driveRoot,
    required String expectedAccountId,
    required bool Function() permitted,
  }) {
    if (pairId.isEmpty ||
        localTree.isEmpty ||
        expectedAccountId.isEmpty ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(driveRoot)) {
      throw const FormatException('Coppia non valida');
    }
    bool allowed() => permitted() && auth.accountId == expectedAccountId;
    final inventory = DriveInventory(
      client: client,
      headers: auth.headers,
      networkPermitted: allowed,
    );
    final checksum = DriveChecksumResolver(
      client: client,
      headers: auth.headers,
    );
    final lookup = DriveLookup(
      client: client,
      headers: auth.headers,
      networkPermitted: allowed,
    );
    final folderPath = DriveFolderPath(lookup);
    final reservations = DriveIdReservations(
      client: client,
      headers: auth.headers,
      vault: vault,
    );
    return InitialBaseline(
      local: LocalFolderSnapshotSource(folders: local, treeUri: localTree),
      cloud: DriveSnapshotSource(
        scan: () => inventory.scan(driveRoot),
        checksum: (file, allowed) =>
            checksum.resolve(file, networkPermitted: allowed),
        permitted: permitted,
        expectedAccountId: expectedAccountId,
        currentAccountId: () => auth.accountId,
      ),
      history: history,
      guard: guard,
      verifyBeforeSave: (matches) async {
        final parents = <String, String>{};
        for (final entry in matches.entries) {
          if (!allowed()) throw StateError('Rete o account non consentiti');
          if (await intents.hasPendingUpload(pairId, entry.key)) {
            throw PendingUploadRecovery();
          }
          final separator = entry.key.lastIndexOf('/');
          final relativeParent = separator < 0
              ? ''
              : entry.key.substring(0, separator);
          var parent = parents[relativeParent];
          if (parent == null) {
            parent = await folderPath.resolveVerified(
              rootId: driveRoot,
              relativePath: relativeParent,
              networkPermitted: allowed,
            );
            if (parent == null) {
              throw StateError('Cartella Drive non disponibile');
            }
            parents[relativeParent] = parent;
          }
          final identity = newUploadIdentity(
            pairId,
            expectedAccountId,
            parent,
            entry.key,
            entry.value.local!.fingerprint,
          );
          if (await reservations.findReserved(identity) != null) {
            throw PendingUploadRecovery();
          }
          if (!allowed()) throw StateError('Rete o account non consentiti');
        }
      },
    ).recordMatches(pairId: pairId, networkPermitted: allowed);
  }
}

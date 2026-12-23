import 'package:http/http.dart' as http;

import '../config/sync_settings.dart';
import '../ports/drive_auth.dart';
import '../ports/local_folders.dart';
import '../ports/secret_vault.dart';
import '../sync/storage.dart';
import '../sync/sync_preview.dart';
import 'drive_checksum_resolver.dart';
import 'drive_folder_path.dart';
import 'drive_id_reservations.dart';
import 'drive_inventory.dart';
import 'drive_lookup.dart';
import 'new_file_upload.dart';

/// Builds the read-only preview independently of UI and scheduling.
/// The caller owns the client and history, blocks pending local recoveries,
/// and supplies an abortable client enforcing the effective network policy.
class DrivePreviewService {
  DrivePreviewService({
    required this.local,
    required this.history,
    required this.vault,
    required this.client,
    required this.auth,
  });

  final LocalFolders local;
  final SyncHistory history;
  final SecretVault vault;
  final http.Client client;
  final DriveAuth auth;

  Future<SyncPreviewResult> inspect({
    required FolderPair pair,
    required bool Function() permitted,
  }) async {
    final account = pair.driveAccountId;
    if (account == null || account.isEmpty) {
      throw StateError('Account Google non disponibile');
    }
    bool allowed() => permitted() && auth.accountId == account;
    if (!allowed()) throw StateError('Rete o account non consentiti');
    final inventory = DriveInventory(
      client: client,
      headers: auth.headers,
      networkPermitted: allowed,
    );
    final checksum = DriveChecksumResolver(
      client: client,
      headers: auth.headers,
    );
    final reservations = DriveIdReservations(
      client: client,
      headers: auth.headers,
      vault: vault,
    );
    final paths = DriveFolderPath(
      DriveLookup(
        client: client,
        headers: auth.headers,
        networkPermitted: allowed,
      ),
    );
    final preview = SyncPreview(
      localScan: () => local.scan(pair.localTreeUri),
      driveScan: () => inventory.scan(pair.driveFolderId),
      checksum: (file, permitted) =>
          checksum.resolve(file, networkPermitted: permitted),
      history: history,
      canResume: (path, local, remote) async {
        final parts = path.split('/');
        final parent = await paths.resolve(
          rootId: pair.driveFolderId,
          relativePath: parts.take(parts.length - 1).join('/'),
          networkPermitted: allowed,
        );
        if (parent == null) return false;
        final identity = newUploadIdentity(
          pair.id,
          account,
          parent,
          path,
          local.fingerprint,
        );
        return await reservations.findReserved(identity) == remote.id;
      },
    );
    final result = await preview.inspect(
      pairId: pair.id,
      direction: pair.direction,
      networkPermitted: allowed,
    );
    if (!allowed()) throw StateError('Rete o account non consentiti');
    return result;
  }
}

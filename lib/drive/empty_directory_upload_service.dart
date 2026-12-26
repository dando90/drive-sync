import 'package:http/http.dart' as http;

import '../config/sync_settings.dart';
import '../ports/drive_auth.dart';
import '../ports/local_folders.dart';
import '../ports/secret_vault.dart';
import '../sync/empty_directory_upload.dart';
import '../sync/run_guard.dart';
import 'drive_folder_creator.dart';
import 'drive_folder_path.dart';
import 'drive_id_reservations.dart';
import 'drive_lookup.dart';

/// Creates a locally empty directory on Drive after rechecking both sides.
/// The caller controls scheduling, cancellation and the lifetime of the client.
class EmptyDirectoryUploadService {
  const EmptyDirectoryUploadService({
    required this.local,
    required this.vault,
    required this.guard,
    required this.client,
    required this.auth,
  });

  final LocalFolders local;
  final SecretVault vault;
  final SyncRunGuard guard;
  final http.Client client;
  final DriveAuth auth;

  Future<void> run({
    required FolderPair pair,
    required String path,
    required bool Function() permitted,
  }) async {
    final account = pair.driveAccountId;
    if (account == null || account.isEmpty || auth.accountId != account) {
      throw StateError('Account Google non corrispondente alla coppia');
    }
    bool allowed() => permitted() && auth.accountId == account;
    final lookup = DriveLookup(
      client: client,
      headers: auth.headers,
      networkPermitted: allowed,
    );
    final creator = DriveFolderCreator(
      client: client,
      headers: auth.headers,
      lookup: lookup,
      ids: DriveIdReservations(
        client: client,
        headers: auth.headers,
        vault: vault,
      ),
      guard: guard,
    );
    final resolver = DriveFolderPath(lookup);
    await const EmptyDirectoryUpload().run(
      path: path,
      permitted: allowed,
      scan: () => local.scan(pair.localTreeUri),
      create: (folderPath) async {
        await resolver.ensureVerified(
          rootId: pair.driveFolderId,
          relativePath: folderPath,
          networkPermitted: allowed,
          ensureFolder: (parent, name) => creator.ensureFolder(
            pairId: pair.id,
            expectedAccountId: account,
            currentAccountId: auth.accountId ?? '',
            parentId: parent,
            name: name,
            networkPermitted: allowed,
          ),
        );
      },
    );
  }
}

import 'package:http/http.dart' as http;

import '../platform/local_folder_snapshot_source.dart';
import '../ports/drive_auth.dart';
import '../ports/local_folders.dart';
import '../sync/initial_baseline.dart';
import '../sync/run_guard.dart';
import '../sync/storage.dart';
import 'drive_checksum_resolver.dart';
import 'drive_inventory.dart';
import 'drive_snapshot_source.dart';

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
  });
  final http.Client client;
  final DriveAuth auth;
  final LocalFolders local;
  final SyncHistory history;
  final SyncRunGuard guard;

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
    ).recordMatches(pairId: pairId, networkPermitted: allowed);
  }
}

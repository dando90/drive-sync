import 'package:http/http.dart' as http;

import '../config/sync_settings.dart';
import '../ports/drive_auth.dart';
import '../ports/local_folders.dart';
import '../ports/secret_vault.dart';
import '../sync/run_guard.dart';
import '../sync/pending_download_guard.dart';
import '../sync/storage.dart';
import '../sync/sync_planner.dart';
import '../sync/sync_preview.dart';
import '../sync/upload_intent_store.dart';
import 'drive_checksum_resolver.dart';
import 'drive_folder_creator.dart';
import 'drive_folder_path.dart';
import 'drive_id_reservations.dart';
import 'drive_lookup.dart';
import 'new_file_upload.dart';
import 'resumable_upload.dart';
import 'secure_upload_sessions.dart' show SecureUploadSessions;

/// Composes the existing guarded new-file upload without a UI or scheduler.
/// The caller owns the client and history and must use an abortable client.
class NewFileUploadService {
  NewFileUploadService({
    required this.local,
    required this.history,
    required this.intents,
    required this.vault,
    required this.guard,
    required this.openRecoveryHistory,
    required this.client,
    required this.auth,
  });
  final LocalFolders local;
  final SyncHistory history;
  final UploadIntentStore intents;
  final SecretVault vault;
  final SyncRunGuard guard;
  final Future<HistoryStore> Function() openRecoveryHistory;
  final http.Client client;
  final DriveAuth auth;

  Future<bool> upload({
    required FolderPair pair,
    required PreviewItem item,
    required bool Function() permitted,
    void Function(int sent, int total)? onProgress,
  }) async {
    final account = pair.driveAccountId;
    final expected = item.localVersion;
    if (account == null ||
        account.isEmpty ||
        auth.accountId != account ||
        pair.direction == SyncDirection.cloudToLocal ||
        !item.newRemoteFile ||
        expected == null) {
      throw StateError('Caricamento non disponibile per questa coppia');
    }
    final parts = item.path.split('/');
    if (item.path.contains(r'\') ||
        parts.any((part) => part.isEmpty || part == '.' || part == '..') ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(expected.fingerprint)) {
      throw const FormatException('File o percorso non valido');
    }
    bool allowed() => permitted() && auth.accountId == account;
    if (!allowed()) throw StateError('Rete o account non consentiti');
    final source = await local.openSource(
      pair.localTreeUri,
      item.path,
      expected,
    );
    if (source.length < 0 ||
        (source.length == 0 &&
            expected.fingerprint !=
                'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855')) {
      throw const FormatException('File o impronta non validi');
    }
    if (!allowed()) throw StateError('Rete o account non consentiti');
    final lookup = DriveLookup(
      client: client,
      headers: auth.headers,
      networkPermitted: allowed,
    );
    final ids = DriveIdReservations(
      client: client,
      headers: auth.headers,
      vault: vault,
    );
    final resolver = DriveFolderPath(lookup);
    final mutationGuard = PendingDownloadGuard(
      delegate: guard,
      openHistory: openRecoveryHistory,
    );
    final parentPath = parts.take(parts.length - 1).join('/');
    final root = await resolver.resolveVerified(
      rootId: pair.driveFolderId,
      relativePath: '',
      networkPermitted: allowed,
    );
    if (root == null) throw StateError('Cartella Drive non disponibile');
    final creator = DriveFolderCreator(
      client: client,
      headers: auth.headers,
      lookup: lookup,
      ids: ids,
      guard: mutationGuard,
    );
    final parent = await resolver.ensure(
      rootId: root,
      relativePath: parentPath,
      networkPermitted: allowed,
      ensureFolder: (parentId, name) => creator.ensureFolder(
        pairId: pair.id,
        expectedAccountId: account,
        currentAccountId: auth.accountId ?? '',
        parentId: parentId,
        name: name,
        networkPermitted: allowed,
      ),
    );
    final operation = NewFileUpload(
      guard: mutationGuard,
      history: history,
      intents: intents,
      lookup: lookup,
      ids: ids,
      uploader: ResumableDriveUpload(
        client: client,
        headers: auth.headers,
        sessions: SecureUploadSessions(vault: vault),
      ),
      checksum: DriveChecksumResolver(client: client, headers: auth.headers),
    );
    final result = await operation.run(
      pairId: pair.id,
      expectedAccountId: account,
      currentAccountId: () => auth.accountId,
      parentId: parent,
      relativePath: item.path,
      expectedLocal: expected,
      source: source,
      networkPermitted: allowed,
      onProgress: onProgress,
      verifyLocal: () => item.path.contains('/')
          ? local.inspectRelativeFile(pair.localTreeUri, item.path)
          : local.inspectRootFile(pair.localTreeUri, item.path),
      verifyParent: () async =>
          await resolver.resolveVerified(
            rootId: pair.driveFolderId,
            relativePath: parentPath,
            networkPermitted: allowed,
          ) ==
          parent,
    );
    return result.cleanupPending;
  }
}

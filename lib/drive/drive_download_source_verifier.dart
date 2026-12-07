import '../sync/sync_planner.dart';
import 'drive_recovery_inspector.dart';

/// Binds a download to the selected account, complete Drive path and version.
/// Network transitions must also be enforced by an abortable HTTP client.
class DriveDownloadSourceVerifier {
  DriveDownloadSourceVerifier({
    required this.inspector,
    required this.currentAccountId,
    required this.permitted,
  });
  final DriveRecoveryInspector inspector;
  final String? Function() currentAccountId;
  final bool Function() permitted;

  Future<void> verify({
    required String accountId,
    required String root,
    required String parentId,
    required String path,
    required String fileId,
    required int size,
    required FileVersion version,
  }) async {
    void check() {
      if (!permitted()) throw StateError('Rete non consentita');
      if (accountId.isEmpty || currentAccountId() != accountId) {
        throw StateError('Account Google non corrispondente alla coppia');
      }
    }

    if (size < 0 || !RegExp(r'^[a-f0-9]{64}$').hasMatch(version.fingerprint)) {
      throw const FormatException('Metadati download non validi');
    }
    check();
    final found = await inspector.inspectSource(
      path: path,
      root: root,
      parentId: parentId,
      fileId: fileId,
    );
    check();
    if (found.id != fileId ||
        found.size != size ||
        found.version.fingerprint != version.fingerprint ||
        !found.version.modifiedAt.isAtSameMomentAs(version.modifiedAt)) {
      throw StateError('File Drive modificato');
    }
  }
}

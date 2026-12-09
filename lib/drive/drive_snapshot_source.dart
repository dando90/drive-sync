import '../sync/storage.dart';
import '../sync/sync_planner.dart';
import 'drive_inventory.dart';

/// Read-only bridge for a complete Drive inventory. Unsupported items make the
/// snapshot unsuitable for history; they must never disappear as deletions.
class DriveSnapshotSource implements SnapshotSource {
  DriveSnapshotSource({
    required this.scan,
    required this.checksum,
    required this.permitted,
    required this.expectedAccountId,
    required this.currentAccountId,
  });

  final Future<DriveInventoryResult> Function() scan;
  final Future<String> Function(DriveBinaryFile, bool Function()) checksum;
  final bool Function() permitted;
  final String expectedAccountId;
  final String? Function() currentAccountId;

  @override
  Future<LocalSnapshot> scanSnapshot() async {
    bool allowed() =>
        permitted() &&
        expectedAccountId.isNotEmpty &&
        currentAccountId() == expectedAccountId;
    void check() {
      if (!permitted()) throw StateError('Rete non consentita');
      if (expectedAccountId.isEmpty ||
          currentAccountId() != expectedAccountId) {
        throw StateError('Account Google non corrispondente alla coppia');
      }
    }

    check();
    final inventory = await scan();
    check();
    if (inventory.unsupported.isNotEmpty) {
      throw StateError('Inventario Drive contiene elementi non supportati');
    }
    final files = <StoredFile>[];
    for (final file in inventory.files) {
      check();
      final digest = await checksum(file, allowed);
      check();
      if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
        throw const FormatException('Impronta Drive non valida');
      }
      files.add(
        StoredFile(
          path: file.path,
          version: FileVersion(
            fingerprint: digest,
            modifiedAt: file.modifiedAt,
          ),
        ),
      );
    }
    check();
    return LocalSnapshot(
      files: List.unmodifiable(files),
      directories: List.unmodifiable(inventory.directories),
    );
  }
}

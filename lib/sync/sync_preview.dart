import '../drive/drive_inventory.dart';
import 'storage.dart';
import 'sync_planner.dart';

class PreviewItem {
  const PreviewItem({required this.path, required this.action});
  final String path;
  final SyncAction action;
}

class SyncPreviewResult {
  const SyncPreviewResult({required this.items, required this.unsupported});
  final List<PreviewItem> items;
  final List<String> unsupported;
}

/// Plans actions from complete snapshots without mutating either side or history.
class SyncPreview {
  SyncPreview({
    required this.localScan,
    required this.driveScan,
    required this.checksum,
    required this.history,
  });
  final Future<List<StoredFile>> Function() localScan;
  final Future<DriveInventoryResult> Function() driveScan;
  final Future<String> Function(
    DriveBinaryFile file,
    bool Function() networkPermitted,
  )
  checksum;
  final SyncHistory history;

  Future<SyncPreviewResult> inspect({
    required String pairId,
    required SyncDirection direction,
    required bool Function() networkPermitted,
  }) async {
    void checkNetwork() {
      if (!networkPermitted()) throw StateError('Rete non consentita');
    }

    checkNetwork();
    final previous = await history.load(pairId);
    for (final path in previous.keys) {
      _validatePath(path);
    }
    final local = <String, FileVersion>{};
    for (final file in await localScan()) {
      _validatePath(file.path);
      if (local.containsKey(file.path)) {
        throw StateError('Percorso locale duplicato: ${file.path}');
      }
      local[file.path] = file.version;
    }
    checkNetwork();
    final inventory = await driveScan();
    final remote = <String, FileVersion>{};
    for (final path in inventory.unsupported) {
      _validatePath(path);
    }
    for (final file in inventory.files) {
      _validatePath(file.path);
      checkNetwork();
      if (remote.containsKey(file.path)) {
        throw StateError('Percorso Drive duplicato: ${file.path}');
      }
      final digest = await checksum(file, networkPermitted);
      remote[file.path] = FileVersion(
        fingerprint: digest,
        modifiedAt: file.modifiedAt,
      );
    }
    final unsupported = inventory.unsupported.toSet();
    bool excluded(String path) =>
        unsupported.any((entry) => path == entry || path.startsWith('$entry/'));
    final paths = {
      ...previous.keys,
      ...local.keys,
      ...remote.keys,
    }.where((p) => !excluded(p)).toList()..sort();
    final items = <PreviewItem>[];
    for (final path in paths) {
      final action = const SyncPlanner().decide(
        direction: direction,
        local: local[path],
        cloud: remote[path],
        previous: previous[path],
      );
      if (action != SyncAction.none) {
        items.add(PreviewItem(path: path, action: action));
      }
    }
    return SyncPreviewResult(
      items: List.unmodifiable(items),
      unsupported: List.unmodifiable(unsupported.toList()..sort()),
    );
  }

  void _validatePath(String path) {
    if (path.isEmpty ||
        path.contains(r'\') ||
        path
            .split('/')
            .any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Percorso non valido');
    }
  }
}

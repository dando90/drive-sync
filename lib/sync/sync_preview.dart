import '../drive/drive_inventory.dart';
import 'storage.dart';
import 'sync_planner.dart';

/// Exact Drive file observed for a new-file download. The executor must
/// revalidate these values and confirm local absence before publishing.
typedef PreviewDownload = ({String fileId, int size, FileVersion version});

enum PreviewConflictReason {
  destinationModified,
  destinationMissing,
  localDeletedRemoteModified,
  remoteDeletedLocalModified,
}

class PreviewItem {
  const PreviewItem({
    required this.path,
    required this.action,
    this.newRemoteFile = false,
    this.remoteExists = false,
    this.localVersion,
    this.newLocalFile,
    this.missingLocalParent,
    this.conflictReason,
  });
  final String path;
  final SyncAction action;
  final bool newRemoteFile;
  final bool remoteExists;
  final FileVersion? localVersion;
  final PreviewDownload? newLocalFile;
  final PreviewConflictReason? conflictReason;

  /// First missing local ancestor, as observed by this preview only.
  final String? missingLocalParent;

  void verifyLocalVersion(FileVersion current) {
    if (localVersion == null ||
        localVersion!.fingerprint != current.fingerprint) {
      throw StateError(
        'File locale cambiato dopo l’anteprima: ricalcola l’anteprima',
      );
    }
  }
}

class SyncPreviewResult {
  const SyncPreviewResult({
    required this.items,
    required this.unsupported,
    this.emptyDirectoriesNotSynced = const [],
    this.localEmptyDirectories = const [],
    this.remoteEmptyDirectories = const [],
    this.matchingUntrackedFiles = 0,
  });
  final List<PreviewItem> items;
  final List<String> unsupported;
  final List<String> emptyDirectoriesNotSynced;
  final List<String> localEmptyDirectories;
  final List<String> remoteEmptyDirectories;

  /// Matching content without a recorded baseline or an upload to reconcile.
  final int matchingUntrackedFiles;
}

/// Plans actions from complete snapshots without mutating either side or history.
class SyncPreview {
  SyncPreview({
    required this.localScan,
    required this.driveScan,
    required this.checksum,
    required this.history,
    this.canResume,
  });
  final Future<LocalSnapshot> Function() localScan;
  final Future<DriveInventoryResult> Function() driveScan;
  final Future<String> Function(
    DriveBinaryFile file,
    bool Function() networkPermitted,
  )
  checksum;
  final SyncHistory history;
  final Future<bool> Function(
    String path,
    FileVersion local,
    DriveBinaryFile remote,
  )?
  canResume;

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
    final localSnapshot = await localScan();
    for (final file in localSnapshot.files) {
      _validatePath(file.path);
      if (local.containsKey(file.path)) {
        throw StateError('Percorso locale duplicato: ${file.path}');
      }
      local[file.path] = file.version;
    }
    checkNetwork();
    final inventory = await driveScan();
    checkNetwork();
    final remoteEntries = <String, DriveBinaryFile>{};
    for (final path in inventory.unsupported) {
      _validatePath(path);
    }
    for (final file in inventory.files) {
      _validatePath(file.path);
      if (remoteEntries.containsKey(file.path)) {
        throw StateError('Percorso Drive duplicato: ${file.path}');
      }
      remoteEntries[file.path] = file;
    }
    final unsupported = inventory.unsupported.toSet();
    bool underAny(String path, Iterable<String> roots) =>
        roots.any((entry) => path == entry || path.startsWith('$entry/'));
    final localDirectories = <String>{};
    for (final path in localSnapshot.directories) {
      _validatePath(path);
      if (local.containsKey(path) || !localDirectories.add(path)) {
        throw StateError('Percorso locale duplicato: $path');
      }
    }
    for (final path in local.keys) {
      final parts = path.split('/');
      for (var i = 1; i < parts.length; i++) {
        localDirectories.add(parts.take(i).join('/'));
      }
    }
    _validateTree(local.keys, localDirectories);
    final remoteDirectories = <String>{};
    for (final path in inventory.directories) {
      _validatePath(path);
      if (!remoteDirectories.add(path)) {
        throw StateError('Percorso Drive duplicato: $path');
      }
    }
    _validateTree(remoteEntries.keys, remoteDirectories);
    final conflicts = <String>{};
    for (final directory in remoteDirectories) {
      if (local.containsKey(directory)) conflicts.add(directory);
    }
    for (final path in remoteEntries.keys) {
      if (localDirectories.contains(path)) conflicts.add(path);
    }
    final roots = <String>[];
    for (final path in conflicts.toList()..sort()) {
      if (!underAny(path, unsupported) && !underAny(path, roots)) {
        roots.add(path);
      }
    }
    final remote = <String, FileVersion>{};
    for (final file in remoteEntries.values) {
      if (underAny(file.path, unsupported) || underAny(file.path, roots)) {
        continue;
      }
      // On a first one-way upload, a destination-only file is preserved and
      // cannot cause any operation or baseline. Its content need not be read.
      // Keep it in remoteEntries for tree and empty-directory checks. A tracked
      // file still needs a checksum to detect edits and possible deletions.
      if (direction == SyncDirection.localToCloud &&
          local[file.path] == null &&
          previous[file.path] == null) {
        continue;
      }
      checkNetwork();
      final digest = await checksum(file, networkPermitted);
      remote[file.path] = FileVersion(
        fingerprint: digest,
        modifiedAt: file.modifiedAt,
      );
    }
    final paths =
        {...previous.keys, ...local.keys, ...remote.keys}
            .where((p) => !underAny(p, unsupported) && !underAny(p, roots))
            .toList()
          ..sort();
    final items = <PreviewItem>[
      for (final path in roots)
        PreviewItem(path: path, action: SyncAction.conflict),
    ];
    String? missingParent(String path) {
      final parts = path.split('/');
      for (var i = 1; i < parts.length; i++) {
        final parent = parts.take(i).join('/');
        if (!localDirectories.contains(parent)) return parent;
      }
      return null;
    }

    var matchingUntrackedFiles = 0;
    for (final path in paths) {
      final action = const SyncPlanner().decide(
        direction: direction,
        local: local[path],
        cloud: remote[path],
        previous: previous[path],
      );
      final eligible =
          local[path] != null &&
          previous[path] == null &&
          direction != SyncDirection.cloudToLocal;
      final remoteFile = remoteEntries[path];
      final remoteVersion = remote[path];
      final candidate =
          eligible &&
          (remoteFile == null ||
              (canResume != null &&
                  await canResume!(path, local[path]!, remoteFile)));
      if (previous[path] == null &&
          local[path] != null &&
          remoteVersion != null &&
          local[path]!.fingerprint == remoteVersion.fingerprint &&
          !candidate) {
        matchingUntrackedFiles++;
      }
      if (action != SyncAction.none || candidate) {
        PreviewConflictReason? conflictReason;
        final baseline = previous[path];
        final source = direction == SyncDirection.localToCloud
            ? local[path]
            : remote[path];
        final destination = direction == SyncDirection.localToCloud
            ? remote[path]
            : local[path];
        final sourceBefore = direction == SyncDirection.localToCloud
            ? baseline?.local
            : baseline?.cloud;
        bool changed(FileVersion current, FileVersion previous) =>
            current.fingerprint != previous.fingerprint ||
            !current.modifiedAt.isAtSameMomentAs(previous.modifiedAt);
        if (action == SyncAction.conflict &&
            baseline?.local != null &&
            baseline?.cloud != null &&
            baseline!.local!.fingerprint == baseline.cloud!.fingerprint &&
            local[path] == null &&
            remote[path] != null &&
            changed(remote[path]!, baseline.cloud!)) {
          conflictReason = PreviewConflictReason.localDeletedRemoteModified;
        } else if (action == SyncAction.conflict &&
            baseline?.local != null &&
            baseline?.cloud != null &&
            baseline!.local!.fingerprint == baseline.cloud!.fingerprint &&
            remote[path] == null &&
            local[path] != null &&
            changed(local[path]!, baseline.local!)) {
          conflictReason = PreviewConflictReason.remoteDeletedLocalModified;
        } else if (action == SyncAction.conflict &&
            direction != SyncDirection.bidirectional &&
            baseline?.local != null &&
            baseline?.cloud != null &&
            baseline!.local!.fingerprint == baseline.cloud!.fingerprint &&
            source != null &&
            sourceBefore != null &&
            source.fingerprint == sourceBefore.fingerprint &&
            source.modifiedAt.isAtSameMomentAs(sourceBefore.modifiedAt) &&
            (destination == null ||
                destination.fingerprint != source.fingerprint)) {
          conflictReason = destination == null
              ? PreviewConflictReason.destinationMissing
              : PreviewConflictReason.destinationModified;
        }
        items.add(
          PreviewItem(
            path: path,
            action: action,
            conflictReason: conflictReason,
            newRemoteFile: candidate,
            remoteExists: remoteFile != null,
            localVersion: candidate ? local[path] : null,
            missingLocalParent:
                action == SyncAction.download &&
                    previous[path] == null &&
                    local[path] == null
                ? missingParent(path)
                : null,
            newLocalFile:
                action == SyncAction.download &&
                    previous[path] == null &&
                    local[path] == null &&
                    remoteFile != null &&
                    remoteVersion != null
                ? (
                    fileId: remoteFile.id,
                    size: remoteFile.size,
                    version: remoteVersion,
                  )
                : null,
          ),
        );
      }
    }
    items.sort((a, b) => a.path.compareTo(b.path));
    bool emptyDir(
      String path,
      Iterable<String> files,
      Iterable<String> directories,
    ) =>
        !files.any((item) => item.startsWith('$path/')) &&
        !directories.any((item) => item.startsWith('$path/'));
    final emptyWarnings = <String>[];
    final localEmpty = <String>[];
    final remoteEmpty = <String>[];
    if (direction != SyncDirection.cloudToLocal) {
      for (final path in localDirectories) {
        if (emptyDir(path, local.keys, localDirectories) &&
            !remoteDirectories.contains(path) &&
            !underAny(path, unsupported) &&
            !underAny(path, roots)) {
          emptyWarnings.add('Solo sul telefono: $path');
          localEmpty.add(path);
        }
      }
    }
    if (direction != SyncDirection.localToCloud) {
      for (final path in remoteDirectories) {
        if (emptyDir(path, remoteEntries.keys, remoteDirectories) &&
            !localDirectories.contains(path) &&
            !unsupported.any((item) => item.startsWith('$path/')) &&
            !underAny(path, unsupported) &&
            !underAny(path, roots)) {
          emptyWarnings.add('Solo su Drive: $path');
          remoteEmpty.add(path);
        }
      }
    }
    emptyWarnings.sort();
    localEmpty.sort();
    remoteEmpty.sort();
    checkNetwork();
    return SyncPreviewResult(
      items: List.unmodifiable(items),
      unsupported: List.unmodifiable(unsupported.toList()..sort()),
      emptyDirectoriesNotSynced: List.unmodifiable(emptyWarnings),
      localEmptyDirectories: List.unmodifiable(localEmpty),
      remoteEmptyDirectories: List.unmodifiable(remoteEmpty),
      matchingUntrackedFiles: matchingUntrackedFiles,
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

  void _validateTree(Iterable<String> filePaths, Iterable<String> directories) {
    final files = filePaths.toSet();
    for (final path in [...files, ...directories]) {
      if (files.contains(path) && directories.contains(path)) {
        throw StateError('Percorso file e cartella ambiguo: $path');
      }
      final parts = path.split('/');
      for (var i = 1; i < parts.length; i++) {
        if (files.contains(parts.take(i).join('/'))) {
          throw StateError('Un file non può contenere altri elementi: $path');
        }
      }
    }
  }
}

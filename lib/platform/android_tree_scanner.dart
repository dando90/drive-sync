import 'package:flutter/services.dart';

import '../sync/upload_source.dart';
import '../sync/storage.dart';
import '../sync/sync_planner.dart';

class AndroidScannedFile extends StoredFile {
  const AndroidScannedFile({
    required super.path,
    required super.version,
    required this.uri,
    required this.size,
  });
  final String uri;
  final int size;
}

class AndroidTreeSnapshot {
  const AndroidTreeSnapshot({required this.files, required this.directories});
  final List<AndroidScannedFile> files;
  final List<String> directories;
}

/// Read-only Android Storage Access Framework inventory. The native side hashes
/// each file and fails the entire scan on errors or ambiguous directory names.
class AndroidTreeScanner {
  AndroidTreeScanner({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('it.drivesync/folders');
  final MethodChannel _channel;

  /// Keep random reads on the same bridge that produced the file metadata.
  AndroidUploadSource openUploadSource(AndroidScannedFile file) =>
      AndroidUploadSource(file, channel: _channel);

  Future<List<AndroidScannedFile>> scan(String treeUri) async =>
      (await scanSnapshot(treeUri)).files;

  Future<AndroidTreeSnapshot> scanSnapshot(String treeUri) => _scan(treeUri);

  Future<AndroidScannedFile> scanRootFile(String treeUri, String name) async {
    if (name.contains('/')) throw const FormatException('Nome file non valido');
    final snapshot = await _scan(treeUri, rootFile: name);
    if (snapshot.files.length != 1 ||
        snapshot.files.single.path != name ||
        snapshot.directories.isNotEmpty) {
      throw const FormatException('File locale non valido');
    }
    return snapshot.files.single;
  }

  /// Targeted nested access for future transfers. Not yet used by the UI.
  Future<AndroidScannedFile> scanRelativeFile(
    String treeUri,
    String path,
  ) async {
    if (path.contains(r'\') ||
        path
            .split('/')
            .any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Percorso file non valido');
    }
    final snapshot = await _scan(treeUri, rootFile: path, relative: true);
    if (snapshot.files.length != 1 ||
        snapshot.files.single.path != path ||
        snapshot.directories.isNotEmpty) {
      throw const FormatException('File locale non valido');
    }
    return snapshot.files.single;
  }

  /// Returns null only after a successful targeted traversal establishes that
  /// the path is absent. Permission failures and directory conflicts throw.
  Future<AndroidScannedFile?> inspectRelativeFileIfPresent(
    String treeUri,
    String path,
  ) async {
    if (path.contains(r'\') ||
        path
            .split('/')
            .any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Percorso file non valido');
    }
    final snapshot = await _scan(treeUri, rootFile: path, inspect: true);
    if (snapshot.directories.isNotEmpty ||
        snapshot.files.length > 1 ||
        (snapshot.files.isNotEmpty && snapshot.files.single.path != path)) {
      throw const FormatException('File locale non valido');
    }
    return snapshot.files.isEmpty ? null : snapshot.files.single;
  }

  Future<AndroidTreeSnapshot> _scan(
    String treeUri, {
    String? rootFile,
    bool relative = false,
    bool inspect = false,
  }) async {
    final raw = await _channel.invokeListMethod<Object?>(
      rootFile == null
          ? 'scanTree'
          : inspect
          ? 'inspectRelativeFile'
          : relative
          ? 'scanRelativeFile'
          : 'scanRootFile',
      {'treeUri': treeUri, if (rootFile != null) 'name': rootFile},
    );
    if (raw == null) {
      throw const FormatException('Scansione locale non disponibile');
    }
    final result = <AndroidScannedFile>[];
    final directories = <String>[];
    final names = <String>{};
    for (final entry in raw) {
      if (entry is! Map || entry['path'] is! String) {
        throw const FormatException('Metadati locali non validi');
      }
      final path = entry['path'] as String;
      if (path.isEmpty || !names.add(path)) {
        throw const FormatException('Percorso locale vuoto o duplicato');
      }
      if (entry['type'] == 'directory') {
        directories.add(path);
        continue;
      }
      if ((entry['type'] != null && entry['type'] != 'file') ||
          entry['uri'] is! String ||
          entry['size'] is! int ||
          entry['sha256'] is! String ||
          entry['modifiedMillis'] is! int) {
        throw const FormatException('Metadati file locali non validi');
      }
      final uri = entry['uri'] as String;
      final size = entry['size'] as int;
      final digest = entry['sha256'] as String;
      final modified = entry['modifiedMillis'] as int;
      if (Uri.tryParse(uri)?.scheme != 'content' ||
          size < 0 ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest) ||
          modified <= 0) {
        throw const FormatException('File locale non valido o duplicato');
      }
      result.add(
        AndroidScannedFile(
          path: path,
          uri: uri,
          size: size,
          version: FileVersion(
            fingerprint: digest,
            modifiedAt: DateTime.fromMillisecondsSinceEpoch(
              modified,
              isUtc: true,
            ),
          ),
        ),
      );
    }
    return AndroidTreeSnapshot(
      files: List.unmodifiable(result),
      directories: List.unmodifiable(directories),
    );
  }
}

/// Bounded random reads for a previously scanned document. The native side
/// checks modification time and size before and after each read.
class AndroidUploadSource implements UploadSource {
  AndroidUploadSource(this.file, {MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('it.drivesync/folders');
  final AndroidScannedFile file;
  final MethodChannel _channel;

  @override
  int get length => file.size;

  @override
  Future<Uint8List> read(int offset, int length) async {
    if (offset < 0 ||
        length <= 0 ||
        length > 262144 ||
        offset + length > file.size) {
      throw RangeError('Intervallo lettura non valido');
    }
    final bytes = await _channel.invokeMethod<Uint8List>('readChunk', {
      'uri': file.uri,
      'offset': offset,
      'count': length,
      'size': file.size,
      'modifiedMillis': file.version.modifiedAt.millisecondsSinceEpoch,
    });
    if (bytes == null || bytes.length != length) {
      throw StateError('Lettura locale incompleta');
    }
    return bytes;
  }
}

import 'dart:io';

import '../sync/sync_planner.dart';

class DestinationFile {
  const DestinationFile({
    required this.id,
    required this.root,
    required this.path,
    required this.size,
    required this.version,
  });
  final String id;
  final String root;
  final String path;
  final int size;
  final FileVersion version;
}

/// A provider that can exclusively create new files and append without ever
/// truncating or replacing existing bytes. Incomplete files may be visible.
/// Implementations must reject unknown identity, changed prefixes, ambiguous
/// paths and incomplete scans. Unknown capabilities are not sufficient.
abstract interface class NewFileDestination {
  /// Complete scan: null means confirmed absence; errors must throw.
  Future<DestinationFile?> inspect(String root, String path);

  /// Must atomically refuse replacement, including a concurrent creation.
  /// A lost response is ambiguous and must never be retried automatically.
  Future<DestinationFile> createNew(String root, String path);

  /// Append only to the same uniquely identified file after comparing its
  /// existing bytes with the prefix of [verifiedSource]. Never truncate, delete
  /// or overwrite. Any ambiguity or mismatch must throw and retain the file.
  Future<void> appendVerified(DestinationFile file, File verifiedSource);
}

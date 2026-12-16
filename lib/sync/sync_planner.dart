/// Direction in which changes are allowed to travel.
enum SyncDirection { bidirectional, localToCloud, cloudToLocal }

enum NetworkPolicy { wifiOnly, mobile, roaming }

enum NetworkKind { offline, wifi, mobile, roaming, unknown }

/// Unknown networks are denied, rather than risking unexpected mobile charges.
bool networkAllowed(NetworkPolicy policy, NetworkKind network) =>
    switch (network) {
      NetworkKind.wifi => true,
      NetworkKind.mobile => policy != NetworkPolicy.wifiOnly,
      NetworkKind.roaming => policy == NetworkPolicy.roaming,
      NetworkKind.offline || NetworkKind.unknown => false,
    };

NetworkPolicy effectivePolicy(NetworkPolicy global, NetworkPolicy? pair) =>
    pair ?? global;

/// A backend-provided content fingerprint and modification time.
/// Fingerprints must identify content, not a backend-specific file ID.
class FileVersion {
  const FileVersion({required this.fingerprint, required this.modifiedAt});
  final String fingerprint;
  final DateTime modifiedAt;
}

class PreviousVersions {
  const PreviousVersions({this.local, this.cloud});
  final FileVersion? local;
  final FileVersion? cloud;
}

enum SyncAction { upload, download, deleteLocal, deleteCloud, conflict, none }

/// Produces decisions only. The caller must persist a baseline only after the
/// corresponding action and subsequent verification have succeeded.
class SyncPlanner {
  const SyncPlanner();

  SyncAction decide({
    required SyncDirection direction,
    required FileVersion? local,
    required FileVersion? cloud,
    PreviousVersions? previous,
  }) {
    if (previous != null && previous.local == null && previous.cloud == null) {
      throw const FormatException('Storico del file vuoto');
    }
    for (final version in [local, cloud, previous?.local, previous?.cloud]) {
      if (version != null && version.fingerprint.isEmpty) {
        throw const FormatException('Impronta del file non disponibile');
      }
    }
    // A one-sided entry cannot establish that the other copy ever existed.
    // Apply first-run rules so it cannot authorize a propagated deletion.
    if (previous != null &&
        (previous.local == null || previous.cloud == null)) {
      previous = null;
    }
    final localChanged = !_unchanged(local, previous?.local);
    final cloudChanged = !_unchanged(cloud, previous?.cloud);
    if (previous == null) {
      if (local == null && cloud == null) return SyncAction.none;
      if (direction == SyncDirection.localToCloud) {
        if (local == null || _same(local, cloud)) return SyncAction.none;
        return cloud == null ? SyncAction.upload : SyncAction.conflict;
      }
      if (direction == SyncDirection.cloudToLocal) {
        if (cloud == null || _same(local, cloud)) return SyncAction.none;
        return local == null ? SyncAction.download : SyncAction.conflict;
      }
      if (local == null) return SyncAction.download;
      if (cloud == null) return SyncAction.upload;
      return _same(local, cloud) ? SyncAction.none : SyncAction.conflict;
    }
    // A previous pair with different contents is not a shared successful
    // baseline. Never infer an update or deletion from that ambiguous state.
    if (previous.local != null &&
        previous.cloud != null &&
        !_same(previous.local, previous.cloud)) {
      return _same(local, cloud) ? SyncAction.none : SyncAction.conflict;
    }
    // A timestamp-only change does not establish a new content version.
    // If the other side has different content, ordering those timestamps
    // could overwrite the only edited copy; require explicit review instead.
    final localMetadataOnly =
        local != null && localChanged && _same(local, previous.local);
    final cloudMetadataOnly =
        cloud != null && cloudChanged && _same(cloud, previous.cloud);
    if (local != null &&
        cloud != null &&
        !_same(local, cloud) &&
        ((localMetadataOnly && cloudChanged) ||
            (cloudMetadataOnly && localChanged))) {
      return SyncAction.conflict;
    }
    if (direction == SyncDirection.localToCloud) {
      // Do not silently hide a destination edit or deletion. A one-way pair
      // cannot propagate it backwards, but it still needs the user's review.
      if (!localChanged) {
        return _same(local, cloud) ? SyncAction.none : SyncAction.conflict;
      }
      if (local == null) {
        if (cloudChanged && cloud != null) return SyncAction.conflict;
        return cloud == null ? SyncAction.none : SyncAction.deleteCloud;
      }
      if (cloudChanged && cloud == null && previous.cloud != null) {
        return SyncAction.conflict;
      }
      if (cloudChanged && cloud != null && !_same(local, cloud)) {
        return _newest(local, cloud) == SyncAction.upload
            ? SyncAction.upload
            : SyncAction.conflict;
      }
      return _same(local, cloud) ? SyncAction.none : SyncAction.upload;
    }
    if (direction == SyncDirection.cloudToLocal) {
      if (!cloudChanged) {
        return _same(local, cloud) ? SyncAction.none : SyncAction.conflict;
      }
      if (cloud == null) {
        if (localChanged && local != null) return SyncAction.conflict;
        return local == null ? SyncAction.none : SyncAction.deleteLocal;
      }
      if (localChanged && local == null && previous.local != null) {
        return SyncAction.conflict;
      }
      if (localChanged && local != null && !_same(local, cloud)) {
        return _newest(local, cloud) == SyncAction.download
            ? SyncAction.download
            : SyncAction.conflict;
      }
      return _same(local, cloud) ? SyncAction.none : SyncAction.download;
    }
    if (!localChanged && !cloudChanged) return SyncAction.none;
    if (_same(local, cloud)) return SyncAction.none;
    if (localChanged && cloudChanged) {
      if (local == null || cloud == null) return SyncAction.conflict;
      return _newest(local, cloud);
    }
    if (localChanged) {
      return local == null ? SyncAction.deleteCloud : SyncAction.upload;
    }
    return cloud == null ? SyncAction.deleteLocal : SyncAction.download;
  }

  bool _same(FileVersion? a, FileVersion? b) =>
      a == null ? b == null : b != null && a.fingerprint == b.fingerprint;

  // Compare each side with its own recorded timestamp. Equal content alone
  // does not prove that the user did not modify or replace the file.
  bool _unchanged(FileVersion? a, FileVersion? b) => a == null
      ? b == null
      : b != null &&
            a.fingerprint == b.fingerprint &&
            a.modifiedAt.isAtSameMomentAs(b.modifiedAt);

  SyncAction _newest(FileVersion local, FileVersion cloud) {
    if (_same(local, cloud)) return SyncAction.none;
    if (local.modifiedAt.isAfter(cloud.modifiedAt)) return SyncAction.upload;
    if (cloud.modifiedAt.isAfter(local.modifiedAt)) return SyncAction.download;
    return SyncAction.conflict;
  }
}

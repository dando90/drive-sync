import 'dart:io';

import '../ports/drive_auth.dart';
import '../ports/local_folders.dart';
import '../ports/network_events.dart';
import '../sync/storage.dart';
import '../sync/sync_planner.dart';
import 'android_local_folders.dart';
import 'google_drive_sign_in.dart';
import 'network_monitor.dart';
import 'sqlite_sync_history.dart';

/// Composition root: only Android has implementations in the current release.
class PlatformServices {
  const PlatformServices({
    required this.local,
    required this.network,
    required this.auth,
    required this.openHistory,
  });
  final LocalFolders local;
  final NetworkEvents network;
  final DriveAuth auth;
  final Future<HistoryStore> Function() openHistory;

  factory PlatformServices.current() {
    if (Platform.isAndroid) {
      return PlatformServices(
        local: AndroidLocalFolders(),
        network: AndroidNetworkMonitor(),
        auth: DriveSignIn(),
        openHistory: SqliteSyncHistory.open,
      );
    }
    return PlatformServices(
      local: _UnsupportedLocal(),
      network: _UnsupportedNetwork(),
      auth: _UnsupportedAuth(),
      openHistory: () async =>
          throw UnsupportedError('Piattaforma non ancora supportata'),
    );
  }
}

class _UnsupportedLocal implements LocalFolders {
  @override
  Future<String?> pickFolder() async =>
      throw UnsupportedError('Piattaforma non ancora supportata');
  @override
  Future<LocalSnapshot> scan(String treeUri) async =>
      throw UnsupportedError('Piattaforma non ancora supportata');
}

class _UnsupportedNetwork implements NetworkEvents {
  @override
  Stream<NetworkKind> watch() => Stream.value(NetworkKind.unknown);
}

class _UnsupportedAuth implements DriveAuth {
  @override
  String? get accountId => null;
  @override
  Future<String> signIn({required String webClientId}) async =>
      throw UnsupportedError('Piattaforma non ancora supportata');
  @override
  Future<Map<String, String>> headers() async =>
      throw UnsupportedError('Piattaforma non ancora supportata');
  @override
  Future<void> signOut() async {}
}

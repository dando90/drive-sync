import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../ports/drive_auth.dart';
import '../ports/display_awake.dart';
import '../ports/experimental_download.dart';
import '../ports/local_folders.dart';
import '../ports/network_events.dart';
import '../ports/secret_vault.dart';
import '../sync/run_guard.dart';
import '../sync/recover_published_download.dart';
import '../sync/storage.dart';
import '../sync/sync_planner.dart';
import '../sync/upload_source.dart';
import 'android_local_folders.dart';
import 'android_recovery_inspector.dart';
import 'android_tree_scanner.dart';
import 'android_display_awake.dart';
import 'android_directory_target_inspector.dart';
import 'android_experimental_download.dart';
import 'android_foreground_guard.dart';
import 'google_drive_sign_in.dart';
import 'network_monitor.dart';
import 'platform_secret_vault.dart';
import 'sqlite_sync_history.dart';

/// Composition root: only Android has implementations in the current release.
class PlatformServices {
  const PlatformServices({
    required this.local,
    required this.network,
    required this.auth,
    required this.openHistory,
    required this.runGuard,
    required this.vault,
    required this.displayAwake,
    this.openDownloadProbeDirectory,
    this.inspectPublishedLocal,
    this.experimentalDownload,
    this.inspectLocalDirectory,
  });
  final LocalFolders local;
  final NetworkEvents network;
  final DriveAuth auth;
  final Future<HistoryStore> Function() openHistory;
  final SyncRunGuard runGuard;
  final SecretVault vault;
  final DisplayAwake displayAwake;
  final Future<Directory> Function()? openDownloadProbeDirectory;
  final Future<RecoveredFile> Function(PublishedDownload)?
  inspectPublishedLocal;
  final ExperimentalDownload? experimentalDownload;
  final Future<String?> Function(String root, String path)?
  inspectLocalDirectory;

  /// Requires the application-context plugins to have been registered on this
  /// engine. Selection, display controls and experimental local writes remain
  /// unavailable; the caller owns the verified background authentication.
  factory PlatformServices.androidBackground({required DriveAuth auth}) {
    if (!Platform.isAndroid) {
      throw UnsupportedError('Piattaforma non ancora supportata');
    }
    return PlatformServices(
      local: AndroidLocalFolders.background(),
      network: AndroidNetworkMonitor(),
      auth: auth,
      openHistory: SqliteSyncHistory.open,
      runGuard: AndroidForegroundGuard(),
      vault: PlatformSecretVault(),
      displayAwake: _UnsupportedDisplayAwake(),
    );
  }

  factory PlatformServices.current() {
    if (Platform.isAndroid) {
      final guard = AndroidForegroundGuard();
      return PlatformServices(
        local: AndroidLocalFolders(),
        network: AndroidNetworkMonitor(),
        auth: DriveSignIn(),
        openHistory: SqliteSyncHistory.open,
        runGuard: guard,
        vault: PlatformSecretVault(),
        displayAwake: AndroidDisplayAwake(),
        openDownloadProbeDirectory: kDebugMode ? _downloadProbeDirectory : null,
        inspectPublishedLocal: AndroidRecoveryInspector(
          AndroidTreeScanner(),
        ).inspect,
        inspectLocalDirectory: AndroidDirectoryTargetInspector().inspect,
        experimentalDownload: kDebugMode
            ? AndroidExperimentalDownload(
                guard: guard,
                openDirectory: _journalDownloadDirectory,
              )
            : null,
      );
    }
    return PlatformServices(
      local: _UnsupportedLocal(),
      network: _UnsupportedNetwork(),
      auth: _UnsupportedAuth(),
      openHistory: () async =>
          throw UnsupportedError('Piattaforma non ancora supportata'),
      runGuard: _UnsupportedGuard(),
      vault: PlatformSecretVault(),
      displayAwake: _UnsupportedDisplayAwake(),
    );
  }

  static Future<Directory> _downloadProbeDirectory() async {
    final path = await const MethodChannel(
      'it.drivesync/folders',
    ).invokeMethod<String>('privateDownloadDirectory');
    if (path == null || path.isEmpty) {
      throw StateError('Area temporanea non disponibile');
    }
    return Directory(path);
  }

  static Future<Directory> _journalDownloadDirectory() async {
    final path = await const MethodChannel(
      'it.drivesync/folders',
    ).invokeMethod<String>('privateJournalDownloadDirectory');
    if (path == null || path.isEmpty) {
      throw StateError('Area temporanea non disponibile');
    }
    return Directory(path);
  }
}

class _UnsupportedDisplayAwake implements DisplayAwake {
  @override
  Future<void> setEnabled(bool enabled) async {}
}

class _UnsupportedGuard implements SyncRunGuard {
  @override
  Future<SyncRunLease?> tryAcquire(String pairId) async =>
      throw UnsupportedError('Piattaforma non ancora supportata');
}

class _UnsupportedLocal implements LocalFolders {
  @override
  Future<({String name, bool passed, String? issue})> probeDisposableAppend(
    String treeUri,
  ) async => throw UnsupportedError('Piattaforma non ancora supportata');
  @override
  Future<bool> probeNonDestructiveAppendAccess(
    String treeUri,
    String path,
  ) async => throw UnsupportedError('Piattaforma non ancora supportata');
  @override
  Future<FileVersion?> inspectFileIfPresent(
    String treeUri,
    String path,
  ) async => throw UnsupportedError('Piattaforma non ancora supportata');
  @override
  Future<FileVersion> inspectRelativeFile(String treeUri, String path) async =>
      throw UnsupportedError('Piattaforma non ancora supportata');
  @override
  Future<FileVersion> inspectRootFile(String treeUri, String name) async =>
      throw UnsupportedError('Piattaforma non ancora supportata');
  @override
  Future<UploadSource> openSource(
    String treeUri,
    String path,
    FileVersion expected,
  ) async => throw UnsupportedError('Piattaforma non ancora supportata');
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

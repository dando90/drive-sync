import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../config/sync_settings.dart';
import '../config/google_client_id.dart';
import '../config/manual_run_repository.dart';
import '../drive/drive_checksum_resolver.dart';
import '../drive/drive_download.dart';
import '../drive/drive_download_source_verifier.dart';
import '../drive/drive_inventory.dart';
import '../drive/drive_initial_baseline.dart';
import '../drive/drive_id_reservations.dart';
import '../drive/drive_lookup.dart';
import '../drive/drive_recovery_inspector.dart';
import '../drive/drive_folder_path.dart';
import '../drive/drive_folder_creator.dart';
import '../drive/new_file_upload.dart';
import '../drive/resumable_upload.dart';
import '../drive/secure_upload_sessions.dart';
import '../platform/platform_services.dart';
import '../platform/private_download_stage.dart';
import '../ports/download_recovery.dart';
import 'network_gate.dart';
import 'policy_http_client.dart';
import 'upload_batch.dart';
import 'upload_intent_store.dart';
import 'local_error_message.dart';
import 'recover_published_download.dart';
import 'pending_download_guard.dart';
import 'empty_directory_upload.dart';
import '../sync/storage.dart';
import '../sync/sync_planner.dart';
import '../sync/sync_preview.dart';

String networkAvailabilityMessage(NetworkPolicy policy, NetworkKind network) {
  if (networkAllowed(policy, network)) return 'Rete consentita';
  if (network == NetworkKind.offline) {
    return 'Nessuna connessione disponibile. Connettiti a una rete consentita per calcolare l’anteprima.';
  }
  if (network == NetworkKind.unknown) {
    return 'Rete non identificata o non disponibile. Controlla la connessione e le impostazioni di rete.';
  }
  if (policy == NetworkPolicy.wifiOnly) {
    return 'Rete non consentita: questa coppia usa solo il Wi-Fi. Connettiti al Wi-Fi oppure modifica la preferenza di rete.';
  }
  return 'Rete non consentita: il roaming è disattivato per questa coppia. Usa il Wi-Fi o dati mobili senza roaming, oppure modifica la preferenza di rete.';
}

/// Maps failures to a fixed non-sensitive category; never persists raw errors.
ManualRunIssue manualRunIssueFor(
  Object error, {
  required bool interruptedByBackground,
  required bool allowed,
  required bool foreground,
}) {
  if (interruptedByBackground || !allowed || !foreground) {
    return ManualRunIssue.connectionOrBackground;
  }
  if (localErrorMessage(error) != null) return ManualRunIssue.localAccess;
  if (error is StateError) {
    if ({
      'Esiste già un elemento Drive con questo nome',
      'Esiste un elemento ambiguo con questo nome',
    }.contains(error.message)) {
      return ManualRunIssue.collision;
    }
    if ({
      'File locale cambiato dopo l’anteprima: ricalcola l’anteprima',
      'Il file locale è cambiato durante il trasferimento',
      'Il file locale è cambiato prima del trasferimento',
      'La cartella non è più vuota o non è disponibile: ricalcola l’anteprima',
    }.contains(error.message)) {
      return ManualRunIssue.sourceChanged;
    }
    if ({
      'Rete non consentita',
      'Rete non consentita o app non attiva',
      'App non attiva',
    }.contains(error.message)) {
      return ManualRunIssue.connectionOrBackground;
    }
  }
  return ManualRunIssue.other;
}

class SyncPreviewPage extends StatefulWidget {
  const SyncPreviewPage({
    super.key,
    required this.pair,
    required this.defaultNetwork,
    this.services,
    this.driveClientFactory,
  });
  final FolderPair pair;
  final NetworkPolicy defaultNetwork;
  final PlatformServices? services;
  final http.Client Function()? driveClientFactory;
  @override
  State<SyncPreviewPage> createState() => _SyncPreviewPageState();
}

class _SyncPreviewPageState extends State<SyncPreviewPage>
    with WidgetsBindingObserver {
  late final _services = widget.services ?? PlatformServices.current();
  late final _signIn = _services.auth;
  late final _manualRuns = ManualRunRepository();
  late final _mutationGuard = PendingDownloadGuard(
    delegate: _services.runGuard,
    openHistory: _services.openHistory,
  );
  late final StreamSubscription<NetworkKind> _networkSubscription;
  late final NetworkGate _gate;
  PolicyHttpClient? _uploadClient;
  PolicyHttpClient? _previewClient;
  PolicyHttpClient? _baselineClient;
  PolicyHttpClient? _downloadProbeClient;
  bool _foreground = true;
  SyncPreviewResult? _result;
  String? _error;
  bool _busy = false;
  bool _uploading = false;
  bool _interruptedByBackground = false;
  bool _transferCancellable = false;
  bool _stopRequested = false;
  String? _uploadProgress;
  String? _probeMessage;
  String? _runStatusWarning;
  String? _baselineMessage;
  double? _fileProgress;
  List<PendingDownload> _pendingDownloads = const [];
  List<String> _pendingUploads = const [];
  List<PendingLocalDirectory> _pendingDirectories = const [];

  bool get _allowed => networkAllowed(
    effectivePolicy(widget.defaultNetwork, widget.pair.networkPolicy),
    _gate.current,
  );

  bool get _hasUnreconciledUploads =>
      _result?.items.any((item) => item.newRemoteFile && item.remoteExists) ??
      false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _gate = NetworkGate(_services.network.watch());
    _networkSubscription = _gate.changes.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (mounted && _foreground != foreground) {
      setState(() => _foreground = foreground);
    } else {
      _foreground = foreground;
    }
    if (!_foreground) {
      if (_uploading) _interruptedByBackground = true;
      _uploadClient?.close();
      _baselineClient?.close();
      _downloadProbeClient?.close();
    }
  }

  @override
  void dispose() {
    _networkSubscription.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _uploadClient?.close();
    _previewClient?.close();
    _baselineClient?.close();
    _downloadProbeClient?.close();
    unawaited(_services.displayAwake.setEnabled(false).catchError((_) {}));
    _gate.dispose();
    super.dispose();
  }

  static const _downloadProbeMaxBytes = 16 * 1024 * 1024;

  void _stopTransfer() {
    if (!_transferCancellable || _stopRequested) return;
    setState(() => _stopRequested = true);
    // Closing asks the HTTP client to abort. Mutating requests keep their
    // guards until the underlying client settles, so a late write is not
    // mistaken for a safely finished cancellation.
    _uploadClient?.close();
    _downloadProbeClient?.close();
  }

  Future<void> _experimentalDownload(
    String path,
    PreviewDownload? preview,
  ) async {
    await _experimentalDownloads([(path: path, preview: preview)]);
  }

  Future<bool> _experimentalDownloads(
    List<({String path, PreviewDownload? preview})> items, {
    bool alreadyConfirmed = false,
  }) async {
    final service = _services.experimentalDownload;
    final account = widget.pair.driveAccountId;
    if (_busy ||
        !_allowed ||
        !_foreground ||
        service == null ||
        account == null ||
        _signIn.accountId != account ||
        items.isEmpty ||
        items.map((item) => item.path).toSet().length != items.length) {
      return false;
    }
    final confirmed =
        alreadyConfirmed ||
        await showDialog<bool>(
              context: context,
              builder: (context) => AlertDialog(
                title: const Text('Download sperimentale'),
                content: const Text(
                  'Usa solo una coppia di cartelle dedicata alle prove, senza file personali. Un file incompleto può essere visibile durante il trasferimento. Non modificare la cartella con altre app e mantieni DriveSync in primo piano. Le sottocartelle necessarie possono essere create sul telefono.',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('Annulla'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('Continua la prova'),
                  ),
                ],
              ),
            ) ==
            true;
    if (!confirmed || !mounted) return false;
    bool permitted() =>
        mounted &&
        !_stopRequested &&
        _foreground &&
        _allowed &&
        _signIn.accountId == account;
    setState(() {
      _busy = true;
      _transferCancellable = true;
      _stopRequested = false;
      _error = null;
      _result = null;
      _baselineMessage = null;
      _fileProgress = null;
    });
    PolicyHttpClient? client;
    var completed = 0;
    var currentPath = items.first.path;
    final startedAt = DateTime.now().toUtc();
    var state = ManualRunState.interrupted;
    var issue = ManualRunIssue.other;
    var stopped = false;
    try {
      await _saveManualRun(
        ManualRunSummary(
          kind: ManualRunKind.downloadFiles,
          state: ManualRunState.inProgress,
          startedAt: startedAt,
          total: items.length,
          completed: 0,
        ),
      );
      if (!permitted()) throw StateError('Trasferimento non consentito');
      await _services.displayAwake.setEnabled(true);
      client = PolicyHttpClient(
        widget.driveClientFactory?.call() ?? http.Client(),
        _gate,
        widget.defaultNetwork,
        widget.pair.networkPolicy,
      );
      _downloadProbeClient = client;
      for (final item in items) {
        if (!permitted()) throw StateError('Trasferimento non consentito');
        currentPath = item.path;
        if (mounted) {
          setState(() {
            _uploadProgress =
                'Download ${completed + 1} di ${items.length}: ${item.path}';
            _fileProgress = null;
          });
        }
        await service.run(
          pair: widget.pair,
          path: item.path,
          preview: item.preview,
          auth: _signIn,
          client: client,
          permitted: permitted,
          onProgress: (received, total) {
            if (mounted && total > 0) {
              setState(() => _fileProgress = received / total);
            }
          },
        );
        completed++;
        await _saveManualRun(
          ManualRunSummary(
            kind: ManualRunKind.downloadFiles,
            state: ManualRunState.inProgress,
            startedAt: startedAt,
            total: items.length,
            completed: completed,
          ),
        );
        if (mounted) {
          setState(() {
            _pendingDownloads = _pendingDownloads
                .where((entry) => entry.path != item.path)
                .toList();
          });
        }
      }
      state = ManualRunState.completed;
      if (mounted) {
        setState(() {
          _baselineMessage = items.length == 1
              ? 'Download sperimentale verificato: ${items.single.path}. Calcola di nuovo l’anteprima.'
              : 'Download sperimentali verificati: $completed. Calcola di nuovo l’anteprima.';
        });
      }
    } catch (error) {
      issue = manualRunIssueFor(
        error,
        interruptedByBackground: !_foreground,
        allowed: _allowed,
        foreground: _foreground,
      );
      if (mounted) {
        setState(
          () => _error =
              '${_stopRequested ? 'Interruzione richiesta' : 'Download sperimentale interrotto'} per $currentPath. File completati: $completed. Il file potrebbe essere incompleto o già presente: calcola di nuovo l’anteprima per controllare e riprendere.',
        );
      }
    } finally {
      client?.close();
      _downloadProbeClient = null;
      try {
        await _services.displayAwake.setEnabled(false);
      } catch (_) {
        /* best effort */
      }
      await _saveManualRun(
        ManualRunSummary(
          kind: ManualRunKind.downloadFiles,
          state: state,
          startedAt: startedAt,
          finishedAt: DateTime.now().toUtc(),
          total: items.length,
          completed: completed,
          issue: state == ManualRunState.interrupted ? issue : null,
        ),
      );
      stopped = _stopRequested;
      if (mounted) {
        setState(() {
          _busy = false;
          _transferCancellable = false;
          _stopRequested = false;
          _fileProgress = null;
          _uploadProgress = null;
        });
      }
    }
    return state == ManualRunState.completed && !stopped;
  }

  Future<void> _syncNewFiles(List<PreviewItem> items) async {
    if (_busy ||
        !_allowed ||
        !_foreground ||
        _services.experimentalDownload == null) {
      return;
    }
    final uploads = items.where((item) => item.newRemoteFile).toList();
    final downloads = items
        .where((item) => item.newLocalFile != null)
        .map((item) => (path: item.path, preview: item.newLocalFile))
        .toList();
    if (uploads.isEmpty && downloads.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sincronizza nuovi file per prova'),
        content: Text(
          'Saranno caricati ${uploads.length} file e scaricati ${downloads.length} file nuovi. Usa solo cartelle di prova, mantieni l’app in primo piano e non modificare i file con altre app. Un file incompleto può essere visibile. Aggiornamenti, eliminazioni, conflitti e cartelle vuote non sono eseguiti da questa azione.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annulla'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Continua la prova'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    if (uploads.isNotEmpty && (!await _uploadItems(uploads) || !mounted)) {
      return;
    }
    if (downloads.isNotEmpty) {
      if (!_allowed ||
          !_foreground ||
          _signIn.accountId != widget.pair.driveAccountId) {
        setState(
          () => _error =
              'Download non avviati. Controlla rete e account, poi ricalcola l’anteprima.',
        );
        return;
      }
      if (!await _experimentalDownloads(downloads, alreadyConfirmed: true) ||
          !mounted) {
        return;
      }
    }
    if (mounted) {
      setState(() {
        _error = null;
        _baselineMessage =
            'File di prova verificati: ${uploads.length} caricati e ${downloads.length} scaricati. Calcola di nuovo l’anteprima.';
      });
    }
  }

  Future<void> _createExperimentalEmptyDirectories(List<String> paths) async {
    final service = _services.experimentalDownload;
    final account = widget.pair.driveAccountId;
    if (_busy ||
        !_allowed ||
        !_foreground ||
        service == null ||
        account == null ||
        _signIn.accountId != account ||
        paths.isEmpty) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Crea cartelle di prova'),
        content: const Text(
          'Usa solo cartelle dedicate alle prove, senza dati personali. Le cartelle vuote su Drive saranno create sul telefono. Non modificarle con altre app durante la prova.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annulla'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Continua la prova'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    bool allowed() =>
        mounted && _foreground && _allowed && _signIn.accountId == account;
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
      _baselineMessage = null;
    });
    PolicyHttpClient? client;
    var completed = 0;
    var currentPath = paths.first;
    try {
      if (!allowed()) throw StateError('Operazione non consentita');
      await _services.displayAwake.setEnabled(true);
      client = PolicyHttpClient(
        widget.driveClientFactory?.call() ?? http.Client(),
        _gate,
        widget.defaultNetwork,
        widget.pair.networkPolicy,
      );
      _downloadProbeClient = client;
      for (final path in paths) {
        if (!allowed()) throw StateError('Operazione non consentita');
        currentPath = path;
        if (mounted) {
          setState(
            () => _uploadProgress =
                'Cartella ${completed + 1} di ${paths.length}: $path',
          );
        }
        await service.createEmptyDirectory(
          pair: widget.pair,
          path: path,
          auth: _signIn,
          client: client,
          permitted: allowed,
        );
        completed++;
      }
      if (mounted) {
        setState(
          () => _baselineMessage =
              'Cartelle di prova verificate: $completed. Calcola di nuovo l’anteprima.',
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Creazione interrotta per $currentPath. Cartelle completate: $completed. Ricalcola l’anteprima e controlla eventuali operazioni in sospeso.',
        );
      }
    } finally {
      client?.close();
      _downloadProbeClient = null;
      try {
        await _services.displayAwake.setEnabled(false);
      } catch (_) {
        /* best effort */
      }
      if (mounted) {
        setState(() {
          _busy = false;
          _uploadProgress = null;
        });
      }
    }
  }

  Future<void> _probeDownload(PreviewItem item) async {
    final openDirectory = _services.openDownloadProbeDirectory;
    final source = item.newLocalFile;
    final account = widget.pair.driveAccountId;
    if (_busy ||
        !_allowed ||
        !_foreground ||
        openDirectory == null ||
        source == null ||
        account == null ||
        source.size > _downloadProbeMaxBytes) {
      return;
    }
    bool permitted() =>
        mounted && _foreground && _allowed && _signIn.accountId == account;
    setState(() {
      _busy = true;
      _probeMessage = null;
      _fileProgress = null;
    });
    try {
      if (!permitted()) throw StateError('Trasferimento non consentito');
      final lease = await _services.runGuard.tryAcquire(widget.pair.id);
      if (lease == null) throw StateError('Operazione già in corso');
      try {
        if (!permitted()) throw StateError('Trasferimento non consentito');
        final client = PolicyHttpClient(
          widget.driveClientFactory?.call() ?? http.Client(),
          _gate,
          widget.defaultNetwork,
          widget.pair.networkPolicy,
        );
        _downloadProbeClient = client;
        final lookup = DriveLookup(
          client: client,
          headers: _signIn.headers,
          networkPermitted: permitted,
        );
        final root = widget.pair.driveFolderId;
        final separator = item.path.lastIndexOf('/');
        final parent = await DriveFolderPath(lookup).resolveVerified(
          rootId: root,
          relativePath: separator < 0 ? '' : item.path.substring(0, separator),
          networkPermitted: permitted,
        );
        if (parent == null) throw StateError('Cartella Drive non disponibile');
        final verifier = DriveDownloadSourceVerifier(
          inspector: DriveRecoveryInspector(
            lookup: lookup,
            checksum: DriveChecksumResolver(
              client: client,
              headers: _signIn.headers,
            ),
            permitted: permitted,
          ),
          currentAccountId: () => _signIn.accountId,
          permitted: permitted,
        );
        Future<void> verify() => verifier.verify(
          accountId: account,
          root: root,
          parentId: parent,
          path: item.path,
          fileId: source.fileId,
          size: source.size,
          version: source.version,
        );
        await verify();
        final buffer = PrivateDownloadStage(
          directory: await openDirectory(),
          identity: DownloadStageIdentity(
            pairId: widget.pair.id,
            accountId: account,
            remoteId: source.fileId,
            fingerprint: source.version.fingerprint,
            size: source.size,
            destinationRoot: widget.pair.localTreeUri,
            destinationPath: item.path,
          ),
        );
        try {
          await DriveDownload(
            client: client,
            headers: _signIn.headers,
          ).downloadToBuffer(
            fileId: source.fileId,
            expectedSize: source.size,
            sha256: source.version.fingerprint,
            buffer: buffer,
            networkPermitted: permitted,
            verifyRemote: verify,
            onProgress: (received, total) {
              if (mounted && total > 0) {
                setState(() => _fileProgress = received / total);
              }
            },
          );
        } on InvalidDownloadBuffer {
          await buffer.discard();
          rethrow;
        }
        await buffer.discard();
      } finally {
        _downloadProbeClient?.close();
        _downloadProbeClient = null;
        await lease.release();
      }
      if (mounted) {
        setState(
          () => _probeMessage =
              'Download di prova verificato: ${item.path}. Nessun file salvato nella cartella della coppia.',
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _probeMessage =
              'Download di prova interrotto per ${item.path}. Controlla rete e account, poi riprova.',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _fileProgress = null;
        });
      }
    }
  }

  Future<bool> _uploadItems(List<PreviewItem> items) async {
    if (_busy || !_allowed || !_foreground || items.isEmpty) return false;
    final total = items.where((item) => item.newRemoteFile).length;
    if (total == 0) return false;
    final startedAt = DateTime.now().toUtc();
    var completed = 0;
    var state = ManualRunState.interrupted;
    var issue = ManualRunIssue.other;
    var cleanupPending = false;
    var stopped = false;
    setState(() {
      _busy = true;
      _transferCancellable = true;
      _stopRequested = false;
      _error = null;
      _baselineMessage = null;
      _uploadProgress = null;
      _fileProgress = null;
      _uploading = true;
      _interruptedByBackground = false;
    });
    try {
      await _saveManualRun(
        ManualRunSummary(
          kind: ManualRunKind.uploadFiles,
          state: ManualRunState.inProgress,
          startedAt: startedAt,
          total: total,
          completed: 0,
        ),
      );
      await _services.displayAwake.setEnabled(true);
      if (!mounted || !_foreground) throw StateError('App non attiva');
      final result = await const UploadBatch().run(
        items: items,
        permitted: () => mounted && !_stopRequested && _foreground && _allowed,
        upload: _uploadOne,
        onCompleted: (done, count, pending) => _saveManualRun(
          ManualRunSummary(
            kind: ManualRunKind.uploadFiles,
            state: ManualRunState.inProgress,
            startedAt: startedAt,
            total: count,
            completed: done,
            cleanupPending: pending,
          ),
        ),
        onProgress: (completed, total, path) {
          if (mounted) {
            setState(() {
              _uploadProgress = 'Caricamento ${completed + 1} di $total: $path';
              _fileProgress = null;
            });
          }
        },
      );
      completed = result.completed;
      cleanupPending = result.cleanupPending;
      if (result.failedPath == null) {
        state = ManualRunState.completed;
      } else {
        issue = manualRunIssueFor(
          result.error!,
          interruptedByBackground: _interruptedByBackground,
          allowed: _allowed,
          foreground: _foreground,
        );
      }
      if (mounted) {
        setState(() {
          _result = null;
          final cleanup = result.cleanupPending
              ? ' Alcune informazioni temporanee non sono state eliminate.'
              : '';
          if (result.failedPath == null && !_stopRequested) {
            _baselineMessage =
                '${result.completed} file caricati e verificati su Google Drive.$cleanup';
          } else {
            _error = _stopRequested
                ? 'Interruzione richiesta. File completati: ${result.completed}. Ricalcola l’anteprima per verificare e riprendere.$cleanup'
                : _interruptedByBackground
                ? 'Caricamento in pausa perché l’app non era più in primo piano o il telefono è stato bloccato. File completati: ${result.completed}. Riapri l’app e ricalcola l’anteprima per riprendere.$cleanup'
                : 'Caricamento interrotto su ${result.failedPath}: ${uploadErrorMessage(result.error!)} File completati: ${result.completed}.$cleanup';
          }
        });
      }
    } catch (error) {
      issue = manualRunIssueFor(
        error,
        interruptedByBackground: _interruptedByBackground,
        allowed: _allowed,
        foreground: _foreground,
      );
      if (mounted) {
        setState(() {
          _result = null;
          _error = _stopRequested
              ? 'Interruzione richiesta. Ricalcola l’anteprima per verificare e riprendere.'
              : _interruptedByBackground
              ? 'Caricamento in pausa perché l’app non era più in primo piano o il telefono è stato bloccato. Riapri l’app e ricalcola l’anteprima per riprendere.'
              : 'Caricamento interrotto: ${uploadErrorMessage(error)}';
        });
      }
    } finally {
      final finishedAt = DateTime.now().toUtc();
      try {
        await _services.displayAwake.setEnabled(false);
      } catch (_) {
        // The Activity also clears the window flag when it is destroyed.
      }
      await _saveManualRun(
        ManualRunSummary(
          kind: ManualRunKind.uploadFiles,
          state: state,
          startedAt: startedAt,
          finishedAt: finishedAt,
          total: total,
          completed: completed,
          issue: state == ManualRunState.interrupted ? issue : null,
          cleanupPending: cleanupPending,
        ),
      );
      _uploading = false;
      stopped = _stopRequested;
      if (mounted) {
        setState(() {
          _busy = false;
          _transferCancellable = false;
          _stopRequested = false;
          _uploadProgress = null;
          _fileProgress = null;
        });
      }
    }
    return state == ManualRunState.completed && !stopped && !cleanupPending;
  }

  Future<void> _recoverUploadCleanup(String path) async {
    final account = widget.pair.driveAccountId;
    if (_busy ||
        !_allowed ||
        !_foreground ||
        account == null ||
        _signIn.accountId != account) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _baselineMessage = null;
    });
    HistoryStore? history;
    PolicyHttpClient? client;
    try {
      history = await _services.openHistory();
      if (history is! UploadIntentStore) {
        throw StateError('Registro dei caricamenti non disponibile');
      }
      bool permitted() =>
          mounted && _foreground && _allowed && _signIn.accountId == account;
      client = PolicyHttpClient(
        widget.driveClientFactory?.call() ?? http.Client(),
        _gate,
        widget.defaultNetwork,
        widget.pair.networkPolicy,
      );
      final lookup = DriveLookup(
        client: client,
        headers: _signIn.headers,
        networkPermitted: permitted,
      );
      final paths = DriveFolderPath(lookup);
      final parts = path.split('/');
      final parentPath = parts.take(parts.length - 1).join('/');
      final parent = await paths.resolveVerified(
        rootId: widget.pair.driveFolderId,
        relativePath: parentPath,
        networkPermitted: permitted,
      );
      if (parent == null) throw StateError('Cartella Drive non disponibile');
      final ids = DriveIdReservations(
        client: client,
        headers: _signIn.headers,
        vault: _services.vault,
      );
      final operation = NewFileUpload(
        guard: _mutationGuard,
        history: history,
        intents: history as UploadIntentStore,
        lookup: lookup,
        ids: ids,
        uploader: ResumableDriveUpload(
          client: client,
          headers: _signIn.headers,
          sessions: SecureUploadSessions(vault: _services.vault),
        ),
        checksum: DriveChecksumResolver(
          client: client,
          headers: _signIn.headers,
        ),
      );
      Future<bool> verifyParent() async =>
          await paths.resolveVerified(
            rootId: widget.pair.driveFolderId,
            relativePath: parentPath,
            networkPermitted: permitted,
          ) ==
          parent;
      final hasBaseline = (await history.load(
        widget.pair.id,
      )).containsKey(path);
      var cleanupPending = false;
      if (hasBaseline) {
        await operation.recoverCompletedCleanup(
          pairId: widget.pair.id,
          expectedAccountId: account,
          currentAccountId: () => _signIn.accountId,
          parentId: parent,
          relativePath: path,
          networkPermitted: permitted,
          verifyParent: verifyParent,
        );
      } else {
        final recovered = await operation.recoverUploadedVersion(
          pairId: widget.pair.id,
          expectedAccountId: account,
          currentAccountId: () => _signIn.accountId,
          parentId: parent,
          relativePath: path,
          networkPermitted: permitted,
          verifyParent: verifyParent,
          verifyLocal: () => path.contains('/')
              ? _services.local.inspectRelativeFile(
                  widget.pair.localTreeUri,
                  path,
                )
              : _services.local.inspectRootFile(widget.pair.localTreeUri, path),
        );
        cleanupPending = recovered.cleanupPending;
      }
      final pending = await (history as UploadIntentStore).pendingUploadPaths(
        widget.pair.id,
      );
      if (mounted) {
        setState(() {
          _pendingUploads = pending;
          _result = null;
          _baselineMessage = cleanupPending
              ? 'Caricamento verificato per $path; la pulizia è ancora da completare.'
              : 'Caricamento verificato per $path. Ricalcola l’anteprima.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Verifica non completata: il caricamento potrebbe richiedere ancora la ripresa o una verifica manuale. Conserva file e coppia.',
        );
      }
    } finally {
      client?.close();
      await history?.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _uploadOne(PreviewItem item) async {
    HistoryStore? history;
    PolicyHttpClient? client;
    try {
      final account = widget.pair.driveAccountId;
      if (account == null || _signIn.accountId != account) {
        throw StateError('Accedi nuovamente e verifica l’account Google');
      }
      final expected = item.localVersion;
      if (expected == null) throw StateError('Anteprima non valida');
      // openSource re-scans and checks the preview fingerprint before opening.
      final source = await _services.local.openSource(
        widget.pair.localTreeUri,
        item.path,
        expected,
      );
      if (!_allowed || !_foreground || !mounted || _stopRequested) {
        throw StateError('Trasferimento interrotto');
      }
      client = PolicyHttpClient(
        widget.driveClientFactory?.call() ?? http.Client(),
        _gate,
        widget.defaultNetwork,
        widget.pair.networkPolicy,
      );
      _uploadClient = client;
      history = await _services.openHistory();
      if (history is! UploadIntentStore) {
        throw StateError('Registro dei caricamenti non disponibile');
      }
      bool permitted() =>
          mounted &&
          !_stopRequested &&
          _foreground &&
          _allowed &&
          _signIn.accountId == account;
      final sessions = SecureUploadSessions(vault: _services.vault);
      final lookup = DriveLookup(
        client: client,
        headers: _signIn.headers,
        networkPermitted: permitted,
      );
      final ids = DriveIdReservations(
        client: client,
        headers: _signIn.headers,
        vault: _services.vault,
      );
      final pathResolver = DriveFolderPath(lookup);
      final parts = item.path.split('/');
      final parentPath = parts.take(parts.length - 1).join('/');
      final verifiedRoot = await pathResolver.resolveVerified(
        rootId: widget.pair.driveFolderId,
        relativePath: '',
        networkPermitted: permitted,
      );
      if (verifiedRoot == null) {
        throw StateError('Cartella Drive non disponibile');
      }
      final creator = DriveFolderCreator(
        client: client,
        headers: _signIn.headers,
        lookup: lookup,
        ids: ids,
        guard: _mutationGuard,
      );
      final parent = await pathResolver.ensure(
        rootId: verifiedRoot,
        relativePath: parentPath,
        networkPermitted: permitted,
        ensureFolder: (parentId, name) => creator.ensureFolder(
          pairId: widget.pair.id,
          expectedAccountId: account,
          currentAccountId: _signIn.accountId ?? '',
          parentId: parentId,
          name: name,
          networkPermitted: permitted,
        ),
      );
      final operation = NewFileUpload(
        guard: _mutationGuard,
        history: history,
        intents: history as UploadIntentStore,
        lookup: lookup,
        ids: ids,
        uploader: ResumableDriveUpload(
          client: client,
          headers: _signIn.headers,
          sessions: sessions,
        ),
        checksum: DriveChecksumResolver(
          client: client,
          headers: _signIn.headers,
        ),
      );
      final result = await operation.run(
        pairId: widget.pair.id,
        expectedAccountId: account,
        currentAccountId: () => _signIn.accountId,
        parentId: parent,
        relativePath: item.path,
        expectedLocal: expected,
        source: source,
        networkPermitted: permitted,
        onProgress: (sent, total) {
          if (mounted && total > 0) {
            setState(() => _fileProgress = sent / total);
          }
        },
        verifyLocal: () async {
          return item.path.contains('/')
              ? _services.local.inspectRelativeFile(
                  widget.pair.localTreeUri,
                  item.path,
                )
              : _services.local.inspectRootFile(
                  widget.pair.localTreeUri,
                  item.path,
                );
        },
        verifyParent: () async =>
            await pathResolver.resolveVerified(
              rootId: widget.pair.driveFolderId,
              relativePath: parentPath,
              networkPermitted: permitted,
            ) ==
            parent,
      );
      return result.cleanupPending;
    } finally {
      client?.close();
      _uploadClient = null;
      await history?.close();
    }
  }

  Future<void> _createEmptyDirectories(List<String> paths) async {
    if (_busy || !_allowed || !_foreground || paths.isEmpty) return;
    final startedAt = DateTime.now().toUtc();
    var state = ManualRunState.interrupted;
    var issue = ManualRunIssue.other;
    setState(() {
      _busy = true;
      _uploading = true;
      _interruptedByBackground = false;
      _error = null;
      _baselineMessage = null;
    });
    PolicyHttpClient? client;
    var completed = 0;
    try {
      await _saveManualRun(
        ManualRunSummary(
          kind: ManualRunKind.createDirectories,
          state: ManualRunState.inProgress,
          startedAt: startedAt,
          total: paths.length,
          completed: 0,
        ),
      );
      await _services.displayAwake.setEnabled(true);
      final account = widget.pair.driveAccountId;
      if (account == null || _signIn.accountId != account) {
        throw StateError('Accedi nuovamente e verifica l’account Google');
      }
      bool permitted() =>
          mounted && _foreground && _allowed && _signIn.accountId == account;
      if (!permitted()) {
        throw StateError('Rete non consentita o app non attiva');
      }
      client = PolicyHttpClient(
        http.Client(),
        _gate,
        widget.defaultNetwork,
        widget.pair.networkPolicy,
      );
      _uploadClient = client;
      final lookup = DriveLookup(
        client: client,
        headers: _signIn.headers,
        networkPermitted: permitted,
      );
      final creator = DriveFolderCreator(
        client: client,
        headers: _signIn.headers,
        lookup: lookup,
        ids: DriveIdReservations(
          client: client,
          headers: _signIn.headers,
          vault: _services.vault,
        ),
        guard: _mutationGuard,
      );
      final resolver = DriveFolderPath(lookup);
      for (final path in paths) {
        if (mounted) {
          setState(
            () => _uploadProgress =
                'Creazione cartella ${completed + 1} di ${paths.length}: $path',
          );
        }
        await const EmptyDirectoryUpload().run(
          path: path,
          permitted: permitted,
          scan: () => _services.local.scan(widget.pair.localTreeUri),
          create: (folderPath) async {
            await resolver.ensureVerified(
              rootId: widget.pair.driveFolderId,
              relativePath: folderPath,
              networkPermitted: permitted,
              ensureFolder: (parent, name) => creator.ensureFolder(
                pairId: widget.pair.id,
                expectedAccountId: account,
                currentAccountId: _signIn.accountId ?? '',
                parentId: parent,
                name: name,
                networkPermitted: permitted,
              ),
            );
          },
        );
        completed++;
        await _saveManualRun(
          ManualRunSummary(
            kind: ManualRunKind.createDirectories,
            state: ManualRunState.inProgress,
            startedAt: startedAt,
            total: paths.length,
            completed: completed,
          ),
        );
      }
      state = ManualRunState.completed;
      if (mounted) {
        setState(
          () => _baselineMessage =
              '$completed cartelle create o già presenti su Drive.',
        );
      }
    } catch (error) {
      issue = manualRunIssueFor(
        error,
        interruptedByBackground: _interruptedByBackground,
        allowed: _allowed,
        foreground: _foreground,
      );
      if (mounted) {
        setState(
          () => _error = _interruptedByBackground
              ? 'Creazione interrotta perché l’app non era più in primo piano. Ricalcola l’anteprima per riprendere. Cartelle completate: $completed.'
              : 'Creazione delle cartelle interrotta: ${directoryErrorMessage(error)} Cartelle completate: $completed.',
        );
      }
    } finally {
      final finishedAt = DateTime.now().toUtc();
      client?.close();
      _uploadClient = null;
      try {
        await _services.displayAwake.setEnabled(false);
      } catch (_) {}
      await _saveManualRun(
        ManualRunSummary(
          kind: ManualRunKind.createDirectories,
          state: state,
          startedAt: startedAt,
          finishedAt: finishedAt,
          total: paths.length,
          completed: completed,
          issue: state == ManualRunState.interrupted ? issue : null,
        ),
      );
      _uploading = false;
      if (mounted) {
        setState(() {
          _result = null;
          _busy = false;
          _uploadProgress = null;
        });
      }
    }
  }

  Future<void> _saveManualRun(ManualRunSummary summary) async {
    try {
      await _manualRuns.save(widget.pair.id, summary);
      if (mounted && _runStatusWarning != null) {
        setState(() => _runStatusWarning = null);
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _runStatusWarning =
              'Impossibile salvare l’esito dell’operazione.',
        );
      }
    }
  }

  Future<void> _run() async {
    if (!_allowed || _busy) return;
    if (widget.pair.driveAccountId == null) {
      setState(
        () => _error =
            'Modifica la coppia e seleziona nuovamente la cartella Drive per associare l’account.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
      _baselineMessage = null;
      _pendingDownloads = const [];
      _pendingUploads = const [];
      _pendingDirectories = const [];
    });
    HistoryStore? history;
    PolicyHttpClient? client;
    try {
      final clientId = await GoogleClientId.load() ?? '';
      await _signIn.signIn(webClientId: clientId);
      if (_signIn.accountId != widget.pair.driveAccountId) {
        throw StateError(
          'L’account scelto è diverso da quello associato alla coppia',
        );
      }
      bool previewAllowed() =>
          _allowed && _signIn.accountId == widget.pair.driveAccountId;
      if (!previewAllowed()) throw StateError('Rete o account non consentiti');
      if (!mounted) return;
      final openedHistory = await _services.openHistory();
      history = openedHistory;
      if (openedHistory is UploadIntentStore) {
        final uploads = await (openedHistory as UploadIntentStore)
            .pendingUploadPaths(widget.pair.id);
        if (mounted) setState(() => _pendingUploads = uploads);
      }
      final pending = openedHistory is DownloadRecoveryStore
          ? await (openedHistory as DownloadRecoveryStore).pendingDownloads(
              widget.pair.id,
            )
          : <PendingDownload>[];
      final directories = openedHistory is LocalDirectoryRecoveryStore
          ? await (openedHistory as LocalDirectoryRecoveryStore)
                .pendingLocalDirectories(widget.pair.id)
          : <PendingLocalDirectory>[];
      if (pending.isNotEmpty || directories.isNotEmpty) {
        if (mounted) {
          setState(() {
            _pendingDownloads = pending;
            _pendingDirectories = directories;
          });
        }
        return;
      }
      client = PolicyHttpClient(
        widget.driveClientFactory?.call() ?? http.Client(),
        _gate,
        widget.defaultNetwork,
        widget.pair.networkPolicy,
      );
      _previewClient = client;
      final inventory = DriveInventory(
        client: client,
        headers: _signIn.headers,
        networkPermitted: previewAllowed,
      );
      final resolver = DriveChecksumResolver(
        client: client,
        headers: _signIn.headers,
      );
      final reservations = DriveIdReservations(
        client: client,
        headers: _signIn.headers,
        vault: _services.vault,
      );
      final pathResolver = DriveFolderPath(
        DriveLookup(
          client: client,
          headers: _signIn.headers,
          networkPermitted: previewAllowed,
        ),
      );
      final preview = SyncPreview(
        localScan: () => _services.local.scan(widget.pair.localTreeUri),
        driveScan: () => inventory.scan(widget.pair.driveFolderId),
        checksum: (file, allowed) =>
            resolver.resolve(file, networkPermitted: allowed),
        history: openedHistory,
        canResume: (path, local, remote) async {
          final parts = path.split('/');
          final parentPath = parts.take(parts.length - 1).join('/');
          final canonicalParent = await pathResolver.resolve(
            rootId: widget.pair.driveFolderId,
            relativePath: parentPath,
            networkPermitted: previewAllowed,
          );
          if (canonicalParent == null) return false;
          final identity = newUploadIdentity(
            widget.pair.id,
            widget.pair.driveAccountId!,
            canonicalParent,
            path,
            local.fingerprint,
          );
          return await reservations.findReserved(identity) == remote.id;
        },
      );
      final result = await preview.inspect(
        pairId: widget.pair.id,
        direction: widget.pair.direction,
        networkPermitted: previewAllowed,
      );
      if (!previewAllowed()) throw StateError('Rete o account non consentiti');
      if (mounted) setState(() => _result = result);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error =
              'Anteprima non disponibile: ${previewErrorMessage(error)}',
        );
      }
    } finally {
      client?.close();
      _previewClient = null;
      try {
        await history?.close();
      } catch (_) {
        if (mounted) {
          setState(() => _error = 'Errore durante la chiusura dello storico');
        }
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _recoverPublished(PendingDownload item) async {
    final inspectLocal = _services.inspectPublishedLocal;
    final account = widget.pair.driveAccountId;
    if (_busy ||
        !_foreground ||
        !_allowed ||
        inspectLocal == null ||
        account == null ||
        _signIn.accountId != account ||
        item.phase != 'published') {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    HistoryStore? history;
    PolicyHttpClient? client;
    bool permitted() =>
        mounted && _foreground && _allowed && _signIn.accountId == account;
    try {
      history = await _services.openHistory();
      if (history is! DownloadRecoveryStore) {
        throw StateError('Recupero non disponibile');
      }
      client = PolicyHttpClient(
        widget.driveClientFactory?.call() ?? http.Client(),
        _gate,
        widget.defaultNetwork,
        widget.pair.networkPolicy,
      );
      _downloadProbeClient = client;
      final remote = DriveRecoveryInspector(
        lookup: DriveLookup(
          client: client,
          headers: _signIn.headers,
          networkPermitted: permitted,
        ),
        checksum: DriveChecksumResolver(
          client: client,
          headers: _signIn.headers,
        ),
        permitted: permitted,
      );
      void verifyPair(PublishedDownload record) {
        if (record.localRoot != widget.pair.localTreeUri ||
            record.remoteRoot != widget.pair.driveFolderId ||
            record.accountId != account) {
          throw StateError('Coppia cambiata');
        }
      }

      await (history as DownloadRecoveryStore).recoverPublishedDownload(
        pairId: widget.pair.id,
        path: item.path,
        guard: _services.runGuard,
        currentAccountId: () => _signIn.accountId,
        permitted: permitted,
        inspectLocal: (record) {
          verifyPair(record);
          return inspectLocal(record);
        },
        inspectRemote: (record) {
          verifyPair(record);
          return remote.inspect(record);
        },
      );
      final remaining = await (history as DownloadRecoveryStore)
          .pendingDownloads(widget.pair.id);
      if (mounted) {
        setState(() {
          _pendingDownloads = remaining;
          _baselineMessage =
              'Download verificato e registrato. Calcola di nuovo l’anteprima.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Recupero non completato: controlla rete, account e file, poi riprova. Nessun file è stato modificato.',
        );
      }
    } finally {
      client?.close();
      _downloadProbeClient = null;
      try {
        await history?.close();
      } catch (_) {
        if (mounted) {
          setState(() => _error = 'Errore durante la chiusura dello storico');
        }
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cancelPreparedDownload(PendingDownload item) async {
    if (_busy || item.phase != 'prepared') return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Annullare il download?'),
        content: const Text(
          'Il download non ha ancora creato un file nella cartella del telefono. Verrà rimossa solo l’operazione in attesa; nessun file sul telefono o su Drive sarà eliminato.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Indietro'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Annulla download'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    HistoryStore? history;
    try {
      history = await _services.openHistory();
      if (history is! DownloadRecoveryStore) {
        throw StateError('Registro non disponibile');
      }
      await (history as DownloadRecoveryStore).cancelPreparedDownload(
        pairId: widget.pair.id,
        path: item.path,
        guard: _services.runGuard,
      );
      final remaining = await (history as DownloadRecoveryStore)
          .pendingDownloads(widget.pair.id);
      if (mounted) {
        setState(() {
          _pendingDownloads = remaining;
          _baselineMessage =
              'Download annullato. Calcola di nuovo l’anteprima.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Impossibile annullare il download: l’operazione potrebbe essere cambiata. Calcola di nuovo l’anteprima.',
        );
      }
    } finally {
      try {
        await history?.close();
      } catch (_) {
        if (mounted) {
          setState(() => _error = 'Errore durante la chiusura dello storico');
        }
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _forgetUncertainDownload(PendingDownload item) async {
    if (_busy || item.phase != 'creating') return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Controlla la creazione incerta'),
        content: Text(
          'Android non ha confermato la creazione di ${item.path}. Controlla la cartella di prova con l’app File: verifica che il file non sia presente e controlla anche eventuali nomi diversi. DriveSync ricontrollerà il percorso e rimuoverà solo la registrazione, senza modificare o eliminare file.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Indietro'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Ho controllato'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    HistoryStore? history;
    try {
      history = await _services.openHistory();
      if (history is! DownloadRecoveryStore) {
        throw StateError('Registro non disponibile');
      }
      await (history as DownloadRecoveryStore).forgetUncertainDownload(
        pairId: widget.pair.id,
        path: item.path,
        localRoot: widget.pair.localTreeUri,
        guard: _services.runGuard,
        isAbsent: (root, path) async =>
            await _services.local.inspectFileIfPresent(root, path) == null,
      );
      final remaining = await (history as DownloadRecoveryStore)
          .pendingDownloads(widget.pair.id);
      if (mounted) {
        setState(() {
          _pendingDownloads = remaining;
          _baselineMessage =
              'Registrazione rimossa. Calcola di nuovo l’anteprima.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Non è stato possibile rimuovere la registrazione: il file potrebbe essere presente, la cartella non accessibile o l’operazione cambiata. Nessun file è stato modificato.',
        );
      }
    } finally {
      try {
        await history?.close();
      } catch (_) {
        if (mounted) {
          setState(() => _error = 'Errore durante la chiusura dello storico');
        }
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resolvePendingDirectory(PendingLocalDirectory item) async {
    final inspect = _services.inspectLocalDirectory;
    if (_busy ||
        inspect == null ||
        !{'creating', 'created'}.contains(item.phase)) {
      return;
    }
    final uncertain = item.phase == 'creating';
    if (uncertain) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Controlla la cartella'),
          content: Text(
            'Android non ha confermato la creazione di ${item.path}. Controlla la cartella di prova con l’app File, inclusi eventuali nomi diversi. DriveSync rimuoverà solo la registrazione se il percorso previsto risulta assente; non eliminerà file o cartelle.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Indietro'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Ho controllato'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    HistoryStore? history;
    try {
      history = await _services.openHistory();
      if (history is! LocalDirectoryRecoveryStore) {
        throw StateError('Registro non disponibile');
      }
      await (history as LocalDirectoryRecoveryStore).resolvePendingDirectory(
        pairId: widget.pair.id,
        path: item.path,
        localRoot: widget.pair.localTreeUri,
        expectAbsent: uncertain,
        guard: _services.runGuard,
        inspect: inspect,
      );
      final remaining = await (history as LocalDirectoryRecoveryStore)
          .pendingLocalDirectories(widget.pair.id);
      if (mounted) {
        setState(() {
          _pendingDirectories = remaining;
          _baselineMessage =
              'Controllo completato. Calcola di nuovo l’anteprima.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Controllo non completato: la cartella potrebbe essere cambiata o non accessibile. Nessun file o cartella è stato modificato.',
        );
      }
    } finally {
      try {
        await history?.close();
      } catch (_) {
        if (mounted) {
          setState(() => _error = 'Errore durante la chiusura dello storico');
        }
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _recognizeMatchingFiles() async {
    if (_busy || !_allowed || !_foreground) return;
    if (_result == null || _hasUnreconciledUploads) return;
    final account = widget.pair.driveAccountId;
    if (account == null || _signIn.accountId != account) {
      setState(
        () => _error = 'Accedi nuovamente con l’account associato alla coppia.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _baselineMessage = null;
      _result = null;
    });
    HistoryStore? history;
    PolicyHttpClient? client;
    try {
      bool allowed() =>
          mounted && _foreground && _allowed && _signIn.accountId == account;
      if (!allowed()) throw StateError('Rete o account non consentiti');
      await _services.displayAwake.setEnabled(true);
      if (!allowed()) throw StateError('Rete o account non consentiti');
      history = await _services.openHistory();
      if (!allowed()) throw StateError('Rete o account non consentiti');
      if (history is! UploadIntentStore) {
        throw StateError('Registro dei caricamenti non disponibile');
      }
      client = PolicyHttpClient(
        widget.driveClientFactory?.call() ?? http.Client(),
        _gate,
        widget.defaultNetwork,
        widget.pair.networkPolicy,
      );
      _baselineClient = client;
      final matches =
          await DriveInitialBaseline(
            client: client,
            auth: _signIn,
            local: _services.local,
            history: history,
            guard: _mutationGuard,
            vault: _services.vault,
            intents: history as UploadIntentStore,
          ).recordMatches(
            pairId: widget.pair.id,
            localTree: widget.pair.localTreeUri,
            driveRoot: widget.pair.driveFolderId,
            expectedAccountId: account,
            permitted: allowed,
          );
      if (mounted) {
        setState(
          () => _baselineMessage =
              'Nuove corrispondenze registrate: ${matches.length}. Calcola di nuovo l’anteprima.',
        );
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is PendingDownloadsExist
              ? 'Ci sono download o cartelle da controllare. Calcola di nuovo l’anteprima per visualizzarli.'
              : error is PendingUploadRecovery
              ? 'Un caricamento richiede recupero. Ricalcola l’anteprima e riprendilo prima di riconoscere i file identici.'
              : error is StateError &&
                    error.message ==
                        'Inventario Drive contiene elementi non supportati'
              ? 'Sono presenti elementi Google non supportati: nessuna corrispondenza è stata registrata.'
              : 'Riconoscimento non completato. Controlla rete, account e cartelle, poi riprova.',
        );
      }
    } finally {
      client?.close();
      if (identical(_baselineClient, client)) _baselineClient = null;
      try {
        await history?.close();
      } catch (_) {
        /* preserve the operation result */
      }
      try {
        await _services.displayAwake.setEnabled(false);
      } catch (_) {
        /* best effort */
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  String _label(SyncAction action) => switch (action) {
    SyncAction.upload => 'Caricamento verso Drive',
    SyncAction.download => 'Download sul telefono',
    SyncAction.deleteLocal => 'Eliminazione sul telefono',
    SyncAction.deleteCloud => 'Eliminazione su Drive',
    SyncAction.conflict => 'Conflitto da controllare',
    SyncAction.none => 'Nessuna operazione',
  };

  Future<void> _probeDisposableAppend() async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Prova scrittura download'),
        content: const Text(
          'Scegli una cartella vuota dedicata alle prove, non sincronizzata. Verrà creato un piccolo file binario per verificare la scrittura in due blocchi e la ripresa. Potrai eliminarlo manualmente. Non selezionare cartelle con file personali.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annulla'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Scegli cartella di prova'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _probeMessage = null;
    });
    try {
      final tree = await _services.local.pickFolder();
      if (tree == null) return;
      final result = await _services.local.probeDisposableAppend(tree);
      if (mounted) {
        final explanation = switch (result.issue) {
          'folder_not_empty' =>
            'La cartella scelta non è vuota: scegli una cartella vuota dedicata.',
          'busy' => 'Un’altra operazione è in corso: attendi che termini.',
          'access' =>
            'L’accesso alla cartella di prova non è disponibile. Controlla i permessi.',
          'lock' =>
            'Non è stato possibile rilasciare il blocco della prova. Chiudi completamente e riapri l’app.',
          _ => 'Non è stato possibile completare o verificare la prova.',
        };
        setState(
          () => _probeMessage = result.passed
              ? 'Prova di scrittura e ripresa riuscita. File di prova: ${result.name}. Puoi eliminarlo manualmente. Il download non è ancora abilitato.'
              : '$explanation Potrebbe essere stato creato il file ${result.name} nella cartella scelta: controlla ed eliminalo manualmente se presente.',
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _probeMessage =
              'Prova non disponibile. Nella cartella di prova controlla se è stato creato un file con nome drivesync-prova e, se presente, eliminalo manualmente.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _probeLocalAppend() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _probeMessage = null;
    });
    try {
      final snapshot = await _services.local.scan(widget.pair.localTreeUri);
      if (!mounted) return;
      if (snapshot.files.isEmpty) {
        setState(
          () => _probeMessage =
              'Nessun file trovato nella cartella sul telefono associata alla coppia. Copia lì un piccolo file di prova e ripeti la verifica: un file presente solo su Drive non è ancora sul telefono.',
        );
        return;
      }
      final files = snapshot.files.map((file) => file.path).toList()..sort();
      final selected = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Scegli un file di prova'),
          content: SizedBox(
            width: double.maxFinite,
            height: 320,
            child: ListView.builder(
              itemCount: files.length,
              itemBuilder: (context, index) => ListTile(
                title: Text(files[index]),
                onTap: () => Navigator.pop(context, files[index]),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Annulla'),
            ),
          ],
        ),
      );
      if (selected == null || !mounted) return;
      final available = await _services.local.probeNonDestructiveAppendAccess(
        widget.pair.localTreeUri,
        selected,
      );
      if (mounted) {
        setState(
          () => _probeMessage = available
              ? 'Accesso in aggiunta disponibile per il file scelto. La verifica non garantisce ancora un download sicuro.'
              : 'Accesso in aggiunta non disponibile per il file scelto. Non è stato scritto alcun contenuto.',
        );
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _probeMessage =
              localErrorMessage(error) ??
              'Verifica non disponibile. Controlla l’accesso alla cartella e riprova.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Anteprima sincronizzazione')),
    body: SafeArea(
      top: false,
      left: false,
      right: false,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'L’anteprima non modifica i file. Usa cartelle di prova e mantieni l’app in primo piano durante i trasferimenti.',
          ),
          const Text(
            'Sono disponibili solo nuovi file e cartelle vuote; aggiornamenti ed eliminazioni non sono ancora attivi.',
          ),
          if (kDebugMode &&
              defaultTargetPlatform == TargetPlatform.android) ...[
            ExpansionTile(
              key: const ValueKey('preview-diagnostics'),
              title: const Text('Strumenti di diagnostica'),
              children: [
                const Text(
                  'La verifica di compatibilità richiede un file già presente sul telefono. La prova di scrittura usa una cartella vuota dedicata.',
                ),
                TextButton(
                  onPressed: !_busy ? _probeLocalAppend : null,
                  child: const Text('Verifica compatibilità download'),
                ),
                TextButton(
                  onPressed: !_busy ? _probeDisposableAppend : null,
                  child: const Text('Prova scrittura in cartella di test'),
                ),
              ],
            ),
            if (_probeMessage != null) Text(_probeMessage!),
            const SizedBox(height: 8),
          ],
          Text(
            networkAvailabilityMessage(
              effectivePolicy(widget.defaultNetwork, widget.pair.networkPolicy),
              _gate.current,
            ),
            style: _allowed
                ? null
                : TextStyle(color: Theme.of(context).colorScheme.error),
          ),
          FilledButton(
            onPressed: _allowed && !_busy ? _run : null,
            child: const Text('Accedi e calcola anteprima'),
          ),
          if (_busy) const LinearProgressIndicator(),
          if (_transferCancellable)
            TextButton(
              onPressed: _stopRequested ? null : _stopTransfer,
              child: Text(
                _stopRequested
                    ? 'Interruzione in corso…'
                    : 'Interrompi trasferimento',
              ),
            ),
          if (_uploadProgress != null) Text(_uploadProgress!),
          if (_fileProgress != null)
            Text('File corrente: ${(_fileProgress! * 100).round()}%'),
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (_runStatusWarning != null) Text(_runStatusWarning!),
          if (_baselineMessage != null) Text(_baselineMessage!),
          if (_pendingUploads.isNotEmpty) ...[
            const Text(
              'Caricamenti da verificare: se il file è invariato puoi provare a riprenderlo dall’anteprima. Se è cambiato, verifica se la versione precedente è già presente su Drive. Conserva i file e la coppia fino alla verifica.',
            ),
            for (final path in _pendingUploads)
              ListTile(
                leading: const Icon(Icons.pending_outlined),
                title: Text(path),
                subtitle: const Text('Caricamento da riconciliare'),
                trailing: TextButton(
                  onPressed: !_busy && _allowed && _foreground
                      ? () => _recoverUploadCleanup(path)
                      : null,
                  child: const Text('Verifica caricamento'),
                ),
              ),
          ],
          if (_pendingDirectories.isNotEmpty) ...[
            const Text(
              'Ci sono creazioni di cartelle locali da controllare prima di proseguire.',
            ),
            for (final directory in _pendingDirectories)
              ListTile(
                title: Text(directory.path),
                subtitle: Text(
                  directory.phase == 'created'
                      ? 'Cartella creata da verificare.'
                      : 'Creazione con esito incerto.',
                ),
                trailing: _services.inspectLocalDirectory == null
                    ? null
                    : TextButton(
                        onPressed: !_busy
                            ? () => _resolvePendingDirectory(directory)
                            : null,
                        child: Text(
                          directory.phase == 'created'
                              ? 'Verifica'
                              : 'Controlla',
                        ),
                      ),
              ),
          ],
          if (_pendingDownloads.isNotEmpty) ...[
            const Text(
              'Ci sono download interrotti da controllare prima di calcolare l’anteprima. I file potrebbero essere incompleti: non modificarli mentre sono in corso verifiche.',
            ),
            for (final pending in _pendingDownloads) ...[
              ListTile(
                title: Text(pending.path),
                subtitle: Text(
                  pending.phase == 'published'
                      ? 'File pubblicato: verifica e registra il risultato.'
                      : {
                              'prepared',
                              'created',
                              'publishing',
                            }.contains(pending.phase) &&
                            _services.experimentalDownload != null
                      ? 'Prova di download interrotta: puoi tentare la ripresa.'
                      : 'Download interrotto: recupero automatico non ancora disponibile.',
                ),
                trailing:
                    pending.phase == 'published' &&
                        _services.inspectPublishedLocal != null
                    ? TextButton(
                        onPressed: !_busy && _allowed && _foreground
                            ? () => _recoverPublished(pending)
                            : null,
                        child: const Text('Verifica e recupera'),
                      )
                    : {
                            'prepared',
                            'created',
                            'publishing',
                          }.contains(pending.phase) &&
                          _services.experimentalDownload != null
                    ? TextButton(
                        onPressed: !_busy && _allowed && _foreground
                            ? () => _experimentalDownload(pending.path, null)
                            : null,
                        child: const Text('Riprendi prova'),
                      )
                    : null,
              ),
              if (pending.phase == 'prepared')
                TextButton(
                  onPressed: !_busy
                      ? () => _cancelPreparedDownload(pending)
                      : null,
                  child: Text('Annulla download: ${pending.path}'),
                ),
              if (pending.phase == 'creating')
                TextButton(
                  onPressed: !_busy
                      ? () => _forgetUncertainDownload(pending)
                      : null,
                  child: Text('Controlla creazione incerta: ${pending.path}'),
                ),
            ],
          ],
          if (_result != null) ...[
            const SizedBox(height: 12),
            Text(
              'Risultato dell’anteprima',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text(
              'File da caricare: ${_result!.items.where((item) => item.newRemoteFile).length}',
            ),
            Text(
              'File da scaricare: ${_result!.items.where((item) => item.newLocalFile != null).length}',
            ),
            Text(
              'Cartelle vuote da creare: ${_result!.localEmptyDirectories.length + _result!.remoteEmptyDirectories.length}',
            ),
            if (_result!.matchingUntrackedFiles > 0) ...[
              Text(
                'File identici da registrare: ${_result!.matchingUntrackedFiles}',
              ),
              if (_result!.unsupported.isEmpty)
                TextButton(
                  onPressed:
                      _allowed &&
                          !_busy &&
                          _foreground &&
                          !_hasUnreconciledUploads
                      ? _recognizeMatchingFiles
                      : null,
                  child: const Text('Riconosci file già identici'),
                )
              else
                const Text(
                  'Il riconoscimento non è disponibile con elementi Google non supportati.',
                ),
            ],
            if (_hasUnreconciledUploads)
              const Text(
                'Completa o riprendi i caricamenti interrotti prima di riconoscere i file identici.',
              ),
            if (_result!.items.any(
              (item) => !item.newRemoteFile && item.newLocalFile == null,
            ))
              Text(
                'Altri file da controllare: ${_result!.items.where((item) => !item.newRemoteFile && item.newLocalFile == null).length}',
              ),
            if (_result!.items.isEmpty &&
                _result!.emptyDirectoriesNotSynced.isEmpty &&
                _result!.unsupported.isEmpty)
              const Text(
                'Nessun file da trasferire o cartella vuota da creare.',
              ),
            if (_services.experimentalDownload != null &&
                _result!.items.any(
                  (item) => item.newRemoteFile || item.newLocalFile != null,
                ))
              FilledButton(
                onPressed: _allowed && !_busy && _foreground
                    ? () => _syncNewFiles(_result!.items)
                    : null,
                child: const Text('Sincronizza nuovi file per prova'),
              ),
            ExpansionTile(
              key: const ValueKey('preview-actions'),
              title: const Text('Altre azioni'),
              children: [
                const Text(
                  'Il riconoscimento registra i file già identici senza modificarli.',
                ),
                if (_result!.matchingUntrackedFiles == 0 ||
                    _result!.unsupported.isNotEmpty)
                  TextButton(
                    onPressed:
                        _allowed &&
                            !_busy &&
                            _foreground &&
                            !_hasUnreconciledUploads &&
                            _result!.unsupported.isEmpty
                        ? _recognizeMatchingFiles
                        : null,
                    child: const Text('Riconosci file già identici'),
                  ),
                if (_result!.items.any((item) => item.newRemoteFile))
                  FilledButton(
                    onPressed: _allowed && !_busy && _foreground
                        ? () => _uploadItems(
                            _result!.items
                                .where((item) => item.newRemoteFile)
                                .toList(),
                          )
                        : null,
                    child: const Text('Carica tutti i file disponibili'),
                  ),
                if (_services.experimentalDownload != null &&
                    _result!.items.any((item) => item.newLocalFile != null))
                  FilledButton(
                    onPressed: _allowed && !_busy && _foreground
                        ? () => _experimentalDownloads(
                            _result!.items
                                .where((item) => item.newLocalFile != null)
                                .map(
                                  (item) => (
                                    path: item.path,
                                    preview: item.newLocalFile,
                                  ),
                                )
                                .toList(),
                          )
                        : null,
                    child: const Text(
                      'Scarica tutti i file disponibili per prova',
                    ),
                  ),
              ],
            ),
            if (_result!.items.isNotEmpty)
              ExpansionTile(
                key: const ValueKey('preview-files'),
                title: const Text('Dettagli dei file'),
                children: [
                  for (final item in _result!.items) ...[
                    ListTile(
                      title: Text(item.path),
                      subtitle: Text(
                        item.conflictReason ==
                                PreviewConflictReason.destinationMissing
                            ? 'File non più presente ${widget.pair.direction == SyncDirection.localToCloud ? 'su Drive' : 'sul telefono'}: controlla prima di proseguire'
                            : item.conflictReason ==
                                  PreviewConflictReason.destinationModified
                            ? 'File modificato ${widget.pair.direction == SyncDirection.localToCloud ? 'su Drive' : 'sul telefono'}: controlla prima di proseguire'
                            : item.action == SyncAction.upload &&
                                  item.remoteExists &&
                                  !item.newRemoteFile
                            ? 'File già presente su Drive: aggiornamento non ancora disponibile'
                            : item.action == SyncAction.download &&
                                  item.newLocalFile == null
                            ? 'Aggiornamento o ripristino sul telefono'
                            : _label(item.action),
                      ),
                      trailing: item.newRemoteFile
                          ? TextButton(
                              onPressed: _allowed && !_busy
                                  ? () => _uploadItems([item])
                                  : null,
                              child: const Text('Carica / riprendi'),
                            )
                          : _services.openDownloadProbeDirectory != null &&
                                item.newLocalFile != null &&
                                item.newLocalFile!.size <=
                                    _downloadProbeMaxBytes
                          ? TextButton(
                              onPressed: _allowed && !_busy && _foreground
                                  ? () => _probeDownload(item)
                                  : null,
                              child: const Text('Prova download'),
                            )
                          : null,
                    ),
                    if (item.newLocalFile != null &&
                        _services.experimentalDownload != null &&
                        item.missingLocalParent != null)
                      Text(
                        'Sarà creata sul telefono la cartella: ${item.missingLocalParent}',
                      ),
                    if (item.newLocalFile != null &&
                        _services.experimentalDownload != null)
                      TextButton(
                        onPressed: _allowed && !_busy && _foreground
                            ? () => _experimentalDownload(
                                item.path,
                                item.newLocalFile,
                              )
                            : null,
                        child: Text('Scarica per prova: ${item.path}'),
                      ),
                  ],
                ],
              ),
            if (_result!.emptyDirectoriesNotSynced.isNotEmpty) ...[
              const Text('Cartelle vuote da controllare:'),
              if (_result!.localEmptyDirectories.isNotEmpty)
                TextButton(
                  onPressed: _allowed && !_busy && _foreground
                      ? () => _createEmptyDirectories(
                          _result!.localEmptyDirectories,
                        )
                      : null,
                  child: const Text('Crea cartelle vuote su Drive'),
                ),
              if (_result!.remoteEmptyDirectories.isNotEmpty &&
                  _services.experimentalDownload != null)
                TextButton(
                  onPressed: _allowed && !_busy && _foreground
                      ? () => _createExperimentalEmptyDirectories(
                          _result!.remoteEmptyDirectories,
                        )
                      : null,
                  child: const Text(
                    'Crea cartelle vuote sul telefono per prova',
                  ),
                ),
              for (final path in _result!.emptyDirectoriesNotSynced) Text(path),
            ],
            if (_result!.unsupported.isNotEmpty) ...[
              const Text(
                'Elementi Google non supportati, esclusi dalla valutazione:',
              ),
              for (final path in _result!.unsupported) Text(path),
            ],
          ],
        ],
      ),
    ),
  );
}

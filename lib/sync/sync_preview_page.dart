import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../config/sync_settings.dart';
import '../config/google_client_id.dart';
import '../drive/drive_checksum_resolver.dart';
import '../drive/drive_inventory.dart';
import '../drive/drive_id_reservations.dart';
import '../drive/drive_lookup.dart';
import '../drive/drive_folder_path.dart';
import '../drive/drive_folder_creator.dart';
import '../drive/new_file_upload.dart';
import '../drive/resumable_upload.dart';
import '../drive/secure_upload_sessions.dart';
import '../platform/platform_services.dart';
import 'network_gate.dart';
import 'policy_http_client.dart';
import 'upload_batch.dart';
import 'local_error_message.dart';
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

class SyncPreviewPage extends StatefulWidget {
  const SyncPreviewPage({
    super.key,
    required this.pair,
    required this.defaultNetwork,
    this.services,
  });
  final FolderPair pair;
  final NetworkPolicy defaultNetwork;
  final PlatformServices? services;
  @override
  State<SyncPreviewPage> createState() => _SyncPreviewPageState();
}

class _SyncPreviewPageState extends State<SyncPreviewPage>
    with WidgetsBindingObserver {
  late final _services = widget.services ?? PlatformServices.current();
  late final _signIn = _services.auth;
  late final StreamSubscription<NetworkKind> _networkSubscription;
  late final NetworkGate _gate;
  PolicyHttpClient? _uploadClient;
  PolicyHttpClient? _previewClient;
  bool _foreground = true;
  SyncPreviewResult? _result;
  String? _error;
  bool _busy = false;
  bool _uploading = false;
  bool _interruptedByBackground = false;
  String? _uploadProgress;
  String? _probeMessage;
  double? _fileProgress;

  bool get _allowed => networkAllowed(
    effectivePolicy(widget.defaultNetwork, widget.pair.networkPolicy),
    _gate.current,
  );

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
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) {
      if (_uploading) _interruptedByBackground = true;
      _uploadClient?.close();
    }
  }

  @override
  void dispose() {
    _networkSubscription.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _uploadClient?.close();
    _previewClient?.close();
    unawaited(_services.displayAwake.setEnabled(false).catchError((_) {}));
    _gate.dispose();
    super.dispose();
  }

  Future<void> _uploadItems(List<PreviewItem> items) async {
    if (_busy || !_allowed || !_foreground || items.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
      _uploadProgress = null;
      _fileProgress = null;
      _uploading = true;
      _interruptedByBackground = false;
    });
    try {
      await _services.displayAwake.setEnabled(true);
      if (!mounted || !_foreground) throw StateError('App non attiva');
      final result = await const UploadBatch().run(
        items: items,
        permitted: () => mounted && _foreground && _allowed,
        upload: _uploadOne,
        onProgress: (completed, total, path) {
          if (mounted) {
            setState(() {
              _uploadProgress = 'Caricamento ${completed + 1} di $total: $path';
              _fileProgress = null;
            });
          }
        },
      );
      if (mounted) {
        setState(() {
          _result = null;
          final cleanup = result.cleanupPending
              ? ' Alcune informazioni temporanee non sono state eliminate.'
              : '';
          _error = result.failedPath == null
              ? '${result.completed} file caricati e verificati su Google Drive.$cleanup'
              : _interruptedByBackground
              ? 'Caricamento in pausa perché l’app non era più in primo piano o il telefono è stato bloccato. File completati: ${result.completed}. Riapri l’app e ricalcola l’anteprima per riprendere.$cleanup'
              : 'Caricamento interrotto su ${result.failedPath}: ${uploadErrorMessage(result.error!)} File completati: ${result.completed}.$cleanup';
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _result = null;
          _error = _interruptedByBackground
              ? 'Caricamento in pausa perché l’app non era più in primo piano o il telefono è stato bloccato. Riapri l’app e ricalcola l’anteprima per riprendere.'
              : 'Caricamento interrotto: ${uploadErrorMessage(error)}';
        });
      }
    } finally {
      try {
        await _services.displayAwake.setEnabled(false);
      } catch (_) {
        // The Activity also clears the window flag when it is destroyed.
      }
      _uploading = false;
      if (mounted) {
        setState(() {
          _busy = false;
          _uploadProgress = null;
          _fileProgress = null;
        });
      }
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
      if (!_allowed || !_foreground || !mounted) {
        throw StateError('Trasferimento interrotto');
      }
      client = PolicyHttpClient(
        http.Client(),
        _gate,
        widget.defaultNetwork,
        widget.pair.networkPolicy,
      );
      _uploadClient = client;
      history = await _services.openHistory();
      bool permitted() => mounted && _foreground && _allowed;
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
      final creator = DriveFolderCreator(
        client: client,
        headers: _signIn.headers,
        lookup: lookup,
        ids: ids,
        guard: _services.runGuard,
      );
      final parent = await pathResolver.ensure(
        rootId: widget.pair.driveFolderId,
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
        guard: _services.runGuard,
        history: history,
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
        currentAccountId: _signIn.accountId ?? '',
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
        verifyParent: parentPath.isEmpty
            ? null
            : () async =>
                  await pathResolver.resolve(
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
    setState(() {
      _busy = true;
      _uploading = true;
      _interruptedByBackground = false;
      _error = null;
    });
    PolicyHttpClient? client;
    var completed = 0;
    try {
      await _services.displayAwake.setEnabled(true);
      final account = widget.pair.driveAccountId;
      if (account == null || _signIn.accountId != account) {
        throw StateError('Accedi nuovamente e verifica l’account Google');
      }
      bool permitted() => mounted && _foreground && _allowed;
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
        guard: _services.runGuard,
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
            await resolver.ensure(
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
      }
      if (mounted) {
        setState(
          () => _error = '$completed cartelle create o già presenti su Drive.',
        );
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = _interruptedByBackground
              ? 'Creazione interrotta perché l’app non era più in primo piano. Ricalcola l’anteprima per riprendere. Cartelle completate: $completed.'
              : 'Creazione delle cartelle interrotta: ${directoryErrorMessage(error)} Cartelle completate: $completed.',
        );
      }
    } finally {
      client?.close();
      _uploadClient = null;
      try {
        await _services.displayAwake.setEnabled(false);
      } catch (_) {}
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
      if (!_allowed) throw StateError('Rete non consentita');
      if (!mounted) return;
      final openedHistory = await _services.openHistory();
      history = openedHistory;
      client = PolicyHttpClient(
        http.Client(),
        _gate,
        widget.defaultNetwork,
        widget.pair.networkPolicy,
      );
      _previewClient = client;
      final inventory = DriveInventory(
        client: client,
        headers: _signIn.headers,
        networkPermitted: () => _allowed,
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
          networkPermitted: () => _allowed,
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
            networkPermitted: () => _allowed,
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
        networkPermitted: () => _allowed,
      );
      if (mounted) setState(() => _result = result);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error =
              'Anteprima non disponibile: ${localErrorMessage(error) ?? error}',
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

  String _label(SyncAction action) => switch (action) {
    SyncAction.upload => 'Caricamento verso Drive',
    SyncAction.download => 'Download sul telefono',
    SyncAction.deleteLocal => 'Eliminazione sul telefono',
    SyncAction.deleteCloud => 'Eliminazione su Drive',
    SyncAction.conflict => 'Conflitto da controllare',
    SyncAction.none => 'Nessuna operazione',
  };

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
              'Aggiungi un piccolo file di prova alla cartella e ripeti la verifica.',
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
            'Sola lettura: questa anteprima non modifica file. I risultati possono cambiare se i file vengono modificati.',
          ),
          const Text(
            'Prova manuale: puoi caricare o riprendere i file nuovi nella cartella Drive scelta. I file già esistenti non vengono sostituiti. Durante il caricamento lo schermo rimane acceso: mantieni l’app in primo piano.',
          ),
          const Text(
            'Le cartelle necessarie ai file possono essere create su Drive; le cartelle vuote locali possono essere create separatamente.',
          ),
          const SizedBox(height: 8),
          const Text(
            'Per confrontare alcuni file senza impronta, potrebbe essere necessario leggerne il contenuto da Drive.',
          ),
          const SizedBox(height: 8),
          if (kDebugMode &&
              defaultTargetPlatform == TargetPlatform.android) ...[
            const Text(
              'Diagnostica download: scegli un file di prova nella cartella locale. La verifica non scrive contenuti.',
            ),
            TextButton(
              onPressed: !_busy ? _probeLocalAppend : null,
              child: const Text('Verifica compatibilità download'),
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
          if (_uploadProgress != null) Text(_uploadProgress!),
          if (_fileProgress != null)
            Text('File corrente: ${(_fileProgress! * 100).round()}%'),
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (_result != null) ...[
            Text('Operazioni previste: ${_result!.items.length}'),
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
            for (final item in _result!.items)
              ListTile(
                title: Text(item.path),
                subtitle: Text(
                  item.action == SyncAction.upload &&
                          item.remoteExists &&
                          !item.newRemoteFile
                      ? 'File già presente su Drive: aggiornamento non ancora disponibile'
                      : _label(item.action),
                ),
                trailing: item.newRemoteFile
                    ? TextButton(
                        onPressed: _allowed && !_busy
                            ? () => _uploadItems([item])
                            : null,
                        child: const Text('Carica / riprendi'),
                      )
                    : null,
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

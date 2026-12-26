import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';

import 'config/settings_repository.dart';
import 'config/manual_run_repository.dart';
import 'config/background_run_repository.dart';
import 'config/sync_settings.dart';
import 'config/folder_labels.dart';
import 'drive/drive_browser_page.dart';
import 'drive/drive_folder_browser.dart';
import 'platform/platform_services.dart';
import 'platform/android_background_worker.dart';
import 'platform/android_debug_job_scheduler.dart';
import 'sync/sync_planner.dart';
import 'sync/sync_preview_page.dart';
import 'sync/run_guard.dart';
import 'sync/background_sync_runner.dart';

void main() => runApp(const DriveSyncApp());

/// Started only by an explicitly configured Android background engine.
@pragma('vm:entry-point')
void drivesyncWorkerMain() {
  WidgetsFlutterBinding.ensureInitialized();
  final worker = AndroidBackgroundWorker()..register();
  unawaited(worker.announceReady());
}

class DriveSyncApp extends StatelessWidget {
  const DriveSyncApp({super.key, this.runGuard});
  final SyncRunGuard? runGuard;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'DriveSync',
    theme: ThemeData(colorSchemeSeed: Colors.blue, useMaterial3: true),
    home: SettingsPage(runGuard: runGuard),
  );
}

String networkLabel(NetworkPolicy policy) => switch (policy) {
  NetworkPolicy.wifiOnly => 'Solo Wi-Fi',
  NetworkPolicy.mobile => 'Wi-Fi e dati mobili (senza roaming)',
  NetworkPolicy.roaming => 'Wi-Fi e dati mobili (anche in roaming)',
};

String directionLabel(SyncDirection direction) => switch (direction) {
  SyncDirection.bidirectional => 'Bidirezionale',
  SyncDirection.localToCloud => 'Dal telefono a Drive',
  SyncDirection.cloudToLocal => 'Da Drive al telefono',
};

String backgroundRunLabel(BackgroundRunSummary summary) {
  final status = summary.status;
  final count = summary.totalUploads != null && summary.totalUploads! > 0
      ? ' Ultimo conteggio salvato: ${summary.completedUploads}/${summary.totalUploads} file ${summary.countsTransfers ? 'trasferiti' : 'caricati'}.'
      : '';
  if (status == null) {
    return 'Ultimo controllo in background: esito non ancora disponibile.$count';
  }
  final time = summary.finishedAt!.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  final label = switch (status) {
    BackgroundRunStatus.completed =>
      'Ultimo controllo in background: trasferimenti dei nuovi file completati.',
    BackgroundRunStatus.incomplete =>
      'Ultimo controllo in background: restano operazioni da eseguire.',
    BackgroundRunStatus.pairMissing =>
      'Ultimo controllo in background: coppia non disponibile.',
    BackgroundRunStatus.networkDenied =>
      'Ultimo controllo in background: rete non consentita o non disponibile.',
    BackgroundRunStatus.authorizationRequired =>
      'Ultimo controllo in background: serve accedere di nuovo a Google.',
    BackgroundRunStatus.busy =>
      'Ultimo controllo in background: altra operazione in corso.',
    BackgroundRunStatus.configurationChanged =>
      'Ultimo controllo in background: configurazione cambiata.',
    BackgroundRunStatus.interrupted =>
      'Ultimo controllo in background: interrotto.',
    BackgroundRunStatus.failed =>
      'Ultimo controllo in background: non riuscito.',
  };
  return '$label$count ${two(time.day)}/${two(time.month)}/${time.year} ${two(time.hour)}:${two(time.minute)}';
}

String manualRunLabel(ManualRunSummary summary) {
  final time = (summary.finishedAt ?? summary.startedAt).toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  final date =
      '${two(time.day)}/${two(time.month)}/${time.year} ${two(time.hour)}:${two(time.minute)}';
  final label = switch (summary.kind) {
    ManualRunKind.uploadFiles => 'Ultimo caricamento file',
    ManualRunKind.downloadFiles => 'Ultimo download sperimentale',
    ManualRunKind.createDirectories => 'Ultima creazione cartelle',
  };
  final masculine = summary.kind != ManualRunKind.createDirectories;
  final unit = masculine ? 'file' : 'cartelle';
  final count = '${summary.completed}/${summary.total} $unit';
  final detail = switch (summary.issue) {
    ManualRunIssue.connectionOrBackground =>
      'Controlla rete e app in primo piano.',
    ManualRunIssue.localAccess =>
      'Controlla l’accesso alla cartella sul telefono.',
    ManualRunIssue.collision =>
      'Controlla gli elementi con lo stesso nome su Drive.',
    ManualRunIssue.sourceChanged =>
      'La cartella o un file sono cambiati: ricalcola l’anteprima.',
    ManualRunIssue.other || null => 'Ricalcola l’anteprima per riprendere.',
  };
  return switch (summary.state) {
    ManualRunState.inProgress =>
      '$label: ${masculine ? 'avviato' : 'avviata'} il $date, ultimo conteggio salvato ($count). Esito non ancora disponibile: ricalcola l’anteprima per verificare.${summary.cleanupPending ? ' Alcuni dati temporanei non sono stati rimossi.' : ''}',
    ManualRunState.completed =>
      '$label: ${masculine ? 'completato' : 'completata'} ($count), $date.${summary.cleanupPending ? ' Alcuni dati temporanei non sono stati rimossi.' : ''}',
    ManualRunState.interrupted =>
      '$label: ${masculine ? 'interrotto' : 'interrotta'} ($count), $date. $detail${summary.cleanupPending ? ' Alcuni dati temporanei non sono stati rimossi.' : ''}',
  };
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, this.runGuard});
  final SyncRunGuard? runGuard;
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage>
    with WidgetsBindingObserver {
  final _repository = SettingsRepository();
  final _manualRuns = ManualRunRepository();
  final _backgroundRuns = BackgroundRunRepository();
  final _backgroundFutures = <String, Future<BackgroundRunSummary?>>{};
  final _pendingFutures = <String, Future<bool>>{};
  final _runFutures = <String, Future<ManualRunSummary?>>{};
  late final StreamSubscription<String> _runSubscription;
  SyncSettings? _settings;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _runSubscription = ManualRunRepository.changes.listen((pairId) {
      if (mounted &&
          (_settings?.pairs.any((pair) => pair.id == pairId) ?? false)) {
        setState(() {
          _runFutures.remove(pairId);
        });
      }
    });
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _runSubscription.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      setState(() {
        _backgroundFutures.clear();
        _pendingFutures.clear();
      });
    }
  }

  Future<void> _load() async {
    try {
      final settings = await _repository.load();
      if (mounted) setState(() => _settings = settings);
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Errore caricamento configurazione: $error');
      }
    }
  }

  Future<void> _save(SyncSettings settings) async {
    try {
      final expected = _settings;
      if (expected == null) return;
      final outcome = await GuardedSettingsRepository(
        repository: _repository,
        guard: widget.runGuard ?? PlatformServices.current().runGuard,
      ).saveIfUnchanged(expected: expected, updated: settings);
      if (outcome != SettingsSaveResult.saved) {
        if (outcome == SettingsSaveResult.changed) await _load();
        if (mounted) {
          setState(
            () => _error = outcome == SettingsSaveResult.busy
                ? 'Sincronizzazione in corso: riprova dopo il termine.'
                : 'Le impostazioni sono cambiate: controllale e riprova.',
          );
        }
        return;
      }
      if (mounted) {
        setState(() {
          _settings = settings;
          _error = null;
          final ids = settings.pairs.map((pair) => pair.id).toSet();
          _runFutures.removeWhere((id, _) => !ids.contains(id));
          _backgroundFutures.removeWhere((id, _) => !ids.contains(id));
          _pendingFutures.removeWhere((id, _) => !ids.contains(id));
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Errore salvataggio configurazione: $error');
      }
    }
  }

  Future<void> _add() async {
    final pair = await Navigator.of(
      context,
    ).push<FolderPair>(MaterialPageRoute(builder: (_) => const PairEditor()));
    if (!mounted || pair == null || _settings == null) return;
    if (_settings!.pairs.any(
      (p) =>
          p.localTreeUri == pair.localTreeUri &&
          p.driveFolderId == pair.driveFolderId,
    )) {
      setState(() => _error = 'Questa coppia è già presente');
      return;
    }
    await _save(
      SyncSettings(
        defaultNetwork: _settings!.defaultNetwork,
        pairs: [..._settings!.pairs, pair],
      ),
    );
  }

  Future<void> _deleteRunStatus(String pairId) async {
    try {
      await _manualRuns.delete(pairId);
      await _backgroundRuns.delete(pairId);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Coppia aggiornata, ma non è stato possibile rimuovere il vecchio esito.',
        );
      }
    }
  }

  Future<void> _remove(FolderPair pair) async {
    final settings = _settings;
    if (settings == null) return;
    await _save(
      SyncSettings(
        defaultNetwork: settings.defaultNetwork,
        pairs: settings.pairs.where((item) => item.id != pair.id).toList(),
      ),
    );
    if (!(_settings?.pairs.any((item) => item.id == pair.id) ?? true)) {
      await _deleteRunStatus(pair.id);
    }
  }

  Future<void> _edit(FolderPair original) async {
    final updated = await Navigator.of(context).push<FolderPair>(
      MaterialPageRoute(builder: (_) => PairEditor(initial: original)),
    );
    if (!mounted || updated == null || _settings == null) return;
    if (_settings!.pairs.any(
      (p) =>
          p.id != original.id &&
          p.localTreeUri == updated.localTreeUri &&
          p.driveFolderId == updated.driveFolderId,
    )) {
      setState(() => _error = 'Questa coppia è già presente');
      return;
    }
    await _save(
      SyncSettings(
        defaultNetwork: _settings!.defaultNetwork,
        pairs: _settings!.pairs
            .map((p) => p.id == original.id ? updated : p)
            .toList(),
      ),
    );
    if (original.id != updated.id &&
        !(_settings?.pairs.any((pair) => pair.id == original.id) ?? true)) {
      await _deleteRunStatus(original.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    return Scaffold(
      appBar: AppBar(
        title: const Text('DriveSync'),
        actions: [
          IconButton(
            tooltip: 'Aggiorna stato',
            icon: const Icon(Icons.refresh),
            onPressed: () {
              setState(() {
                _runFutures.clear();
                _backgroundFutures.clear();
                _pendingFutures.clear();
              });
              _load();
            },
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Prototipo: è disponibile una prova manuale di caricamento dei file nuovi.',
            ),
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            if (settings != null) ...[
              DropdownButton<NetworkPolicy>(
                isExpanded: true,
                value: settings.defaultNetwork,
                items: NetworkPolicy.values
                    .map(
                      (v) => DropdownMenuItem(
                        value: v,
                        child: Text(networkLabel(v)),
                      ),
                    )
                    .toList(),
                onChanged: (value) {
                  if (value != null) {
                    _save(
                      SyncSettings(
                        defaultNetwork: value,
                        pairs: settings.pairs,
                      ),
                    );
                  }
                },
              ),
              FilledButton.icon(
                onPressed: _add,
                icon: const Icon(Icons.add),
                label: const Text('Aggiungi coppia'),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: settings.pairs.length,
                  itemBuilder: (context, index) {
                    final pair = settings.pairs[index];
                    return ListTile(
                      title: Text(directionLabel(pair.direction)),
                      onTap: () => _edit(pair),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Telefono: ${localFolderLabel(pair.localTreeUri)}\nDrive: ${driveFolderLabel(pair.driveFolderId, pair.driveFolderLabel)}\n${pair.networkPolicy == null ? 'Rete generale: ${networkLabel(settings.defaultNetwork)}' : 'Rete della coppia: ${networkLabel(pair.networkPolicy!)}'}',
                          ),
                          FutureBuilder<ManualRunSummary?>(
                            future: _runFutures.putIfAbsent(
                              pair.id,
                              () => _manualRuns.load(pair.id),
                            ),
                            builder: (context, snapshot) {
                              if (snapshot.hasError) {
                                return const Text(
                                  'Esito ultima operazione non disponibile.',
                                );
                              }
                              final summary = snapshot.data;
                              return summary == null
                                  ? const SizedBox.shrink()
                                  : Text(manualRunLabel(summary));
                            },
                          ),
                          FutureBuilder<BackgroundRunSummary?>(
                            future: _backgroundFutures.putIfAbsent(
                              pair.id,
                              () => _backgroundRuns.load(pair.id),
                            ),
                            builder: (context, snapshot) {
                              if (snapshot.hasError) {
                                return const Text(
                                  'Esito controllo in background non disponibile.',
                                );
                              }
                              final summary = snapshot.data;
                              return summary == null
                                  ? const SizedBox.shrink()
                                  : Text(backgroundRunLabel(summary));
                            },
                          ),
                          if (kDebugMode &&
                              defaultTargetPlatform == TargetPlatform.android)
                            FutureBuilder<bool>(
                              future: _pendingFutures.putIfAbsent(
                                pair.id,
                                () =>
                                    AndroidDebugJobScheduler().pending(pair.id),
                              ),
                              builder: (context, snapshot) {
                                if (snapshot.hasError) {
                                  return const Text(
                                    'Stato della prova background non disponibile.',
                                  );
                                }
                                return snapshot.data == true
                                    ? const Text(
                                        'Prova background affidata ad Android: in attesa o in corso.',
                                      )
                                    : const SizedBox.shrink();
                              },
                            ),
                        ],
                      ),
                      isThreeLine: true,
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Anteprima sincronizzazione',
                            icon: const Icon(Icons.preview_outlined),
                            onPressed: () async {
                              await Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => SyncPreviewPage(
                                    pair: pair,
                                    defaultNetwork: settings.defaultNetwork,
                                  ),
                                ),
                              );
                              if (mounted) {
                                setState(() {
                                  _backgroundFutures.remove(pair.id);
                                  _pendingFutures.remove(pair.id);
                                });
                              }
                            },
                          ),
                          IconButton(
                            tooltip: 'Rimuovi coppia',
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => _remove(pair),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ] else if (_error == null)
              const CircularProgressIndicator(),
          ],
        ),
      ),
    );
  }
}

class PairEditor extends StatefulWidget {
  const PairEditor({super.key, this.initial});
  final FolderPair? initial;
  @override
  State<PairEditor> createState() => _PairEditorState();
}

class _PairEditorState extends State<PairEditor> {
  final _folders = PlatformServices.current().local;
  String? _local;
  DriveFolder? _drive;
  String? _driveAccountId;
  String? _driveLabel;
  SyncDirection _direction = SyncDirection.bidirectional;
  NetworkPolicy? _network;
  String? _error;
  int? _scannedFiles;
  bool _scanning = false;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    if (initial != null) {
      _local = initial.localTreeUri;
      _drive = DriveFolder(
        id: initial.driveFolderId,
        name: driveFolderLabel(initial.driveFolderId, initial.driveFolderLabel),
      );
      _driveAccountId = initial.driveAccountId;
      _driveLabel = initial.driveFolderLabel;
      _direction = initial.direction;
      _network = initial.networkPolicy;
    }
  }

  Future<void> _pickLocal() async {
    try {
      final local = await _folders.pickFolder();
      if (mounted && local != null) {
        setState(() {
          _local = local;
          _scannedFiles = null;
        });
      }
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() => _error = error.message ?? 'Selezione non riuscita');
      }
    } on UnsupportedError catch (error) {
      if (mounted) setState(() => _error = error.message);
    }
  }

  Future<void> _scanLocal() async {
    final tree = _local;
    if (tree == null) return;
    setState(() {
      _scanning = true;
      _error = null;
      _scannedFiles = null;
    });
    try {
      final files = await _folders.scan(tree);
      if (mounted) setState(() => _scannedFiles = files.files.length);
    } catch (error) {
      if (mounted) setState(() => _error = 'Scansione non riuscita: $error');
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _pickDrive() async {
    final selection = await Navigator.of(context).push<DriveSelection>(
      MaterialPageRoute(builder: (_) => const DriveBrowserPage()),
    );
    if (mounted && selection != null) {
      setState(() {
        _drive = selection.folder;
        _driveAccountId = selection.accountId;
        _driveLabel = selection.label;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.initial == null ? 'Nuova coppia' : 'Modifica coppia'),
    ),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text(
          'Configurazione sperimentale: i file non vengono ancora sincronizzati.',
        ),
        TextButton(
          onPressed: _pickLocal,
          child: const Text('Seleziona cartella locale'),
        ),
        if (_local != null) ...[
          Text(localFolderLabel(_local!)),
          TextButton(
            onPressed: _scanning ? null : _scanLocal,
            child: const Text('Verifica scansione locale (sola lettura)'),
          ),
          if (_scanning) const LinearProgressIndicator(),
          if (_scannedFiles != null) Text('File trovati: $_scannedFiles'),
        ],
        TextButton(
          onPressed: _pickDrive,
          child: const Text('Seleziona cartella Drive'),
        ),
        if (_drive != null) Text(driveFolderLabel(_drive!.id, _driveLabel)),
        if (_drive != null && _driveAccountId == null)
          const Text(
            'Seleziona nuovamente la cartella per associare l’account Google.',
          ),
        DropdownButton<SyncDirection>(
          isExpanded: true,
          value: _direction,
          items: SyncDirection.values
              .map(
                (v) =>
                    DropdownMenuItem(value: v, child: Text(directionLabel(v))),
              )
              .toList(),
          onChanged: (value) {
            if (value != null) setState(() => _direction = value);
          },
        ),
        DropdownButton<NetworkPolicy?>(
          isExpanded: true,
          value: _network,
          hint: const Text('Usa impostazione generale'),
          items: [
            const DropdownMenuItem(
              value: null,
              child: Text('Usa impostazione generale'),
            ),
            ...NetworkPolicy.values.map(
              (v) => DropdownMenuItem(value: v, child: Text(networkLabel(v))),
            ),
          ],
          onChanged: (value) => setState(() => _network = value),
        ),
        if (_error != null) Text(_error!),
        FilledButton(
          onPressed: _local == null || _drive == null || _driveAccountId == null
              ? null
              : () => Navigator.of(context).pop(
                  FolderPair(
                    id:
                        widget.initial != null &&
                            widget.initial!.localTreeUri == _local &&
                            widget.initial!.driveFolderId == _drive!.id &&
                            widget.initial!.driveAccountId == _driveAccountId &&
                            widget.initial!.direction == _direction
                        ? widget.initial!.id
                        : newFolderPairId(),
                    localTreeUri: _local!,
                    driveFolderId: _drive!.id,
                    driveAccountId: _driveAccountId,
                    driveFolderLabel: _driveLabel,
                    direction: _direction,
                    networkPolicy: _network,
                  ),
                ),
          child: const Text('Salva coppia'),
        ),
      ],
    ),
  );
}

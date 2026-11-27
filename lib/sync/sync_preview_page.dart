import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../config/sync_settings.dart';
import '../drive/drive_checksum_resolver.dart';
import '../drive/drive_inventory.dart';
import '../platform/platform_services.dart';
import '../sync/storage.dart';
import '../sync/sync_planner.dart';
import '../sync/sync_preview.dart';

class SyncPreviewPage extends StatefulWidget {
  const SyncPreviewPage({
    super.key,
    required this.pair,
    required this.defaultNetwork,
  });
  final FolderPair pair;
  final NetworkPolicy defaultNetwork;
  @override
  State<SyncPreviewPage> createState() => _SyncPreviewPageState();
}

class _SyncPreviewPageState extends State<SyncPreviewPage> {
  final _services = PlatformServices.current();
  late final _signIn = _services.auth;
  final _client = http.Client();
  late final StreamSubscription<NetworkKind> _networkSubscription;
  NetworkKind _network = NetworkKind.unknown;
  SyncPreviewResult? _result;
  String? _error;
  bool _busy = false;

  bool get _allowed => networkAllowed(
    effectivePolicy(widget.defaultNetwork, widget.pair.networkPolicy),
    _network,
  );

  @override
  void initState() {
    super.initState();
    _networkSubscription = _services.network.watch().listen(
      (state) {
        if (mounted) setState(() => _network = state);
      },
      onError: (_) {
        if (mounted) setState(() => _network = NetworkKind.unknown);
      },
      onDone: () {
        if (mounted) setState(() => _network = NetworkKind.unknown);
      },
    );
  }

  @override
  void dispose() {
    _networkSubscription.cancel();
    _client.close();
    super.dispose();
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
    try {
      const clientId = String.fromEnvironment('GOOGLE_WEB_CLIENT_ID');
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
      final inventory = DriveInventory(
        client: _client,
        headers: _signIn.headers,
        networkPermitted: () => _allowed,
      );
      final resolver = DriveChecksumResolver(
        client: _client,
        headers: _signIn.headers,
      );
      final preview = SyncPreview(
        localScan: () => _services.local.scan(widget.pair.localTreeUri),
        driveScan: () => inventory.scan(widget.pair.driveFolderId),
        checksum: (file, allowed) =>
            resolver.resolve(file, networkPermitted: allowed),
        history: openedHistory,
      );
      final result = await preview.inspect(
        pairId: widget.pair.id,
        direction: widget.pair.direction,
        networkPermitted: () => _allowed,
      );
      if (mounted) setState(() => _result = result);
    } catch (error) {
      if (mounted) setState(() => _error = 'Anteprima non disponibile: $error');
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

  String _label(SyncAction action) => switch (action) {
    SyncAction.upload => 'Caricamento verso Drive',
    SyncAction.download => 'Download sul telefono',
    SyncAction.deleteLocal => 'Eliminazione sul telefono',
    SyncAction.deleteCloud => 'Eliminazione su Drive',
    SyncAction.conflict => 'Conflitto da controllare',
    SyncAction.none => 'Nessuna operazione',
  };

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Anteprima sincronizzazione')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text(
          'Sola lettura: questa anteprima non modifica file. I risultati possono cambiare se i file vengono modificati.',
        ),
        const SizedBox(height: 8),
        const Text(
          'Per confrontare alcuni file senza impronta, potrebbe essere necessario leggerne il contenuto da Drive.',
        ),
        const SizedBox(height: 8),
        Text(
          _allowed
              ? 'Rete consentita'
              : 'Rete non consentita o non identificata',
        ),
        FilledButton(
          onPressed: _allowed && !_busy ? _run : null,
          child: const Text('Accedi e calcola anteprima'),
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_error != null)
          Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (_result != null) ...[
          Text('Operazioni previste: ${_result!.items.length}'),
          for (final item in _result!.items)
            ListTile(
              title: Text(item.path),
              subtitle: Text(_label(item.action)),
            ),
          if (_result!.emptyDirectoriesNotSynced.isNotEmpty) ...[
            const Text('Cartelle vuote non ancora sincronizzabili:'),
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
  );
}

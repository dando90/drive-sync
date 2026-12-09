import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'drive_folder_browser.dart';
import '../platform/platform_services.dart';
import '../config/google_client_id.dart';
import '../ports/drive_auth.dart';

class DriveSelection {
  const DriveSelection({
    required this.folder,
    required this.accountId,
    required this.label,
  });
  final DriveFolder folder;
  final String accountId;
  final String label;
}

/// Browser for selecting a folder and binding it to the Google account.
class DriveBrowserPage extends StatefulWidget {
  const DriveBrowserPage({super.key, this.auth, this.client});
  final DriveAuth? auth;
  final http.Client? client;
  @override
  State<DriveBrowserPage> createState() => _DriveBrowserPageState();
}

class _DriveBrowserPageState extends State<DriveBrowserPage> {
  late final _signIn = widget.auth ?? PlatformServices.current().auth;
  late final _client = widget.client ?? http.Client();
  final _parents = <DriveFolder>[
    const DriveFolder(id: 'root', name: 'Il mio Drive'),
  ];
  List<DriveFolder> _folders = [];
  String? _email;
  String? _accountId;
  String? _error;
  bool _busy = false;
  bool _folderVerified = false;

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }

  Future<String?> _configureClient() async {
    final current = await GoogleClientId.load();
    if (!mounted) return null;
    final controller = TextEditingController(text: current ?? '');
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Configurazione Google'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
            labelText: 'ID client OAuth web pubblico',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Annulla'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Salva'),
          ),
        ],
      ),
    );
    if (value != null) await GoogleClientId.save(value);
    return value;
  }

  Future<void> _connect({bool changeAccount = false}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      var clientId = await GoogleClientId.load();
      if (clientId == null || clientId.isEmpty) {
        clientId = await _configureClient();
        if (clientId == null) return;
      }
      if (changeAccount) {
        await _signIn.signIn(webClientId: clientId);
        await _signIn.signOut();
      }
      final email = await _signIn.signIn(webClientId: clientId);
      final accountId = _signIn.accountId;
      if (accountId == null || accountId.isEmpty) {
        throw StateError('Account Google non disponibile');
      }
      if (!mounted) return;
      setState(() {
        _email = email;
        _accountId = accountId;
        _folderVerified = false;
        _folders = [];
        _parents
          ..clear()
          ..add(const DriveFolder(id: 'root', name: 'Il mio Drive'));
      });
      await _load();
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Accesso non riuscito. Controlla la connessione e la configurazione Google, poi riprova.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
      _folderVerified = false;
    });
    try {
      final expectedAccount = _accountId;
      if (expectedAccount == null || _signIn.accountId != expectedAccount) {
        throw StateError('Account Google cambiato');
      }
      final browser = DriveFolderBrowser(
        client: _client,
        headers: _signIn.headers,
      );
      final folders = await browser.listChildren(_parents.last.id);
      if (_signIn.accountId != expectedAccount) {
        throw StateError('Account Google cambiato');
      }
      if (mounted) {
        setState(() {
          _folders = folders;
          _folderVerified = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _folders = [];
          _error =
              'Lettura cartelle non riuscita. Controlla la connessione e l’account Google, poi riprova.';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Cartelle Google Drive')),
    body: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Prova di accesso: richiede il permesso completo Google Drive. Le cartelle scelte non vengono ancora sincronizzate.',
          ),
          if (_email == null)
            FilledButton(
              onPressed: _busy ? null : () => _connect(),
              child: const Text('Accedi con Google'),
            )
          else ...[
            Text('Account: $_email'),
            Text('Cartella: ${_parents.last.name}'),
            FilledButton(
              onPressed: _busy || !_folderVerified
                  ? null
                  : () {
                      if (_signIn.accountId != _accountId ||
                          _accountId == null) {
                        setState(() {
                          _folderVerified = false;
                          _error =
                              'Account Google cambiato. Accedi nuovamente.';
                        });
                        return;
                      }
                      Navigator.of(context).pop(
                        DriveSelection(
                          folder: _parents.last,
                          accountId: _accountId!,
                          label: _parents
                              .map((folder) => folder.name)
                              .join(' / '),
                        ),
                      );
                    },
              child: const Text('Seleziona questa cartella'),
            ),
            Row(
              children: [
                TextButton(
                  onPressed: _busy || _parents.length == 1
                      ? null
                      : () {
                          setState(() => _parents.removeLast());
                          _load();
                        },
                  child: const Text('Indietro'),
                ),
                TextButton(
                  onPressed: _busy ? null : _load,
                  child: const Text('Aggiorna'),
                ),
              ],
            ),
            Expanded(
              child: ListView.builder(
                itemCount: _folders.length,
                itemBuilder: (context, index) {
                  final folder = _folders[index];
                  return ListTile(
                    leading: const Icon(Icons.folder),
                    title: Text(folder.name),
                    onTap: _busy
                        ? null
                        : () {
                            setState(() => _parents.add(folder));
                            _load();
                          },
                  );
                },
              ),
            ),
          ],
          TextButton(
            onPressed: _busy ? null : () => _connect(changeAccount: true),
            child: const Text('Usa un altro account'),
          ),
          if (_email == null)
            TextButton(
              onPressed: _busy
                  ? null
                  : () async {
                      try {
                        if (await _configureClient() != null && mounted) {
                          setState(
                            () => _error =
                                'ID salvato. Se avevi già tentato l’accesso, riavvia l’app.',
                          );
                        }
                      } catch (_) {
                        if (mounted) {
                          setState(
                            () => _error =
                                'Configurazione non valida. Controlla l’ID client OAuth web.',
                          );
                        }
                      }
                    },
              child: const Text('Configura ID Google'),
            ),
          if (_busy) const LinearProgressIndicator(),
          if (_error != null) Text(_error!),
        ],
      ),
    ),
  );
}

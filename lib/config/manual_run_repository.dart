import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Display-only information; never use this as a synchronization baseline or
/// to decide whether to overwrite or delete anything.
enum ManualRunKind { uploadFiles, createDirectories, downloadFiles }

enum ManualRunState { inProgress, completed, interrupted }

enum ManualRunIssue {
  connectionOrBackground,
  localAccess,
  collision,
  sourceChanged,
  other,
}

class ManualRunSummary {
  const ManualRunSummary({
    required this.kind,
    required this.state,
    required this.startedAt,
    required this.total,
    required this.completed,
    this.finishedAt,
    this.issue,
    this.cleanupPending = false,
  });
  final ManualRunKind kind;
  final ManualRunState state;
  final DateTime startedAt;
  final DateTime? finishedAt;
  final int total;
  final int completed;
  final ManualRunIssue? issue;
  final bool cleanupPending;

  Map<String, Object?> toJson() {
    _validate();
    return {
      'version': 1,
      'kind': kind.name,
      'state': state.name,
      'started': startedAt.toUtc().millisecondsSinceEpoch,
      'finished': finishedAt?.toUtc().millisecondsSinceEpoch,
      'total': total,
      'completed': completed,
      'issue': issue?.name,
      'cleanupPending': cleanupPending,
    };
  }

  factory ManualRunSummary.fromJson(Map<String, dynamic> data) {
    if (data['version'] != 1 ||
        data['kind'] is! String ||
        data['state'] is! String ||
        data['started'] is! int ||
        (data['finished'] != null && data['finished'] is! int) ||
        data['total'] is! int ||
        data['completed'] is! int ||
        (data['issue'] != null && data['issue'] is! String) ||
        data['cleanupPending'] is! bool) {
      throw const FormatException('Esito operazione non valido');
    }
    try {
      final result = ManualRunSummary(
        kind: ManualRunKind.values.byName(data['kind'] as String),
        state: ManualRunState.values.byName(data['state'] as String),
        startedAt: DateTime.fromMillisecondsSinceEpoch(
          data['started'] as int,
          isUtc: true,
        ),
        finishedAt: data['finished'] == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(
                data['finished'] as int,
                isUtc: true,
              ),
        total: data['total'] as int,
        completed: data['completed'] as int,
        issue: data['issue'] == null
            ? null
            : ManualRunIssue.values.byName(data['issue'] as String),
        cleanupPending: data['cleanupPending'] as bool,
      );
      result._validate();
      return result;
    } on ArgumentError {
      throw const FormatException('Esito operazione non valido');
    }
  }

  void _validate() {
    if (total <= 0 ||
        completed < 0 ||
        completed > total ||
        (state == ManualRunState.inProgress &&
            (finishedAt != null || issue != null)) ||
        (state != ManualRunState.inProgress && finishedAt == null) ||
        (state == ManualRunState.completed &&
            (completed != total || issue != null)) ||
        (state == ManualRunState.interrupted && issue == null)) {
      throw const FormatException('Esito operazione non valido');
    }
  }
}

/// Non-critical UI status. Never store file names, raw exceptions, tokens or
/// session URLs; use the transactional history for synchronization decisions.
class ManualRunRepository {
  ManualRunRepository({SharedPreferencesAsync? preferences})
    : _preferences = preferences ?? SharedPreferencesAsync();
  final SharedPreferencesAsync _preferences;
  static final _changed = StreamController<String>.broadcast(sync: true);
  static Stream<String> get changes => _changed.stream;

  String _key(String pairId) {
    if (pairId.isEmpty) throw const FormatException('ID coppia vuoto');
    return 'drivesync.manual-run.v1.${sha256.convert(utf8.encode(pairId))}';
  }

  Future<ManualRunSummary?> load(String pairId) async {
    final raw = await _preferences.getString(_key(pairId));
    if (raw == null) return null;
    final value = jsonDecode(raw);
    if (value is! Map<String, dynamic>) {
      throw const FormatException('Esito operazione non valido');
    }
    return ManualRunSummary.fromJson(value);
  }

  Future<void> save(String pairId, ManualRunSummary summary) async {
    await _preferences.setString(_key(pairId), jsonEncode(summary.toJson()));
    _changed.add(pairId);
  }

  Future<void> delete(String pairId) async {
    await _preferences.remove(_key(pairId));
    _changed.add(pairId);
  }
}

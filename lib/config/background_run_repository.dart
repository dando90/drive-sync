import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../sync/background_sync_runner.dart';

/// Display-only status, not a transfer journal or a synchronization baseline.
/// A null status means the process may have stopped before reporting an outcome.
class BackgroundRunSummary {
  const BackgroundRunSummary({
    required this.startedAt,
    this.finishedAt,
    this.status,
    this.completedUploads,
    this.totalUploads,
    this.countsTransfers = false,
  });
  final DateTime startedAt;
  final DateTime? finishedAt;
  final BackgroundRunStatus? status;
  final int? completedUploads;
  final int? totalUploads;

  /// Older records count uploads only; new records count transfers both ways.
  final bool countsTransfers;

  Map<String, Object?> toJson() {
    if ((finishedAt == null) != (status == null)) {
      throw const FormatException('Esito non valido');
    }
    if ((completedUploads == null) != (totalUploads == null) ||
        (completedUploads != null &&
            (completedUploads! < 0 ||
                totalUploads! < 0 ||
                completedUploads! > totalUploads!))) {
      throw const FormatException('Avanzamento non valido');
    }
    return {
      'version': 1,
      'started': startedAt.toUtc().millisecondsSinceEpoch,
      'finished': finishedAt?.toUtc().millisecondsSinceEpoch,
      'status': status?.name,
      'completedUploads': completedUploads,
      'totalUploads': totalUploads,
      'countsTransfers': countsTransfers,
    };
  }

  factory BackgroundRunSummary.fromJson(Map<String, dynamic> data) {
    if (data['version'] != 1 ||
        data['started'] is! int ||
        (data['finished'] != null && data['finished'] is! int) ||
        (data['status'] != null && data['status'] is! String) ||
        (data['completedUploads'] != null &&
            data['completedUploads'] is! int) ||
        (data['totalUploads'] != null && data['totalUploads'] is! int)) {
      throw const FormatException('Esito non valido');
    }
    if (data['countsTransfers'] != null && data['countsTransfers'] is! bool) {
      throw const FormatException('Esito non valido');
    }
    try {
      final result = BackgroundRunSummary(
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
        status: data['status'] == null
            ? null
            : BackgroundRunStatus.values.byName(data['status'] as String),
        completedUploads: data['completedUploads'] as int?,
        totalUploads: data['totalUploads'] as int?,
        countsTransfers: data['countsTransfers'] as bool? ?? false,
      );
      result.toJson();
      return result;
    } on ArgumentError {
      throw const FormatException('Esito non valido');
    }
  }
}

class BackgroundRunRepository {
  BackgroundRunRepository({SharedPreferencesAsync? preferences})
    : _preferences = preferences ?? SharedPreferencesAsync();
  final SharedPreferencesAsync _preferences;

  String _key(String pairId) {
    if (pairId.isEmpty) throw const FormatException('ID coppia vuoto');
    return 'drivesync.background-run.v1.${sha256.convert(utf8.encode(pairId))}';
  }

  Future<BackgroundRunSummary?> load(String pairId) async {
    final raw = await _preferences.getString(_key(pairId));
    if (raw == null) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Esito non valido');
    }
    return BackgroundRunSummary.fromJson(decoded);
  }

  Future<void> save(String pairId, BackgroundRunSummary summary) =>
      _preferences.setString(_key(pairId), jsonEncode(summary.toJson()));

  Future<void> delete(String pairId) => _preferences.remove(_key(pairId));
}

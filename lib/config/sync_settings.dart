import 'dart:math';

import '../sync/sync_planner.dart';

/// A fresh pair must not accidentally inherit a deleted pair's history if the
/// wall clock changes or a timestamp is reused.
String newFolderPairId() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

/// Persistent configuration only; OAuth credentials and access tokens never
/// belong in this object.
class FolderPair {
  const FolderPair({
    required this.id,
    required this.localTreeUri,
    required this.driveFolderId,
    required this.direction,
    this.driveAccountId,
    this.driveFolderLabel,
    this.networkPolicy,
  });

  final String id;
  final String localTreeUri;
  final String driveFolderId;
  final SyncDirection direction;
  final String? driveAccountId;

  /// Display-only name captured at selection time; never used as identity.
  final String? driveFolderLabel;
  final NetworkPolicy? networkPolicy;

  Map<String, Object?> toJson() => {
    'id': id,
    'localTreeUri': localTreeUri,
    'driveFolderId': driveFolderId,
    'direction': direction.name,
    'driveAccountId': driveAccountId,
    'driveFolderLabel': driveFolderLabel,
    'networkPolicy': networkPolicy?.name,
  };

  factory FolderPair.fromJson(Map<String, dynamic> json) {
    String requiredText(String key) {
      final value = json[key];
      if (value is! String || value.isEmpty) {
        throw FormatException('Campo non valido: $key');
      }
      return value;
    }

    final account = json['driveAccountId'];
    if (account != null && (account is! String || account.isEmpty)) {
      throw const FormatException('Account Drive non valido');
    }
    final label = json['driveFolderLabel'];
    if (label != null && (label is! String || label.isEmpty)) {
      throw const FormatException('Nome cartella Drive non valido');
    }
    final policyName = json['networkPolicy'];
    if (policyName != null && policyName is! String) {
      throw const FormatException('Politica di rete non valida');
    }
    try {
      return FolderPair(
        id: requiredText('id'),
        localTreeUri: requiredText('localTreeUri'),
        driveFolderId: requiredText('driveFolderId'),
        direction: SyncDirection.values.byName(requiredText('direction')),
        driveAccountId: account as String?,
        driveFolderLabel: label as String?,
        networkPolicy: policyName == null
            ? null
            : NetworkPolicy.values.byName(policyName),
      );
    } on ArgumentError {
      throw const FormatException('Direzione o politica di rete sconosciuta');
    }
  }
}

class SyncSettings {
  const SyncSettings({required this.defaultNetwork, required this.pairs});
  final NetworkPolicy defaultNetwork;
  final List<FolderPair> pairs;

  Map<String, Object?> toJson() => {
    'version': 1,
    'defaultNetwork': defaultNetwork.name,
    'pairs': pairs.map((pair) => pair.toJson()).toList(),
  };

  factory SyncSettings.fromJson(Map<String, dynamic> json) {
    if (json['version'] != 1 ||
        json['defaultNetwork'] is! String ||
        json['pairs'] is! List) {
      throw const FormatException(
        'Configurazione non valida o versione non supportata',
      );
    }
    try {
      final pairs = (json['pairs'] as List)
          .map((entry) {
            if (entry is! Map<String, dynamic>) {
              throw const FormatException('Coppia non valida');
            }
            return FolderPair.fromJson(entry);
          })
          .toList(growable: false);
      if (pairs.map((pair) => pair.id).toSet().length != pairs.length) {
        throw const FormatException('Identificativo coppia duplicato');
      }
      return SyncSettings(
        defaultNetwork: NetworkPolicy.values.byName(
          json['defaultNetwork'] as String,
        ),
        pairs: pairs,
      );
    } on ArgumentError {
      throw const FormatException('Politica di rete sconosciuta');
    }
  }
}

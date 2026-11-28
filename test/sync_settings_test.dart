import 'dart:convert';

import 'package:drivesync/config/sync_settings.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('configuration round trip keeps pair override', () {
    const settings = SyncSettings(
      defaultNetwork: NetworkPolicy.wifiOnly,
      pairs: [
        FolderPair(
          id: '1',
          localTreeUri: 'content://tree/1',
          driveFolderId: 'drive-id',
          driveAccountId: 'account-id',
          driveFolderLabel: 'Il mio Drive / Prove',
          direction: SyncDirection.bidirectional,
          networkPolicy: NetworkPolicy.roaming,
        ),
      ],
    );
    final decoded = SyncSettings.fromJson(
      jsonDecode(jsonEncode(settings.toJson())) as Map<String, dynamic>,
    );
    expect(decoded.defaultNetwork, NetworkPolicy.wifiOnly);
    expect(decoded.pairs.single.networkPolicy, NetworkPolicy.roaming);
    expect(decoded.pairs.single.driveAccountId, 'account-id');
    expect(decoded.pairs.single.driveFolderLabel, 'Il mio Drive / Prove');
  });

  test('older pairs load without an account and require reassociation', () {
    final pair = FolderPair.fromJson({
      'id': 'old',
      'localTreeUri': 'content://tree/1',
      'driveFolderId': 'root',
      'direction': 'bidirectional',
    });
    expect(pair.driveAccountId, isNull);
    expect(pair.driveFolderLabel, isNull);
  });
  test('unknown policy is rejected', () {
    expect(
      () => SyncSettings.fromJson({
        'version': 1,
        'defaultNetwork': 'unknown',
        'pairs': [],
      }),
      throwsFormatException,
    );
  });
}

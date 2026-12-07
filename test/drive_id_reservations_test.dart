import 'dart:async';

import 'package:drivesync/drive/drive_id_reservations.dart';
import 'package:drivesync/drive/secure_upload_sessions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class MemoryVault implements SecretVault {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

void main() {
  test(
    'does not request an ID if network changes during authentication',
    () async {
      var allowed = true;
      var calls = 0;
      final vault = MemoryVault();
      final reservations = DriveIdReservations(
        client: MockClient((_) async {
          calls++;
          return http.Response('{"ids":["id"]}', 200);
        }),
        headers: () async {
          allowed = false;
          return {};
        },
        vault: vault,
      );
      await expectLater(
        reservations.reserve('identity', networkPermitted: () => allowed),
        throwsStateError,
      );
      expect(calls, 0);
      expect(vault.values, isEmpty);
    },
  );
  test('persists one generated ID and reuses it after restart', () async {
    final vault = MemoryVault();
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      return http.Response('{"ids":["reserved-id"]}', 200);
    });
    final first = DriveIdReservations(
      client: client,
      headers: () async => {},
      vault: vault,
    );
    expect(
      await first.reserve('pair:path:hash', networkPermitted: () => true),
      'reserved-id',
    );
    final restarted = DriveIdReservations(
      client: client,
      headers: () async => {},
      vault: vault,
    );
    expect(
      await restarted.reserve('pair:path:hash', networkPermitted: () => false),
      'reserved-id',
    );
    expect(calls, 1);
    expect(await restarted.findReserved('pair:path:hash'), 'reserved-id');
    expect(await restarted.findReserved('different'), isNull);
    expect(calls, 1);
    expect(vault.values.keys.single, isNot(contains('pair:path:hash')));
  });
  test('coalesces concurrent reservation requests', () async {
    final vault = MemoryVault();
    var calls = 0;
    final response = Completer<http.Response>();
    final client = MockClient((request) {
      calls++;
      return response.future;
    });
    final reservations = DriveIdReservations(
      client: client,
      headers: () async => {},
      vault: vault,
    );
    final first = reservations.reserve('same', networkPermitted: () => true);
    final second = reservations.reserve('same', networkPermitted: () => true);
    await Future<void>.delayed(Duration.zero);
    response.complete(http.Response('{"ids":["id"]}', 200));
    expect(await Future.wait([first, second]), ['id', 'id']);
    expect(calls, 1);
  });
  test('does not allocate when network is forbidden', () async {
    final client = MockClient(
      (_) async => throw StateError('unexpected request'),
    );
    final reservations = DriveIdReservations(
      client: client,
      headers: () async => {},
      vault: MemoryVault(),
    );
    await expectLater(
      reservations.reserve('id', networkPermitted: () => false),
      throwsStateError,
    );
  });
}

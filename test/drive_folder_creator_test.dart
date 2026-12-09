import 'dart:convert';
import 'package:drivesync/drive/drive_folder_creator.dart';
import 'package:drivesync/drive/drive_id_reservations.dart';
import 'package:drivesync/drive/drive_lookup.dart';
import 'package:drivesync/ports/secret_vault.dart';
import 'package:drivesync/sync/run_guard.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class Vault implements SecretVault {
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

class Guard implements SyncRunGuard {
  bool held = false;
  @override
  Future<SyncRunLease?> tryAcquire(String pairId) async {
    if (held) return null;
    held = true;
    return Lease(this);
  }
}

class Lease implements SyncRunLease {
  Lease(this.guard);
  final Guard guard;
  @override
  Future<void> release() async {
    guard.held = false;
  }
}

class Remote {
  bool exists = false;
  bool collision = false;
  bool dropResponse = false;
  bool wrongParent = false;
  bool duplicateAfterCreate = false;
  int creates = 0;
  late final http.Client client = MockClient((request) async {
    if (request.url.path == '/drive/v3/files/generateIds') {
      return http.Response('{"ids":["reserved"]}', 200);
    }
    if (request.url.path == '/drive/v3/files' && request.method == 'GET') {
      return http.Response(
        jsonEncode({
          'files': duplicateAfterCreate && exists
              ? [
                  {
                    'id': 'reserved',
                    'name': 'folder',
                    'mimeType': DriveFolderCreator.folderMime,
                  },
                  {
                    'id': 'other',
                    'name': 'folder',
                    'mimeType': DriveFolderCreator.folderMime,
                  },
                ]
              : collision
              ? [
                  {'id': 'other', 'name': 'folder', 'mimeType': 'text/plain'},
                ]
              : exists
              ? [
                  {
                    'id': 'reserved',
                    'name': 'folder',
                    'mimeType': DriveFolderCreator.folderMime,
                  },
                ]
              : [],
        }),
        200,
      );
    }
    if (request.url.path == '/drive/v3/files' && request.method == 'POST') {
      creates++;
      expect(jsonDecode(request.body)['id'], 'reserved');
      exists = true;
      if (dropResponse) {
        dropResponse = false;
        throw StateError('response lost');
      }
      return http.Response('{"id":"reserved"}', 200);
    }
    if (request.url.path == '/drive/v3/files/reserved') {
      return http.Response(
        jsonEncode({
          'id': 'reserved',
          'name': 'folder',
          'mimeType': DriveFolderCreator.folderMime,
          'parents': [wrongParent ? 'other' : 'parent'],
          'trashed': false,
        }),
        200,
      );
    }
    throw StateError('Unexpected request');
  });
}

void main() {
  late Vault vault;
  late Guard guard;
  late Remote remote;
  late DriveFolderCreator creator;
  setUp(() {
    vault = Vault();
    guard = Guard();
    remote = Remote();
    Future<Map<String, String>> headers() async => {};
    creator = DriveFolderCreator(
      client: remote.client,
      headers: headers,
      lookup: DriveLookup(
        client: remote.client,
        headers: headers,
        networkPermitted: () => true,
      ),
      ids: DriveIdReservations(
        client: remote.client,
        headers: headers,
        vault: vault,
      ),
      guard: guard,
    );
  });
  Future<String> run({bool Function()? allowed}) => creator.ensureFolder(
    pairId: 'pair',
    expectedAccountId: 'account',
    currentAccountId: 'account',
    parentId: 'parent',
    name: 'folder',
    networkPermitted: allowed ?? () => true,
  );

  test('creates and verifies a folder using a reserved identifier', () async {
    expect(await run(), 'reserved');
    expect(remote.creates, 1);
    expect(vault.values, isEmpty);
    expect(guard.held, isFalse);
  });
  test(
    'reconciles a lost creation response without creating another folder',
    () async {
      remote.dropResponse = true;
      await expectLater(run(), throwsStateError);
      expect(vault.values, isNotEmpty);
      expect(await run(), 'reserved');
      expect(remote.creates, 1);
      expect(vault.values, isEmpty);
    },
  );
  test('reuses an existing folder without creating one', () async {
    remote.exists = true;
    expect(await run(), 'reserved');
    expect(remote.creates, 0);
  });
  test('rejects a file collision before creating a folder', () async {
    remote.collision = true;
    await expectLater(run(), throwsStateError);
    expect(remote.creates, 0);
  });
  test('retains reservation if folder identity cannot be verified', () async {
    remote.wrongParent = true;
    await expectLater(run(), throwsFormatException);
    expect(vault.values, isNotEmpty);
    expect(guard.held, isFalse);
  });
  test('stops on a concurrent duplicate and keeps the reservation', () async {
    remote.duplicateAfterCreate = true;
    await expectLater(run(), throwsStateError);
    expect(remote.creates, 1);
    expect(vault.values, isNotEmpty);
  });
  test('rejects network loss and concurrent execution', () async {
    await expectLater(run(allowed: () => false), throwsStateError);
    guard.held = true;
    await expectLater(run(), throwsStateError);
    expect(remote.creates, 0);
  });
  test(
    'does not create when permission changes while preparing headers',
    () async {
      var allowed = true;
      creator = DriveFolderCreator(
        client: remote.client,
        headers: () async {
          allowed = false;
          return {};
        },
        lookup: creator.lookup,
        ids: creator.ids,
        guard: guard,
      );
      await expectLater(run(allowed: () => allowed), throwsStateError);
      expect(remote.creates, 0);
      expect(vault.values, isNotEmpty);
      expect(guard.held, isFalse);
    },
  );
}

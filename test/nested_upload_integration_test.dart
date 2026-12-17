import 'dart:convert';

import 'package:drivesync/drive/drive_checksum_resolver.dart';
import 'package:drivesync/drive/drive_folder_creator.dart';
import 'package:drivesync/drive/drive_folder_path.dart';
import 'package:drivesync/drive/drive_id_reservations.dart';
import 'package:drivesync/drive/drive_lookup.dart';
import 'package:drivesync/drive/new_file_upload.dart';
import 'package:drivesync/drive/resumable_upload.dart';
import 'package:drivesync/drive/secure_upload_sessions.dart';
import 'package:drivesync/sync/empty_directory_upload.dart';
import 'package:drivesync/sync/storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'new_file_upload_test.dart'
    show
        MemoryVault,
        MemoryGuard,
        MemoryHistory,
        MemoryUploadIntents,
        Source,
        digest,
        version;

class FakeDrive {
  final entries = <String, Map<String, dynamic>>{};
  int nextId = 0;
  int folderCreates = 0;
  int fileCreates = 0;
  bool loseFolderResponse = false;
  bool loseFileResponse = false;
  Map<String, dynamic>? pending;
  late final client = MockClient((request) async {
    final path = request.url.path;
    if (path == '/drive/v3/files/generateIds') {
      return http.Response(
        jsonEncode({
          'ids': ['id${++nextId}'],
        }),
        200,
      );
    }
    if (path == '/drive/v3/files' && request.method == 'GET') {
      final q = request.url.queryParameters['q']!;
      final match = RegExp(
        r"^'([^']+)' in parents and name = '([^']+)'",
      ).firstMatch(q)!;
      final matches = entries.entries.where(
        (entry) =>
            entry.value['parent'] == match[1] &&
            entry.value['name'] == match[2],
      );
      return http.Response(
        jsonEncode({
          'files': [
            for (final e in matches)
              {
                'id': e.key,
                'name': e.value['name'],
                'mimeType': e.value['mimeType'],
              },
          ],
        }),
        200,
      );
    }
    if (path == '/drive/v3/files' && request.method == 'POST') {
      final value = jsonDecode(request.body) as Map<String, dynamic>;
      folderCreates++;
      entries[value['id'] as String] = {
        'name': value['name'],
        'parent': (value['parents'] as List).single,
        'mimeType': value['mimeType'],
      };
      if (loseFolderResponse) {
        loseFolderResponse = false;
        throw StateError('response lost');
      }
      return http.Response(jsonEncode({'id': value['id']}), 200);
    }
    if (path == '/upload/drive/v3/files' && request.method == 'POST') {
      fileCreates++;
      pending = jsonDecode(request.body) as Map<String, dynamic>;
      return http.Response(
        '',
        200,
        headers: {'location': 'https://www.googleapis.com/upload/session'},
      );
    }
    if (path == '/upload/session' && request.method == 'PUT') {
      final value = pending!;
      entries[value['id'] as String] = {
        'name': value['name'],
        'parent': (value['parents'] as List).single,
        'mimeType': 'text/plain',
      };
      if (loseFileResponse) {
        loseFileResponse = false;
        throw StateError('response lost');
      }
      return http.Response(jsonEncode({'id': value['id']}), 200);
    }
    if (path.startsWith('/drive/v3/files/')) {
      final id = path.split('/').last;
      final value = entries[id]!;
      return http.Response(
        jsonEncode({
          'id': id,
          'name': value['name'],
          'mimeType': value['mimeType'],
          'parents': [value['parent']],
          'trashed': false,
          if (value['mimeType'] == 'text/plain') ...{
            'size': '3',
            'modifiedTime': '2025-01-01T00:00:00Z',
            'sha256Checksum': digest,
          },
        }),
        200,
      );
    }
    throw StateError('unexpected request');
  });
}

void main() {
  test(
    'creates an empty nested path and reuses it without duplicates',
    () async {
      final remote = FakeDrive();
      final vault = MemoryVault();
      final guard = MemoryGuard();
      Future<Map<String, String>> headers() async => {};
      final lookup = DriveLookup(
        client: remote.client,
        headers: headers,
        networkPermitted: () => true,
      );
      final ids = DriveIdReservations(
        client: remote.client,
        headers: headers,
        vault: vault,
      );
      final creator = DriveFolderCreator(
        client: remote.client,
        headers: headers,
        lookup: lookup,
        ids: ids,
        guard: guard,
      );
      final resolver = DriveFolderPath(lookup);
      Future<void> run() => const EmptyDirectoryUpload().run(
        path: 'a/b',
        permitted: () => true,
        scan: () async =>
            const LocalSnapshot(files: [], directories: ['a', 'a/b']),
        create: (path) async {
          await resolver.ensure(
            rootId: 'root-id',
            relativePath: path,
            networkPermitted: () => true,
            ensureFolder: (parent, name) => creator.ensureFolder(
              pairId: 'pair',
              expectedAccountId: 'account',
              currentAccountId: 'account',
              parentId: parent,
              name: name,
              networkPermitted: () => true,
            ),
          );
        },
      );
      await run();
      await run();
      expect(remote.folderCreates, 2);
      expect(remote.entries.length, 2);
      expect(vault.values, isEmpty);
    },
  );
  test(
    'nested upload resumes after lost folder and file responses without duplicates',
    () async {
      final remote = FakeDrive()
        ..loseFolderResponse = true
        ..loseFileResponse = true;
      final vault = MemoryVault();
      final guard = MemoryGuard();
      final history = MemoryHistory();
      Future<Map<String, String>> headers() async => {};
      final lookup = DriveLookup(
        client: remote.client,
        headers: headers,
        networkPermitted: () => true,
      );
      final ids = DriveIdReservations(
        client: remote.client,
        headers: headers,
        vault: vault,
      );
      final folder = DriveFolderCreator(
        client: remote.client,
        headers: headers,
        lookup: lookup,
        ids: ids,
        guard: guard,
      );
      final resolver = DriveFolderPath(lookup);
      final upload = NewFileUpload(
        guard: guard,
        history: history,
        intents: MemoryUploadIntents(),
        lookup: lookup,
        ids: ids,
        uploader: ResumableDriveUpload(
          client: remote.client,
          headers: headers,
          sessions: SecureUploadSessions(vault: vault),
        ),
        checksum: DriveChecksumResolver(
          client: remote.client,
          headers: headers,
        ),
      );
      Future<void> run() async {
        final parent = await resolver.ensure(
          rootId: 'root-id',
          relativePath: 'a/b',
          networkPermitted: () => true,
          ensureFolder: (id, name) => folder.ensureFolder(
            pairId: 'pair',
            expectedAccountId: 'account',
            currentAccountId: 'account',
            parentId: id,
            name: name,
            networkPermitted: () => true,
          ),
        );
        await upload.run(
          pairId: 'pair',
          expectedAccountId: 'account',
          currentAccountId: () => 'account',
          parentId: parent,
          relativePath: 'a/b/file.txt',
          expectedLocal: version,
          source: Source(),
          verifyLocal: () async => version,
          networkPermitted: () => true,
          verifyParent: () async =>
              await resolver.resolve(
                rootId: 'root-id',
                relativePath: 'a/b',
                networkPermitted: () => true,
              ) ==
              parent,
        );
      }

      await expectLater(run(), throwsStateError);
      expect(remote.folderCreates, 1);
      await expectLater(run(), throwsStateError);
      expect(remote.folderCreates, 2);
      expect(remote.fileCreates, 1);
      await run();
      expect(remote.folderCreates, 2);
      expect(remote.fileCreates, 1);
      expect(remote.entries.length, 3);
      expect(history.values['a/b/file.txt']!.cloud!.fingerprint, digest);
      expect(vault.values, isEmpty);
    },
  );
}

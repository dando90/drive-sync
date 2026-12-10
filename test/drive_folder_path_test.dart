import 'dart:convert';
import 'package:drivesync/drive/drive_folder_path.dart';
import 'package:drivesync/drive/drive_lookup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const mime = 'application/vnd.google-apps.folder';
  test('verified root refuses a missing or trashed selected folder', () async {
    var status = 404;
    final client = MockClient((request) async {
      expect(request.url.path, '/drive/v3/files/root-id');
      if (status == 404) return http.Response('', 404);
      return http.Response(
        jsonEncode({'id': 'root-id', 'mimeType': mime, 'trashed': true}),
        200,
      );
    });
    final resolver = DriveFolderPath(
      DriveLookup(
        client: client,
        headers: () async => {},
        networkPermitted: () => true,
      ),
    );
    await expectLater(
      resolver.resolveVerified(
        rootId: 'root-id',
        relativePath: '',
        networkPermitted: () => true,
      ),
      throwsStateError,
    );
    var creationCalled = false;
    await expectLater(
      resolver.ensureVerified(
        rootId: 'root-id',
        relativePath: 'a',
        networkPermitted: () => true,
        ensureFolder: (_, __) async {
          creationCalled = true;
          return 'id';
        },
      ),
      throwsStateError,
    );
    expect(creationCalled, isFalse);
    status = 200;
    await expectLater(
      resolver.resolveVerified(
        rootId: 'root-id',
        relativePath: '',
        networkPermitted: () => true,
      ),
      throwsFormatException,
    );
  });

  test('verified root resolves the account root alias', () async {
    final client = MockClient(
      (request) async => http.Response(
        jsonEncode({'id': 'real-root', 'mimeType': mime, 'trashed': false}),
        200,
      ),
    );
    final resolver = DriveFolderPath(
      DriveLookup(
        client: client,
        headers: () async => {},
        networkPermitted: () => true,
      ),
    );
    expect(
      await resolver.resolveVerified(
        rootId: 'root',
        relativePath: '',
        networkPermitted: () => true,
      ),
      'real-root',
    );
  });
  test(
    'directory creation is not reported successful if selected root disappears',
    () async {
      var created = false;
      final client = MockClient((request) async {
        if (request.url.path == '/drive/v3/files/root-id') {
          return http.Response(
            jsonEncode({'id': 'root-id', 'mimeType': mime, 'trashed': created}),
            200,
          );
        }
        if (request.url.path == '/drive/v3/files') {
          return http.Response(
            jsonEncode({
              'files': [
                {'id': 'id-a', 'name': 'a', 'mimeType': mime},
              ],
            }),
            200,
          );
        }
        if (request.url.path == '/drive/v3/files/id-a') {
          return http.Response(
            jsonEncode({
              'id': 'id-a',
              'name': 'a',
              'mimeType': mime,
              'parents': ['root-id'],
              'trashed': false,
            }),
            200,
          );
        }
        throw StateError('unexpected request');
      });
      final resolver = DriveFolderPath(
        DriveLookup(
          client: client,
          headers: () async => {},
          networkPermitted: () => true,
        ),
      );
      await expectLater(
        resolver.ensureVerified(
          rootId: 'root-id',
          relativePath: 'a',
          networkPermitted: () => true,
          ensureFolder: (_, __) async {
            created = true;
            return 'id-a';
          },
        ),
        throwsFormatException,
      );
      expect(created, isTrue);
    },
  );
  test('resolves and checks every existing component', () async {
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      if (request.url.path == '/drive/v3/files') {
        final query = request.url.queryParameters['q']!;
        final first = query.contains("'root-id' in parents");
        return http.Response(
          jsonEncode({
            'files': [
              {
                'id': first ? 'id-a' : 'id-b',
                'name': first ? 'a' : 'b',
                'mimeType': mime,
              },
            ],
          }),
          200,
        );
      }
      final first = request.url.path.endsWith('id-a');
      return http.Response(
        jsonEncode({
          'id': first ? 'id-a' : 'id-b',
          'name': first ? 'a' : 'b',
          'mimeType': mime,
          'parents': [first ? 'root-id' : 'id-a'],
          'trashed': false,
        }),
        200,
      );
    });
    final resolver = DriveFolderPath(
      DriveLookup(
        client: client,
        headers: () async => {},
        networkPermitted: () => true,
      ),
    );
    expect(
      await resolver.resolve(
        rootId: 'root-id',
        relativePath: 'a/b',
        networkPermitted: () => true,
      ),
      'id-b',
    );
    expect(calls, 4);
    final created = <String>[];
    final ensured = await resolver.ensure(
      rootId: 'root-id',
      relativePath: 'a/b',
      networkPermitted: () => true,
      ensureFolder: (parent, name) async {
        created.add('$parent/$name');
        return name == 'a' ? 'id-a' : 'id-b';
      },
    );
    expect(ensured, 'id-b');
    expect(created, ['root-id/a', 'id-a/b']);
  });
  test('missing component returns null without creating anything', () async {
    final client = MockClient((request) async {
      expect(request.method, 'GET');
      return http.Response('{"files":[]}', 200);
    });
    final resolver = DriveFolderPath(
      DriveLookup(
        client: client,
        headers: () async => {},
        networkPermitted: () => true,
      ),
    );
    expect(
      await resolver.resolve(
        rootId: 'root-id',
        relativePath: 'a',
        networkPermitted: () => true,
      ),
      isNull,
    );
  });
  test('a file at a folder path is a conflict', () async {
    final client = MockClient(
      (_) async => http.Response(
        '{"files":[{"id":"id","name":"a","mimeType":"text/plain"}]}',
        200,
      ),
    );
    final resolver = DriveFolderPath(
      DriveLookup(
        client: client,
        headers: () async => {},
        networkPermitted: () => true,
      ),
    );
    await expectLater(
      resolver.resolve(
        rootId: 'root-id',
        relativePath: 'a',
        networkPermitted: () => true,
      ),
      throwsStateError,
    );
  });
  test('rejects traversal and forbidden network', () async {
    final client = MockClient((_) async => throw StateError('unexpected call'));
    final resolver = DriveFolderPath(
      DriveLookup(
        client: client,
        headers: () async => {},
        networkPermitted: () => true,
      ),
    );
    await expectLater(
      resolver.resolve(
        rootId: 'root-id',
        relativePath: '../a',
        networkPermitted: () => true,
      ),
      throwsFormatException,
    );
    await expectLater(
      resolver.resolve(
        rootId: 'root-id',
        relativePath: '',
        networkPermitted: () => false,
      ),
      throwsStateError,
    );
  });
}

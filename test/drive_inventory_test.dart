import 'package:drivesync/drive/drive_inventory.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

MockClient inventoryClient(
  Future<http.Response> Function(http.Request) handler,
) => MockClient((request) async {
  if (request.url.path == '/drive/v3/files/root') {
    return http.Response(
      '{"id":"root","name":"root","mimeType":"application/vnd.google-apps.folder","trashed":false}',
      200,
    );
  }
  if (request.url.path == '/drive/v3/files/dir') {
    return http.Response(
      '{"id":"dir","name":"sub","mimeType":"application/vnd.google-apps.folder","parents":["root"],"trashed":false}',
      200,
    );
  }
  return handler(request);
});

void main() {
  test('resolves root alias before checking child parent identity', () async {
    final queries = <String>[];
    final client = MockClient((request) async {
      switch (request.url.path) {
        case '/drive/v3/files/root':
        case '/drive/v3/files/root-id':
          return http.Response(
            '{"id":"root-id","mimeType":"application/vnd.google-apps.folder","trashed":false}',
            200,
          );
        case '/drive/v3/files/dir':
          return http.Response(
            '{"id":"dir","name":"sub","mimeType":"application/vnd.google-apps.folder","parents":["root-id"],"trashed":false}',
            200,
          );
        case '/drive/v3/files':
          final query = request.url.queryParameters['q']!;
          queries.add(query);
          return http.Response(
            query.startsWith("'root-id'")
                ? '{"files":[{"id":"dir","name":"sub","mimeType":"application/vnd.google-apps.folder"}]}'
                : '{"files":[]}',
            200,
          );
        default:
          throw StateError('Unexpected request');
      }
    });
    final snapshot = await DriveInventory(
      client: client,
      headers: () async => {},
      networkPermitted: () => true,
    ).scan('root');
    expect(snapshot.directories, ['sub']);
    expect(queries.first, startsWith("'root-id'"));
  });
  test(
    'missing selected folder cannot be mistaken for an empty inventory',
    () async {
      final client = MockClient((_) async => http.Response('not found', 404));
      await expectLater(
        DriveInventory(
          client: client,
          headers: () async => {},
          networkPermitted: () => true,
        ).scan('root'),
        throwsStateError,
      );
    },
  );
  test(
    'selected folder lost after listing invalidates the entire inventory',
    () async {
      var rootChecks = 0;
      final client = MockClient((request) async {
        if (request.url.path == '/drive/v3/files/root') {
          rootChecks++;
          return rootChecks == 1
              ? http.Response(
                  '{"id":"root","mimeType":"application/vnd.google-apps.folder","trashed":false}',
                  200,
                )
              : http.Response('not found', 404);
        }
        return http.Response('{"files":[]}', 200);
      });
      await expectLater(
        DriveInventory(
          client: client,
          headers: () async => {},
          networkPermitted: () => true,
        ).scan('root'),
        throwsStateError,
      );
    },
  );
  test('a moved child folder invalidates the entire inventory', () async {
    final client = MockClient((request) async {
      if (request.url.path == '/drive/v3/files/root') {
        return http.Response(
          '{"id":"root","mimeType":"application/vnd.google-apps.folder","trashed":false}',
          200,
        );
      }
      if (request.url.path == '/drive/v3/files/dir') {
        return http.Response(
          '{"id":"dir","name":"sub","mimeType":"application/vnd.google-apps.folder","parents":["other"],"trashed":false}',
          200,
        );
      }
      return http.Response(
        request.url.queryParameters['q']!.startsWith("'root'")
            ? '{"files":[{"id":"dir","name":"sub","mimeType":"application/vnd.google-apps.folder"}]}'
            : '{"files":[]}',
        200,
      );
    });
    await expectLater(
      DriveInventory(
        client: client,
        headers: () async => {},
        networkPermitted: () => true,
      ).scan('root'),
      throwsFormatException,
    );
  });
  test('rejects the same Drive ID repeated under different names', () async {
    final client = inventoryClient(
      (_) async => http.Response(
        '{"files":[{"id":"same","name":"a","mimeType":"text/plain","modifiedTime":"2025-01-01T00:00:00Z","size":"1"},{"id":"same","name":"b","mimeType":"text/plain","modifiedTime":"2025-01-01T00:00:00Z","size":"1"}]}',
        200,
      ),
    );
    await expectLater(
      DriveInventory(
        client: client,
        headers: () async => {},
        networkPermitted: () => true,
      ).scan('root'),
      throwsStateError,
    );
  });

  test(
    'does not send a scan request if policy changes during authentication',
    () async {
      var allowed = true;
      var calls = 0;
      final client = inventoryClient((_) async {
        calls++;
        return http.Response('{"files":[]}', 200);
      });
      await expectLater(
        DriveInventory(
          client: client,
          headers: () async {
            allowed = false;
            return {};
          },
          networkPermitted: () => allowed,
        ).scan('root'),
        throwsStateError,
      );
      expect(calls, 0);
    },
  );
  test('scans nested files and reports native Google documents', () async {
    final client = inventoryClient((request) async {
      final query = request.url.queryParameters['q']!;
      if (query.startsWith("'root'")) {
        return http.Response(
          '{"files":[{"id":"dir","name":"sub","mimeType":"application/vnd.google-apps.folder"},{"id":"doc","name":"doc","mimeType":"application/vnd.google-apps.document"}]}',
          200,
        );
      }
      return http.Response(
        '{"files":[{"id":"file","name":"x.txt","mimeType":"text/plain","modifiedTime":"2025-01-01T00:00:00Z","size":"3","sha256Checksum":"abc"}]}',
        200,
      );
    });
    final result = await DriveInventory(
      client: client,
      headers: () async => {},
      networkPermitted: () => true,
    ).scan('root');
    expect(result.files.single.path, 'sub/x.txt');
    expect(result.files.single.sha256, 'abc');
    expect(result.unsupported, ['doc']);
  });
  test('duplicate names abort the inventory', () async {
    final client = inventoryClient(
      (request) async => http.Response(
        '{"files":[{"id":"1","name":"same","mimeType":"application/vnd.google-apps.folder"},{"id":"2","name":"same","mimeType":"application/vnd.google-apps.folder"}]}',
        200,
      ),
    );
    await expectLater(
      DriveInventory(
        client: client,
        headers: () async => {},
        networkPermitted: () => true,
      ).scan('root'),
      throwsStateError,
    );
  });
  test(
    'does not request the next page if the network becomes forbidden',
    () async {
      var allowed = true;
      var requests = 0;
      final client = inventoryClient((request) async {
        requests++;
        allowed = false;
        return http.Response('{"files":[],"nextPageToken":"next"}', 200);
      });
      await expectLater(
        DriveInventory(
          client: client,
          headers: () async => {},
          networkPermitted: () => allowed,
        ).scan('root'),
        throwsStateError,
      );
      expect(requests, 1);
    },
  );
  test('partial listing is never returned after failure', () async {
    var requests = 0;
    final client = inventoryClient((request) async {
      requests++;
      return requests == 1
          ? http.Response('{"files":[],"nextPageToken":"next"}', 200)
          : http.Response('', 503);
    });
    await expectLater(
      DriveInventory(
        client: client,
        headers: () async => {},
        networkPermitted: () => true,
      ).scan('root'),
      throwsStateError,
    );
  });
  test('rejects the final page if the network becomes forbidden', () async {
    var allowed = true;
    final client = inventoryClient((request) async {
      allowed = false;
      return http.Response('{"files":[]}', 200);
    });
    await expectLater(
      DriveInventory(
        client: client,
        headers: () async => {},
        networkPermitted: () => allowed,
      ).scan('root'),
      throwsStateError,
    );
  });
}

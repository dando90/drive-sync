import 'package:drivesync/drive/drive_lookup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test(
    'does not send a lookup if policy changes during authentication',
    () async {
      var allowed = true;
      var calls = 0;
      final lookup = DriveLookup(
        client: MockClient((_) async {
          calls++;
          return http.Response('{"files":[]}', 200);
        }),
        headers: () async {
          allowed = false;
          return {};
        },
        networkPermitted: () => allowed,
      );
      await expectLater(lookup.findByName('root', 'file'), throwsStateError);
      expect(calls, 0);
    },
  );
  test('resolves the account-relative root alias to a concrete ID', () async {
    final client = MockClient((request) async {
      expect(request.url.path, '/drive/v3/files/root');
      return http.Response('{"id":"root-id"}', 200);
    });
    final lookup = DriveLookup(
      client: client,
      headers: () async => {},
      networkPermitted: () => true,
    );
    expect(await lookup.canonicalFolderId('root'), 'root-id');
  });
  test('finds every name match over multiple pages with escaped query', () async {
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      expect(request.url.queryParameters['q'], contains(r"name = 'a\'b'"));
      if (requests == 1) {
        return http.Response(
          '{"files":[{"id":"a","name":"a\'b","mimeType":"text/plain"}],"nextPageToken":"next"}',
          200,
        );
      }
      return http.Response(
        '{"files":[{"id":"b","name":"a\'b","mimeType":"application/vnd.google-apps.folder"}]}',
        200,
      );
    });
    final lookup = DriveLookup(
      client: client,
      headers: () async => {},
      networkPermitted: () => true,
    );
    expect(
      (await lookup.findByName('parent', "a'b")).map((entry) => entry.id),
      ['a', 'b'],
    );
  });
  test('rejects mismatched parent or trashed file during verification', () async {
    final client = MockClient(
      (_) async => http.Response(
        '{"id":"id","name":"a","mimeType":"text/plain","parents":["other"],"size":"1","modifiedTime":"2025-01-01T00:00:00Z","trashed":false}',
        200,
      ),
    );
    final lookup = DriveLookup(
      client: client,
      headers: () async => {},
      networkPermitted: () => true,
    );
    await expectLater(
      lookup.verifyIdentity(fileId: 'id', parentId: 'parent', name: 'a'),
      throwsFormatException,
    );
  });
  test('does not return a stale result if network becomes forbidden', () async {
    var allowed = true;
    final client = MockClient((_) async {
      allowed = false;
      return http.Response('{"files":[]}', 200);
    });
    final lookup = DriveLookup(
      client: client,
      headers: () async => {},
      networkPermitted: () => allowed,
    );
    await expectLater(lookup.findByName('parent', 'a'), throwsStateError);
  });
}

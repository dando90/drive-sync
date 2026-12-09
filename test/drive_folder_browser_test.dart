import 'package:drivesync/drive/drive_folder_browser.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('lists all pages with authorization', () async {
    var calls = 0;
    final client = MockClient((request) async {
      expect(request.headers['Authorization'], 'Bearer test');
      if (request.url.path == '/drive/v3/files/root') {
        return http.Response(
          '{"id":"root","mimeType":"application/vnd.google-apps.folder","trashed":false}',
          200,
        );
      }
      calls++;
      if (calls == 1) {
        return http.Response(
          '{"files":[{"id":"a","name":"Alpha"}],"nextPageToken":"next"}',
          200,
        );
      }
      expect(request.url.queryParameters['pageToken'], 'next');
      return http.Response('{"files":[{"id":"b","name":"Beta"}]}', 200);
    });
    final browser = DriveFolderBrowser(
      client: client,
      headers: () async => {'Authorization': 'Bearer test'},
    );
    expect((await browser.listChildren('root')).map((f) => f.name), [
      'Alpha',
      'Beta',
    ]);
  });

  test('does not return partial results after an API failure', () async {
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      return calls == 1
          ? http.Response(
              '{"files":[{"id":"a","name":"Alpha"}],"nextPageToken":"next"}',
              200,
            )
          : http.Response('failure', 503);
    });
    final browser = DriveFolderBrowser(client: client, headers: () async => {});
    await expectLater(browser.listChildren('root'), throwsStateError);
  });
  test(
    'rejects repeated IDs across pages instead of displaying partial results',
    () async {
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        return calls == 1
            ? http.Response(
                '{"files":[{"id":"a","name":"Prima"}],"nextPageToken":"next"}',
                200,
              )
            : http.Response('{"files":[{"id":"a","name":"Seconda"}]}', 200);
      });
      final browser = DriveFolderBrowser(
        client: client,
        headers: () async => {},
      );
      await expectLater(browser.listChildren('root'), throwsFormatException);
    },
  );
  test(
    'allows duplicate names with distinct IDs and rejects empty identifiers',
    () async {
      var invalid = false;
      final client = MockClient(
        (request) async => request.url.path == '/drive/v3/files/root'
            ? http.Response(
                '{"id":"root","mimeType":"application/vnd.google-apps.folder","trashed":false}',
                200,
              )
            : http.Response(
                invalid
                    ? '{"files":[{"id":"","name":"Cartella"}]}'
                    : '{"files":[{"id":"a","name":"Cartella"},{"id":"b","name":"Cartella"}]}',
                200,
              ),
      );
      final browser = DriveFolderBrowser(
        client: client,
        headers: () async => {},
      );
      expect(await browser.listChildren('root'), hasLength(2));
      invalid = true;
      await expectLater(browser.listChildren('root'), throwsFormatException);
    },
  );
  test('empty listing from a missing parent is rejected', () async {
    final client = MockClient(
      (request) async => request.url.path == '/drive/v3/files/root'
          ? http.Response('not found', 404)
          : http.Response('{"files":[]}', 200),
    );
    final browser = DriveFolderBrowser(client: client, headers: () async => {});
    await expectLater(browser.listChildren('root'), throwsStateError);
  });
}

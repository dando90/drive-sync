import 'package:drivesync/drive/drive_folder_browser.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('lists all pages with authorization', () async {
    var calls = 0;
    final client = MockClient((request) async {
      expect(request.headers['Authorization'], 'Bearer test');
      calls++;
      if (calls == 1) {
        return http.Response('{"files":[{"id":"a","name":"Alpha"}],"nextPageToken":"next"}', 200);
      }
      expect(request.url.queryParameters['pageToken'], 'next');
      return http.Response('{"files":[{"id":"b","name":"Beta"}]}', 200);
    });
    final browser = DriveFolderBrowser(client: client, headers: () async => {'Authorization': 'Bearer test'});
    expect((await browser.listChildren('root')).map((f) => f.name), ['Alpha', 'Beta']);
  });

  test('does not return partial results after an API failure', () async {
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      return calls == 1
          ? http.Response('{"files":[{"id":"a","name":"Alpha"}],"nextPageToken":"next"}', 200)
          : http.Response('failure', 503);
    });
    final browser = DriveFolderBrowser(client: client, headers: () async => {});
    await expectLater(browser.listChildren('root'), throwsStateError);
  });
}

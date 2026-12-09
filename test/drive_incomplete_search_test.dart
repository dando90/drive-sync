import 'package:drivesync/drive/drive_folder_browser.dart';
import 'package:drivesync/drive/drive_inventory.dart';
import 'package:drivesync/drive/drive_lookup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  for (final flag in ['true', '"unexpected"', 'null']) {
    test('rejects incomplete or invalid search on a later page: $flag', () async {
      Future<void> check(Future<void> Function(http.Client) run) async {
        var calls = 0;
        final client = MockClient((request) async {
          if (request.url.path == '/drive/v3/files/root') {
            return http.Response(
              '{"id":"root","mimeType":"application/vnd.google-apps.folder","trashed":false}',
              200,
            );
          }
          expect(
            request.url.queryParameters['fields'],
            contains('incompleteSearch'),
          );
          return http.Response(
            ++calls == 1
                ? '{"files":[],"nextPageToken":"next"}'
                : '{"files":[],"incompleteSearch":$flag}',
            200,
          );
        });
        await expectLater(
          run(client),
          throwsA(anyOf(isA<StateError>(), isA<FormatException>())),
        );
        expect(calls, 2);
      }

      await check(
        (client) async => DriveInventory(
          client: client,
          headers: () async => {},
          networkPermitted: () => true,
        ).scan('root'),
      );
      await check(
        (client) async => DriveLookup(
          client: client,
          headers: () async => {},
          networkPermitted: () => true,
        ).findByName('root', 'file'),
      );
      await check(
        (client) async => DriveFolderBrowser(
          client: client,
          headers: () async => {},
        ).listChildren('root'),
      );
    });
  }
}

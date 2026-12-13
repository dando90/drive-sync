import 'package:drivesync/drive/drive_checksum_resolver.dart';
import 'package:drivesync/drive/drive_download_source_verifier.dart';
import 'package:drivesync/drive/drive_lookup.dart';
import 'package:drivesync/drive/drive_recovery_inspector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'new_file_upload_test.dart' show Remote, version;

void main() {
  test('rejects a name collision appearing during verification', () async {
    final remote = Remote()..uploaded = true;
    final client = MockClient((request) async {
      final forwarded = http.Request(request.method, request.url)
        ..headers.addAll(request.headers);
      final response = await http.Response.fromStream(
        await remote.client.send(forwarded),
      );
      if (request.url.path == '/drive/v3/files/file-id') {
        remote.collideAfterUpload = true;
      }
      return response;
    });
    Future<Map<String, String>> headers() async => {};
    final verifier = DriveDownloadSourceVerifier(
      inspector: DriveRecoveryInspector(
        lookup: DriveLookup(
          client: client,
          headers: headers,
          networkPermitted: () => true,
        ),
        checksum: DriveChecksumResolver(client: client, headers: headers),
        permitted: () => true,
      ),
      currentAccountId: () => 'account',
      permitted: () => true,
    );
    await expectLater(
      verifier.verify(
        accountId: 'account',
        root: 'parent',
        parentId: 'parent',
        path: 'file.txt',
        fileId: 'file-id',
        size: 3,
        version: version,
      ),
      throwsStateError,
    );
  });
  test('rejects a root folder removed while checking the file', () async {
    final remote = Remote()..uploaded = true;
    final client = MockClient((request) async {
      final forwarded = http.Request(request.method, request.url)
        ..headers.addAll(request.headers);
      final response = await http.Response.fromStream(
        await remote.client.send(forwarded),
      );
      if (request.url.path == '/drive/v3/files/file-id') {
        remote.removeParentAfterUpload = true;
      }
      return response;
    });
    Future<Map<String, String>> headers() async => {};
    final verifier = DriveDownloadSourceVerifier(
      inspector: DriveRecoveryInspector(
        lookup: DriveLookup(
          client: client,
          headers: headers,
          networkPermitted: () => true,
        ),
        checksum: DriveChecksumResolver(client: client, headers: headers),
        permitted: () => true,
      ),
      currentAccountId: () => 'account',
      permitted: () => true,
    );
    await expectLater(
      verifier.verify(
        accountId: 'account',
        root: 'parent',
        parentId: 'parent',
        path: 'file.txt',
        fileId: 'file-id',
        size: 3,
        version: version,
      ),
      throwsFormatException,
    );
  });
  test(
    'checks the account, parent, unique name and expected file version',
    () async {
      final remote = Remote()..uploaded = true;
      var account = 'account';
      Future<Map<String, String>> headers() async => {};
      final verifier = DriveDownloadSourceVerifier(
        inspector: DriveRecoveryInspector(
          lookup: DriveLookup(
            client: remote.client,
            headers: headers,
            networkPermitted: () => true,
          ),
          checksum: DriveChecksumResolver(
            client: remote.client,
            headers: headers,
          ),
          permitted: () => true,
        ),
        currentAccountId: () => account,
        permitted: () => true,
      );
      Future<void> check({String parent = 'parent'}) => verifier.verify(
        accountId: 'account',
        root: 'parent',
        parentId: parent,
        path: 'file.txt',
        fileId: 'file-id',
        size: 3,
        version: version,
      );
      await check();
      remote.removeParentAfterUpload = true;
      await expectLater(check(), throwsFormatException);
      remote.removeParentAfterUpload = false;
      await expectLater(check(parent: 'other'), throwsStateError);
      remote.collideAfterUpload = true;
      await expectLater(check(), throwsStateError);
      remote.collideAfterUpload = false;
      remote.checksum = 'f' * 64;
      await expectLater(check(), throwsStateError);
      remote.checksum = version.fingerprint;
      account = 'different';
      await expectLater(check(), throwsStateError);
    },
  );

  test(
    'rejects a changed account while Drive verification is in progress',
    () async {
      final remote = Remote()..uploaded = true;
      var account = 'account';
      final client = MockClient((request) async {
        account = 'different';
        final forwarded = http.Request(request.method, request.url)
          ..headers.addAll(request.headers);
        return http.Response.fromStream(await remote.client.send(forwarded));
      });
      Future<Map<String, String>> headers() async => {};
      final verifier = DriveDownloadSourceVerifier(
        inspector: DriveRecoveryInspector(
          lookup: DriveLookup(
            client: client,
            headers: headers,
            networkPermitted: () => true,
          ),
          checksum: DriveChecksumResolver(client: client, headers: headers),
          permitted: () => true,
        ),
        currentAccountId: () => account,
        permitted: () => true,
      );
      await expectLater(
        verifier.verify(
          accountId: 'account',
          root: 'parent',
          parentId: 'parent',
          path: 'file.txt',
          fileId: 'file-id',
          size: 3,
          version: version,
        ),
        throwsStateError,
      );
    },
  );
}

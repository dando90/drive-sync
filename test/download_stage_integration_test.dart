import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:drivesync/drive/drive_download.dart';
import 'package:drivesync/platform/private_download_stage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('prepares a private verified buffer without publishing it', () async {
    final directory = await Directory.systemTemp.createTemp(
      'drivesync-buffer-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final digest = sha256.convert(utf8.encode('abc')).toString();
    final identity = DownloadStageIdentity(
      pairId: 'p',
      accountId: 'a',
      remoteId: 'id',
      fingerprint: digest,
      size: 3,
      destinationRoot: 'root',
      destinationPath: 'file.txt',
    );
    var published = false;
    final buffer = PrivateDownloadStage(
      directory: directory,
      identity: identity,
      publish: (_) async => published = true,
    );
    await DriveDownload(
      client: MockClient((_) async => http.Response.bytes([97, 98, 99], 200)),
      headers: () async => {},
    ).downloadToBuffer(
      fileId: 'id',
      expectedSize: 3,
      sha256: digest,
      buffer: buffer,
      networkPermitted: () => true,
      verifyRemote: () async {},
    );
    expect(published, isFalse);
    expect(await buffer.withVerifiedFile((file) => file.readAsString()), 'abc');
    expect(await buffer.length(), 3);
    await buffer.withVerifiedFile((file) => file.writeAsString('bad'));
    await expectLater(buffer.withVerifiedFile((_) async {}), throwsStateError);
    expect(published, isFalse);
  });
  test(
    'recovers interrupted download after stage reopening and verifies before publish',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'drivesync-recovery-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final digest = sha256.convert(utf8.encode('abc')).toString();
      final identity = DownloadStageIdentity(
        pairId: 'p',
        accountId: 'a',
        remoteId: 'id',
        fingerprint: digest,
        size: 3,
        destinationRoot: 'root',
        destinationPath: 'file.txt',
      );
      var published = false;
      var checks = 0;
      Future<void> publish(File file) async {
        expect(await file.readAsString(), 'abc');
        published = true;
      }

      final first = PrivateDownloadStage(
        directory: directory,
        identity: identity,
        publish: publish,
      );
      await expectLater(
        DriveDownload(
          client: MockClient((_) async => http.Response.bytes([97, 98], 200)),
          headers: () async => {},
        ).download(
          fileId: 'id',
          expectedSize: 3,
          sha256: digest,
          stage: first,
          networkPermitted: () => true,
          verifyRemote: () async {
            checks++;
          },
        ),
        throwsStateError,
      );
      expect(await first.length(), 2);
      expect(published, isFalse);
      final second = PrivateDownloadStage(
        directory: directory,
        identity: identity,
        publish: publish,
      );
      final client = MockClient((request) async {
        expect(request.headers['range'], 'bytes=2-');
        return http.Response.bytes(
          [99],
          206,
          headers: {'content-range': 'bytes 2-2/3'},
        );
      });
      await DriveDownload(client: client, headers: () async => {}).download(
        fileId: 'id',
        expectedSize: 3,
        sha256: digest,
        stage: second,
        networkPermitted: () => true,
        verifyRemote: () async {
          checks++;
        },
      );
      expect(published, isTrue);
      expect(checks, 1);
      expect(await second.length(), 3);
    },
  );
}

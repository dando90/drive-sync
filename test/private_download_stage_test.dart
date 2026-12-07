import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drivesync/platform/private_download_stage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory directory;
  final bytes = Uint8List.fromList(utf8.encode('abc'));
  final digest = sha256.convert(bytes).toString();
  DownloadStageIdentity identity({String path = 'folder/a', String? hash}) =>
      DownloadStageIdentity(
        pairId: 'pair',
        accountId: 'account',
        remoteId: 'id',
        fingerprint: hash ?? digest,
        size: 3,
        destinationRoot: 'opaque-root',
        destinationPath: path,
      );
  setUp(
    () async =>
        directory = await Directory.systemTemp.createTemp('drivesync-stage-'),
  );
  tearDown(() async => directory.delete(recursive: true));

  test(
    'partial content survives reopening and is verified before publication',
    () async {
      final published = <List<int>>[];
      Future<void> publish(File file) async =>
          published.add(await file.readAsBytes());
      final first = PrivateDownloadStage(
        directory: directory,
        identity: identity(),
        publish: publish,
      );
      await first.append(Uint8List.fromList([97]));
      final reopened = PrivateDownloadStage(
        directory: directory,
        identity: identity(),
        publish: publish,
      );
      expect(await reopened.length(), 1);
      await reopened.append(Uint8List.fromList([98, 99]));
      await reopened.verifyAndCommit(length: 3, sha256: digest);
      expect(published.single, bytes);
      expect(await reopened.length(), 3);
      await reopened.discard();
      expect(await reopened.length(), 0);
    },
  );
  test(
    'rejects wrong contents without publishing or removing the stage',
    () async {
      var published = false;
      final stage = PrivateDownloadStage(
        directory: directory,
        identity: identity(),
        publish: (_) async {
          published = true;
        },
      );
      await stage.append(Uint8List.fromList([1, 2, 3]));
      await expectLater(
        stage.verifyAndCommit(length: 3, sha256: digest),
        throwsStateError,
      );
      expect(published, isFalse);
      expect(await stage.length(), 3);
    },
  );
  test('retains the verified stage if publication fails', () async {
    final stage = PrivateDownloadStage(
      directory: directory,
      identity: identity(),
      publish: (_) async => throw StateError('failed'),
    );
    await stage.append(bytes);
    await expectLater(
      stage.verifyAndCommit(length: 3, sha256: digest),
      throwsStateError,
    );
    expect(await stage.length(), 3);
  });
  test(
    'does not reuse a stage for another source version or destination',
    () async {
      final stage = PrivateDownloadStage(
        directory: directory,
        identity: identity(),
        publish: (_) async {},
      );
      await stage.append(bytes);
      final otherPath = PrivateDownloadStage(
        directory: directory,
        identity: identity(path: 'folder/b'),
        publish: (_) async {},
      );
      final otherVersion = PrivateDownloadStage(
        directory: directory,
        identity: identity(hash: 'f' * 64),
        publish: (_) async {},
      );
      expect(await otherPath.length(), 0);
      expect(await otherVersion.length(), 0);
      expect(
        () => PrivateDownloadStage(
          directory: directory,
          identity: identity(path: '../unsafe'),
          publish: (_) async {},
        ),
        throwsFormatException,
      );
    },
  );
  test('rejects an oversized append', () async {
    final stage = PrivateDownloadStage(
      directory: directory,
      identity: identity(),
      publish: (_) async {},
    );
    await expectLater(stage.append(Uint8List(4)), throwsStateError);
    expect(await stage.length(), 0);
  });
  test(
    'a buffer without an atomic publisher cannot commit to a destination',
    () async {
      final stage = PrivateDownloadStage(
        directory: directory,
        identity: identity(),
      );
      await stage.append(bytes);
      await stage.verifyComplete(length: 3, sha256: digest);
      await expectLater(
        stage.verifyAndCommit(length: 3, sha256: digest),
        throwsStateError,
      );
      expect(await stage.length(), 3);
    },
  );
  test('verifies and publishes an empty file', () async {
    final emptyHash = sha256.convert([]).toString();
    final emptyIdentity = DownloadStageIdentity(
      pairId: 'p',
      accountId: 'a',
      remoteId: 'id',
      fingerprint: emptyHash,
      size: 0,
      destinationRoot: 'root',
      destinationPath: 'empty',
    );
    var published = false;
    final stage = PrivateDownloadStage(
      directory: directory,
      identity: emptyIdentity,
      publish: (file) async {
        expect(await file.length(), 0);
        published = true;
      },
    );
    await stage.verifyAndCommit(length: 0, sha256: emptyHash);
    expect(published, isTrue);
  });
}

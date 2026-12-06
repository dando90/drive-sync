import 'dart:typed_data';

import 'package:drivesync/drive/drive_download.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class MemoryStage implements DownloadStage {
  MemoryStage(this.bytes);
  final List<int> bytes;
  bool committed = false;
  @override
  Future<int> length() async => bytes.length;
  @override
  Future<void> append(Uint8List data) async => bytes.addAll(data);
  @override
  Future<void> verifyAndCommit({
    required int length,
    required String sha256,
  }) async {
    if (bytes.length != length) throw StateError('bad size');
    committed = true;
  }
}

void main() {
  test(
    'does not send a request if network changes while obtaining headers',
    () async {
      final stage = MemoryStage([]);
      var allowed = true;
      var sent = false;
      final client = MockClient((_) async {
        sent = true;
        return http.Response.bytes([1], 200);
      });
      await expectLater(
        DriveDownload(
          client: client,
          headers: () async {
            allowed = false;
            return {};
          },
        ).download(
          fileId: 'id',
          expectedSize: 1,
          sha256: 'a' * 64,
          stage: stage,
          networkPermitted: () => allowed,
          verifyRemote: () async {},
        ),
        throwsStateError,
      );
      expect(sent, isFalse);
      expect(stage.bytes, isEmpty);
      expect(stage.committed, isFalse);
    },
  );

  test('discards the response if network changes while sending', () async {
    final stage = MemoryStage([]);
    var allowed = true;
    final client = MockClient((_) async {
      allowed = false;
      return http.Response.bytes([1], 200);
    });
    await expectLater(
      DriveDownload(client: client, headers: () async => {}).download(
        fileId: 'id',
        expectedSize: 1,
        sha256: 'a' * 64,
        stage: stage,
        networkPermitted: () => allowed,
        verifyRemote: () async {},
      ),
      throwsStateError,
    );
    expect(stage.bytes, isEmpty);
    expect(stage.committed, isFalse);
  });

  test(
    'resumes from validated server range and commits after complete stream',
    () async {
      final stage = MemoryStage([1, 2]);
      final client = MockClient((request) async {
        expect(request.headers['Range'], 'bytes=2-');
        return http.Response.bytes(
          [3, 4],
          206,
          headers: {'content-range': 'bytes 2-3/4'},
        );
      });
      await DriveDownload(client: client, headers: () async => {}).download(
        fileId: 'id',
        expectedSize: 4,
        sha256: 'a' * 64,
        stage: stage,
        networkPermitted: () => true,
        verifyRemote: () async {},
      );
      expect(stage.bytes, [1, 2, 3, 4]);
      expect(stage.committed, isTrue);
    },
  );
  test(
    'does not append or commit when server ignores a resume range',
    () async {
      final stage = MemoryStage([1, 2]);
      final client = MockClient(
        (request) async => http.Response.bytes([1, 2, 3, 4], 200),
      );
      await expectLater(
        DriveDownload(client: client, headers: () async => {}).download(
          fileId: 'id',
          expectedSize: 4,
          sha256: 'a' * 64,
          stage: stage,
          networkPermitted: () => true,
          verifyRemote: () async {},
        ),
        throwsStateError,
      );
      expect(stage.bytes, [1, 2]);
      expect(stage.committed, isFalse);
    },
  );
  test('does not commit a truncated download', () async {
    final stage = MemoryStage([]);
    final client = MockClient(
      (request) async => http.Response.bytes([1, 2], 200),
    );
    await expectLater(
      DriveDownload(client: client, headers: () async => {}).download(
        fileId: 'id',
        expectedSize: 4,
        sha256: 'a' * 64,
        stage: stage,
        networkPermitted: () => true,
        verifyRemote: () async {},
      ),
      throwsStateError,
    );
    expect(stage.committed, isFalse);
  });
  test(
    'does not commit a completed stage if the remote file changed',
    () async {
      final stage = MemoryStage([1, 2, 3, 4]);
      final client = MockClient(
        (_) async => throw StateError('unexpected network request'),
      );
      await expectLater(
        DriveDownload(client: client, headers: () async => {}).download(
          fileId: 'id',
          expectedSize: 4,
          sha256: 'a' * 64,
          stage: stage,
          networkPermitted: () => true,
          verifyRemote: () async => throw StateError('remote changed'),
        ),
        throwsStateError,
      );
      expect(stage.committed, isFalse);
    },
  );
  test(
    'does not commit when network is lost during remote verification',
    () async {
      final stage = MemoryStage([1, 2, 3, 4]);
      var allowed = true;
      final client = MockClient(
        (_) async => throw StateError('unexpected network request'),
      );
      await expectLater(
        DriveDownload(client: client, headers: () async => {}).download(
          fileId: 'id',
          expectedSize: 4,
          sha256: 'a' * 64,
          stage: stage,
          networkPermitted: () => allowed,
          verifyRemote: () async {
            allowed = false;
          },
        ),
        throwsStateError,
      );
      expect(stage.committed, isFalse);
    },
  );
}

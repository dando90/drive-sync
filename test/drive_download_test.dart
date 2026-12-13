import 'dart:async';
import 'dart:typed_data';

import 'package:drivesync/drive/drive_download.dart';
import 'package:drivesync/sync/network_gate.dart';
import 'package:drivesync/sync/policy_http_client.dart';
import 'package:drivesync/sync/sync_planner.dart';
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

class NetworkChangingStage extends MemoryStage {
  NetworkChangingStage(this.onWrite) : super([]);
  final void Function() onWrite;

  @override
  Future<void> append(Uint8List data) async {
    await super.append(data);
    onWrite();
  }
}

class AbortWaitingClient extends http.BaseClient {
  final started = Completer<void>();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    started.complete();
    await (request as http.Abortable).abortTrigger;
    throw http.RequestAbortedException(request.url);
  }
}

void main() {
  test('continues a valid short range response from its next byte', () async {
    final stage = MemoryStage([1]);
    final requests = <String?>[];
    final client = MockClient((request) async {
      requests.add(request.headers['range']);
      if (requests.length == 1) {
        return http.Response.bytes(
          [2],
          206,
          headers: {'content-range': 'bytes 1-1/4'},
        );
      }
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
    expect(requests, ['bytes=1-', 'bytes=2-']);
    expect(stage.bytes, [1, 2, 3, 4]);
    expect(stage.committed, isTrue);
  });

  test('rejects a response longer than its declared short range', () async {
    final stage = MemoryStage([1]);
    final client = MockClient(
      (_) async => http.Response.bytes(
        [2, 3],
        206,
        headers: {'content-range': 'bytes 1-1/4'},
      ),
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
    expect(stage.bytes, [1]);
    expect(stage.committed, isFalse);
  });
  test(
    'network loss while saving a block stops verification and keeps bytes',
    () async {
      var allowed = true;
      var verified = false;
      final stage = NetworkChangingStage(() => allowed = false);
      final client = MockClient((_) async => http.Response.bytes([1, 2], 200));
      final progress = <int>[];
      await expectLater(
        DriveDownload(client: client, headers: () async => {}).download(
          fileId: 'id',
          expectedSize: 2,
          sha256: 'a' * 64,
          stage: stage,
          networkPermitted: () => allowed,
          verifyRemote: () async {
            verified = true;
          },
          onProgress: (received, _) => progress.add(received),
        ),
        throwsStateError,
      );
      expect(stage.bytes, [1, 2]);
      expect(stage.committed, isFalse);
      expect(verified, isFalse);
      expect(progress, [0]);
    },
  );
  test(
    'policy client aborts an in-flight download on a forbidden network',
    () async {
      final events = StreamController<NetworkKind>(sync: true);
      final gate = NetworkGate(events.stream);
      final inner = AbortWaitingClient();
      final client = PolicyHttpClient(
        inner,
        gate,
        NetworkPolicy.wifiOnly,
        null,
      );
      final stage = MemoryStage([]);
      events.add(NetworkKind.wifi);
      try {
        final download = DriveDownload(client: client, headers: () async => {})
            .download(
              fileId: 'id',
              expectedSize: 1,
              sha256: 'a' * 64,
              stage: stage,
              networkPermitted: () => gate.allows(NetworkPolicy.wifiOnly, null),
              verifyRemote: () async {},
            );
        final assertion = expectLater(
          download,
          throwsA(isA<http.RequestAbortedException>()),
        );
        await inner.started.future.timeout(const Duration(seconds: 10));
        events.add(NetworkKind.mobile);
        await assertion.timeout(const Duration(seconds: 10));
        expect(stage.bytes, isEmpty);
        expect(stage.committed, isFalse);
      } finally {
        client.close();
        await gate.dispose();
        await events.close();
      }
    },
  );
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
      final progress = <(int, int)>[];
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
        onProgress: (received, total) => progress.add((received, total)),
      );
      expect(stage.bytes, [1, 2, 3, 4]);
      expect(stage.committed, isTrue);
      expect(progress, [(2, 4), (4, 4)]);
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

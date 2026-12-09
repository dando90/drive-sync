import 'dart:typed_data';

import 'package:drivesync/drive/resumable_upload.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class Source implements UploadSource {
  Source(this.data);
  final Uint8List data;
  @override
  int get length => data.length;
  @override
  Future<Uint8List> read(int offset, int length) async =>
      Uint8List.sublistView(data, offset, offset + length);
}

class Sessions implements UploadSessionStore {
  Uri? session;
  @override
  Future<Uri?> load(String key) async => session;
  @override
  Future<void> save(String key, Uri value) async {
    session = value;
  }

  @override
  Future<void> remove(String key) async {
    session = null;
  }
}

void main() {
  test(
    'retains the session if Drive reports success before the final chunk',
    () async {
      final sessions = Sessions();
      final progress = <int>[];
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        if (request.method == 'POST') {
          return http.Response(
            '',
            200,
            headers: {'location': 'https://www.googleapis.com/upload/session'},
          );
        }
        return http.Response('{"id":"file-id"}', 201);
      });
      final uploader = ResumableDriveUpload(
        client: client,
        headers: () async => {},
        sessions: sessions,
      );
      await expectLater(
        uploader.upload(
          key: 'key',
          name: 'file',
          parentId: 'root',
          newFileId: 'file-id',
          source: Source(Uint8List(ResumableDriveUpload.chunkSize + 1)),
          onProgress: (sent, _) => progress.add(sent),
        ),
        throwsStateError,
      );
      expect(requests, 2);
      expect(sessions.session, isNotNull);
      expect(progress, [0]);
    },
  );
  for (final scenario in ['start', 'resume', 'empty', 'chunk']) {
    test(
      'does not send $scenario request when network changes during authentication',
      () async {
        var allowed = true;
        var requests = 0;
        var headerCalls = 0;
        final sessions = Sessions();
        if (scenario == 'resume') {
          sessions.session = Uri.parse(
            'https://www.googleapis.com/upload/session',
          );
        }
        final client = MockClient((request) async {
          requests++;
          expect(request.method, 'POST');
          return http.Response(
            '',
            200,
            headers: {'location': 'https://www.googleapis.com/upload/session'},
          );
        });
        final uploader = ResumableDriveUpload(
          client: client,
          sessions: sessions,
          headers: () async {
            headerCalls++;
            if (headerCalls ==
                ((scenario == 'empty' || scenario == 'chunk') ? 2 : 1)) {
              allowed = false;
            }
            return {};
          },
        );
        await expectLater(
          uploader.upload(
            key: 'key',
            name: 'file',
            parentId: 'root',
            newFileId: 'file-id',
            source: Source(Uint8List(scenario == 'empty' ? 0 : 1)),
            networkPermitted: () => allowed,
          ),
          throwsStateError,
        );
        expect(requests, (scenario == 'empty' || scenario == 'chunk') ? 1 : 0);
        if (scenario != 'start') expect(sessions.session, isNotNull);
      },
    );
  }
  test('uploads a screenshot-sized file across two chunks', () async {
    final sessions = Sessions();
    final ranges = <String>[];
    final progress = <int>[];
    final client = MockClient((request) async {
      if (request.method == 'POST') {
        expect(request.body, contains('Screenshot_20261128-232026.png'));
        return http.Response(
          '',
          200,
          headers: {'location': 'https://www.googleapis.com/upload/session'},
        );
      }
      final range = request.headers['content-range']!;
      ranges.add(range);
      if (ranges.length == 1) {
        return http.Response('', 308, headers: {'range': 'bytes=0-262143'});
      }
      return http.Response('{"id":"file-id"}', 200);
    });
    final uploader = ResumableDriveUpload(
      client: client,
      headers: () async => {},
      sessions: sessions,
    );
    await uploader.upload(
      key: 'key',
      name: 'Screenshot_20261128-232026.png',
      parentId: 'root',
      newFileId: 'file-id',
      source: Source(Uint8List(278459)),
      onProgress: (sent, total) {
        expect(total, 278459);
        progress.add(sent);
      },
    );
    expect(ranges, ['bytes 0-262143/278459', 'bytes 262144-278458/278459']);
    expect(progress, [0, 262144, 278459]);
    expect(sessions.session, isNull);
  });
  test(
    'uploads an empty file with an empty PUT to its reserved session',
    () async {
      final sessions = Sessions();
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        if (calls == 1) {
          expect(request.headers['x-upload-content-length'], '0');
          return http.Response(
            '',
            200,
            headers: {'location': 'https://www.googleapis.com/upload/session'},
          );
        }
        expect(request.method, 'PUT');
        expect(request.headers['content-length'], '0');
        expect(request.headers.containsKey('content-range'), isFalse);
        expect(request.bodyBytes, isEmpty);
        return http.Response('{"id":"file-id"}', 201);
      });
      final uploader = ResumableDriveUpload(
        client: client,
        sessions: sessions,
        headers: () async => {},
      );
      expect(
        await uploader.upload(
          key: 'key',
          name: 'empty',
          parentId: 'root',
          newFileId: 'file-id',
          source: Source(Uint8List(0)),
        ),
        'file-id',
      );
      expect(calls, 2);
      expect(sessions.session, isNull);
    },
  );

  test('retains the empty upload session after a lost response', () async {
    final sessions = Sessions()
      ..session = Uri.parse('https://www.googleapis.com/upload/session');
    final uploader = ResumableDriveUpload(
      client: MockClient((_) async => throw StateError('connection lost')),
      sessions: sessions,
      headers: () async => {},
    );
    await expectLater(
      uploader.upload(
        key: 'key',
        name: 'empty',
        parentId: 'root',
        newFileId: 'file-id',
        source: Source(Uint8List(0)),
      ),
      throwsStateError,
    );
    expect(sessions.session, isNotNull);
  });
  test('restarts interrupted session at offset confirmed by Drive', () async {
    final sessions = Sessions()
      ..session = Uri.parse('https://www.googleapis.com/upload/session');
    final source = Source(Uint8List(300000));
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      if (calls == 1) {
        expect(request.headers['content-range'], 'bytes */300000');
        return http.Response('', 308, headers: {'range': 'bytes=0-262143'});
      }
      expect(request.headers['content-range'], 'bytes 262144-299999/300000');
      return http.Response('{"id":"file-id"}', 200);
    });
    final uploader = ResumableDriveUpload(
      client: client,
      sessions: sessions,
      headers: () async => {},
    );
    expect(
      await uploader.upload(
        key: 'key',
        name: 'x',
        parentId: 'root',
        newFileId: 'file-id',
        source: source,
      ),
      'file-id',
    );
    expect(sessions.session, isNull);
  });

  test(
    'creates using the reserved file ID to avoid duplicate retries',
    () async {
      final sessions = Sessions();
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        if (calls == 1) {
          expect(request.method, 'POST');
          expect(request.body, contains('"id":"reserved-id"'));
          return http.Response(
            '',
            200,
            headers: {'location': 'https://www.googleapis.com/upload/session'},
          );
        }
        expect(request.headers['content-range'], 'bytes 0-0/1');
        return http.Response('{"id":"reserved-id"}', 200);
      });
      final uploader = ResumableDriveUpload(
        client: client,
        sessions: sessions,
        headers: () async => {},
      );
      expect(
        await uploader.upload(
          key: 'key',
          name: 'x',
          parentId: 'root',
          newFileId: 'reserved-id',
          source: Source(Uint8List(1)),
        ),
        'reserved-id',
      );
      expect(calls, 2);
    },
  );
  test(
    'does not replace an existing Drive file without a version precondition',
    () async {
      final sessions = Sessions();
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        if (calls == 1) {
          expect(request.method, 'PATCH');
          expect(request.url.path, '/upload/drive/v3/files/file-id');
          expect(request.body, isNot(contains('parents')));
          return http.Response(
            '',
            200,
            headers: {'location': 'https://www.googleapis.com/upload/session'},
          );
        }
        expect(request.headers['content-range'], 'bytes 0-0/1');
        return http.Response('{"id":"file-id"}', 200);
      });
      final uploader = ResumableDriveUpload(
        client: client,
        sessions: sessions,
        headers: () async => {},
      );
      await expectLater(
        uploader.upload(
          key: 'key',
          name: 'x',
          parentId: 'root',
          existingFileId: 'file-id',
          source: Source(Uint8List(1)),
        ),
        throwsUnsupportedError,
      );
      expect(calls, 0);
    },
  );
  test(
    'stops before sending the next chunk when network policy changes',
    () async {
      final sessions = Sessions()
        ..session = Uri.parse('https://www.googleapis.com/upload/session');
      var allowed = true;
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        allowed = false;
        return http.Response('', 308);
      });
      final uploader = ResumableDriveUpload(
        client: client,
        sessions: sessions,
        headers: () async => {},
      );
      await expectLater(
        uploader.upload(
          key: 'key',
          name: 'x',
          parentId: 'root',
          newFileId: 'file-id',
          source: Source(Uint8List(1)),
          networkPermitted: () => allowed,
        ),
        throwsStateError,
      );
      expect(calls, 1);
      expect(sessions.session, isNotNull);
    },
  );
  test(
    'expired session is retained for reconciliation without creating duplicates',
    () async {
      final sessions = Sessions()
        ..session = Uri.parse('https://www.googleapis.com/upload/session');
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        return http.Response('', 404);
      });
      final uploader = ResumableDriveUpload(
        client: client,
        sessions: sessions,
        headers: () async => {},
      );
      await expectLater(
        uploader.upload(
          key: 'key',
          name: 'x',
          parentId: 'root',
          newFileId: 'file-id',
          source: Source(Uint8List(1)),
        ),
        throwsStateError,
      );
      expect(calls, 1);
      expect(sessions.session, isNotNull);
    },
  );
  test('rejects untrusted saved session before sending credentials', () async {
    final sessions = Sessions()
      ..session = Uri.parse('https://attacker.example/session');
    final client = MockClient((_) async => throw StateError('should not send'));
    final uploader = ResumableDriveUpload(
      client: client,
      sessions: sessions,
      headers: () async => {'Authorization': 'Bearer secret'},
    );
    await expectLater(
      uploader.upload(
        key: 'key',
        name: 'x',
        parentId: 'root',
        newFileId: 'file-id',
        source: Source(Uint8List(1)),
      ),
      throwsFormatException,
    );
  });
}

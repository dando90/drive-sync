import 'package:drivesync/drive/drive_checksum_resolver.dart';
import 'package:drivesync/drive/drive_inventory.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

DriveBinaryFile sample({String? hash}) => DriveBinaryFile(
  id: 'id',
  path: 'file',
  modifiedAt: DateTime.utc(2025),
  size: 3,
  sha256: hash,
);

void main() {
  test(
    'does not request file data if policy changes during authentication',
    () async {
      var allowed = true;
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        return http.Response('abc', 200);
      });
      final resolver = DriveChecksumResolver(
        client: client,
        headers: () async {
          allowed = false;
          return {};
        },
      );
      await expectLater(
        resolver.resolve(sample(), networkPermitted: () => allowed),
        throwsStateError,
      );
      expect(calls, 0);
    },
  );

  test(
    'does not request metadata if policy changes during authentication',
    () async {
      var allowed = true;
      var headerCalls = 0;
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        return http.Response('abc', 200);
      });
      final resolver = DriveChecksumResolver(
        client: client,
        headers: () async {
          if (++headerCalls == 2) allowed = false;
          return {};
        },
      );
      await expectLater(
        resolver.resolve(sample(), networkPermitted: () => allowed),
        throwsStateError,
      );
      expect(calls, 1);
    },
  );

  test(
    'does not accept metadata if policy changes before its response',
    () async {
      var allowed = true;
      var calls = 0;
      final client = MockClient((_) async {
        if (++calls == 1) return http.Response('abc', 200);
        allowed = false;
        return http.Response(
          '{"size":"3","modifiedTime":"2025-01-01T00:00:00Z"}',
          200,
        );
      });
      final resolver = DriveChecksumResolver(
        client: client,
        headers: () async => {},
      );
      await expectLater(
        resolver.resolve(sample(), networkPermitted: () => allowed),
        throwsStateError,
      );
      expect(calls, 2);
    },
  );

  test('uses a valid Drive checksum without downloading', () async {
    final client = MockClient(
      (_) async => throw StateError('unexpected request'),
    );
    final resolver = DriveChecksumResolver(
      client: client,
      headers: () async => {},
    );
    expect(
      await resolver.resolve(
        sample(hash: 'A' * 64),
        networkPermitted: () => true,
      ),
      'a' * 64,
    );
  });
  test('streams file and verifies metadata when checksum is missing', () async {
    final client = MockClient((request) async {
      if (request.url.queryParameters['alt'] == 'media') {
        return http.Response('abc', 200);
      }
      return http.Response(
        '{"size":"3","modifiedTime":"2025-01-01T00:00:00Z"}',
        200,
      );
    });
    final resolver = DriveChecksumResolver(
      client: client,
      headers: () async => {},
    );
    expect(
      await resolver.resolve(sample(), networkPermitted: () => true),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
  });
  test('rejects file modified during streaming', () async {
    final client = MockClient((request) async {
      if (request.url.queryParameters['alt'] == 'media') {
        return http.Response('abc', 200);
      }
      return http.Response(
        '{"size":"4","modifiedTime":"2025-01-01T00:00:00Z"}',
        200,
      );
    });
    final resolver = DriveChecksumResolver(
      client: client,
      headers: () async => {},
    );
    await expectLater(
      resolver.resolve(sample(), networkPermitted: () => true),
      throwsStateError,
    );
  });
  test('does not download when network policy denies it', () async {
    final client = MockClient(
      (_) async => throw StateError('unexpected request'),
    );
    final resolver = DriveChecksumResolver(
      client: client,
      headers: () async => {},
    );
    await expectLater(
      resolver.resolve(sample(), networkPermitted: () => false),
      throwsStateError,
    );
  });
}

import 'dart:async';
import 'dart:io';

import 'package:drivesync/sync/network_gate.dart';
import 'package:drivesync/sync/policy_http_client.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

class PendingClient extends http.BaseClient {
  int calls = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    calls++;
    final abortable = request as http.Abortable;
    await abortable.abortTrigger;
    throw http.RequestAbortedException(request.url);
  }
}

void main() {
  test('returns a 308 resumable-upload response to the caller', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      await request.drain<void>();
      request.response.statusCode = 308;
      request.response.headers.set('Range', 'bytes=0-262143');
      await request.response.close();
    });
    final events = StreamController<NetworkKind>(sync: true);
    final gate = NetworkGate(events.stream);
    final client = PolicyHttpClient(
      http.Client(),
      gate,
      NetworkPolicy.wifiOnly,
      null,
    );
    events.add(NetworkKind.wifi);
    final response = await client.put(
      Uri.http('127.0.0.1:${server.port}', '/'),
      body: List<int>.filled(262144, 1),
    );
    expect(response.statusCode, 308);
    expect(response.headers['range'], 'bytes=0-262143');
    client.close();
    await gate.dispose();
    await events.close();
    await server.close(force: true);
  });
  test(
    'aborts a response stream when the network becomes disallowed',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        request.response.bufferOutput = false;
        request.response.add(List.filled(65536, 65));
        await request.response.flush();
      });
      final events = StreamController<NetworkKind>(sync: true);
      final gate = NetworkGate(events.stream);
      final client = PolicyHttpClient(
        http.Client(),
        gate,
        NetworkPolicy.wifiOnly,
        null,
      );
      events.add(NetworkKind.wifi);
      final response = await client.send(
        http.Request('GET', Uri.http('127.0.0.1:${server.port}', '/')),
      );
      final iterator = StreamIterator(response.stream);
      expect(
        await iterator.moveNext().timeout(
          const Duration(seconds: 10),
          onTimeout: () => throw StateError('first chunk timeout'),
        ),
        isTrue,
      );
      final next = iterator.moveNext().timeout(
        const Duration(seconds: 10),
        onTimeout: () => throw StateError('abort timeout'),
      );
      events.add(NetworkKind.mobile);
      await expectLater(next, throwsA(isA<http.RequestAbortedException>()));
      await iterator.cancel();
      client.close();
      await gate.dispose();
      await events.close();
      await server.close(force: true);
    },
  );
  test(
    'IO client aborts an actual in-flight request after a network change',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final arrived = Completer<void>();
      server.listen((request) {
        arrived.complete();
      });
      final events = StreamController<NetworkKind>(sync: true);
      final gate = NetworkGate(events.stream);
      final client = PolicyHttpClient(
        http.Client(),
        gate,
        NetworkPolicy.wifiOnly,
        null,
      );
      events.add(NetworkKind.wifi);
      final result = client.get(Uri.http('127.0.0.1:${server.port}', '/'));
      final assertion = expectLater(
        result,
        throwsA(isA<http.RequestAbortedException>()),
      );
      await arrived.future.timeout(const Duration(seconds: 10));
      events.add(NetworkKind.mobile);
      await assertion.timeout(const Duration(seconds: 10));
      client.close();
      await gate.dispose();
      await events.close();
      await server.close(force: true);
    },
  );
  test('blocks a request on a disallowed network', () async {
    final events = StreamController<NetworkKind>(sync: true);
    final gate = NetworkGate(events.stream);
    final inner = PendingClient();
    final client = PolicyHttpClient(inner, gate, NetworkPolicy.wifiOnly, null);
    events.add(NetworkKind.mobile);
    await expectLater(client.get(Uri.https('example.com')), throwsStateError);
    expect(inner.calls, 0);
    client.close();
    await gate.dispose();
    await events.close();
  });

  test('aborts an active request when policy becomes disallowed', () async {
    final events = StreamController<NetworkKind>(sync: true);
    final gate = NetworkGate(events.stream);
    final inner = PendingClient();
    final client = PolicyHttpClient(inner, gate, NetworkPolicy.wifiOnly, null);
    events.add(NetworkKind.wifi);
    final result = client.get(Uri.https('example.com'));
    final assertion = expectLater(
      result,
      throwsA(isA<http.RequestAbortedException>()),
    );
    events.add(NetworkKind.mobile);
    await assertion;
    expect(inner.calls, 1);
    client.close();
    await gate.dispose();
    await events.close();
  });

  test('pair policy overrides the global setting', () async {
    final events = StreamController<NetworkKind>(sync: true);
    final gate = NetworkGate(events.stream);
    final inner = PendingClient();
    final client = PolicyHttpClient(
      inner,
      gate,
      NetworkPolicy.wifiOnly,
      NetworkPolicy.mobile,
    );
    events.add(NetworkKind.mobile);
    final result = client.get(Uri.https('example.com'));
    final assertion = expectLater(
      result,
      throwsA(isA<http.RequestAbortedException>()),
    );
    events.add(NetworkKind.roaming);
    await assertion;
    expect(inner.calls, 1);
    client.close();
    await gate.dispose();
    await events.close();
  });
}

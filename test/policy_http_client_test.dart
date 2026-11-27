import 'dart:async';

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

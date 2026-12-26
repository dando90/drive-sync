import 'dart:async';

import 'package:drivesync/platform/android_background_worker.dart';
import 'package:drivesync/sync/background_sync_runner.dart';
import 'package:drivesync/sync/network_gate.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('it.drivesync/test_background_worker');
  const codec = StandardMethodCodec();
  Future<Object?> invoke(String method, [Object? arguments]) {
    final response = Completer<ByteData?>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          channel.name,
          codec.encodeMethodCall(MethodCall(method, arguments)),
          response.complete,
        );
    return response.future.then((value) => codec.decodeEnvelope(value!));
  }

  test('announces readiness to the Android host', () async {
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          return null;
        });
    final worker = AndroidBackgroundWorker(
      channel: channel,
      run: (_, __, ___, ____) async => BackgroundRunStatus.completed,
    );
    worker.register();
    await worker.announceReady();
    expect(calls, ['ready']);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('runs one pair, denies overlap, and propagates stop', () async {
    final started = Completer<void>();
    AndroidBackgroundWorker(
      channel: channel,
      run: (id, stop, includeDownloads, includeDirectories) async {
        expect(id, 'pair');
        expect(includeDownloads, isFalse);
        expect(includeDirectories, isFalse);
        started.complete();
        await stop;
        return BackgroundRunStatus.interrupted;
      },
    ).register();
    final running = invoke('run', 'pair');
    await started.future;
    expect(await invoke('run', 'other'), 'busy');
    expect(await invoke('stop'), isNull);
    expect(await running, 'interrupted');
  });

  test('rejects invalid pair IDs and sanitizes unexpected failures', () async {
    AndroidBackgroundWorker(
      channel: channel,
      run: (_, __, ___, ____) async {
        throw StateError('sensitive provider error');
      },
    ).register();
    await expectLater(
      invoke('run', ''),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'invalid_pair'),
      ),
    );
    expect(await invoke('run', 'pair'), 'failed');
  });

  test(
    'download mode requires an explicit flag and rejects malformed requests',
    () async {
      final seen = <(bool, bool)>[];
      AndroidBackgroundWorker(
        channel: channel,
        run: (_, __, enabled, directories) async {
          seen.add((enabled, directories));
          return BackgroundRunStatus.completed;
        },
      ).register();
      expect(
        await invoke('run', {'pairId': 'pair', 'experimentalDownload': true}),
        'completed',
      );
      expect(
        await invoke('run', {'pairId': 'pair', 'experimentalDownload': false}),
        'completed',
      );
      expect(await invoke('run', 'pair'), 'completed');
      expect(
        await invoke('run', {
          'pairId': 'pair',
          'experimentalDownload': true,
          'experimentalEmptyDirectories': true,
        }),
        'completed',
      );
      await expectLater(
        invoke('run', {'pairId': 'pair', 'experimentalDownload': 'true'}),
        throwsA(isA<PlatformException>()),
      );
      await expectLater(
        invoke('run', {
          'pairId': 'pair',
          'experimentalDownload': true,
          'experimentalEmptyDirectories': 'true',
        }),
        throwsA(isA<PlatformException>()),
      );
      expect(seen, [
        (true, false),
        (false, false),
        (false, false),
        (true, true),
      ]);
    },
  );

  test(
    'network gate becomes ready even when the first state is unknown',
    () async {
      final events = StreamController<NetworkKind>(sync: true);
      final gate = NetworkGate(events.stream);
      var ready = false;
      gate.ready.then((_) => ready = true);
      events.add(NetworkKind.unknown);
      await gate.ready;
      expect(ready, isTrue);
      expect(gate.current, NetworkKind.unknown);
      await gate.dispose();
      await events.close();
    },
  );

  test(
    'worker waits through initial unknown until network is classified',
    () async {
      final events = StreamController<NetworkKind>(sync: true);
      final gate = NetworkGate(events.stream);
      var classified = false;
      final waiting = gate.waitUntilClassified().then((_) => classified = true);
      events.add(NetworkKind.unknown);
      await Future<void>.delayed(Duration.zero);
      expect(classified, isFalse);
      events.add(NetworkKind.wifi);
      await waiting;
      expect(gate.current, NetworkKind.wifi);
      await gate.dispose();
      await events.close();
    },
  );
}

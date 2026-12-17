import 'package:drivesync/platform/android_foreground_guard.dart';
import 'package:drivesync/platform/android_experimental_journal_append.dart';
import 'package:drivesync/platform/android_experimental_journal_create.dart';
import 'package:drivesync/sync/run_guard.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'a borrowed Android capability expires when the loan is released',
    () async {
      const channel = MethodChannel('test/guard-borrowed');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'acquire' ? 'token' : true,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final owner = (await AndroidForegroundGuard(
        channel: channel,
      ).tryAcquire('pair'))!;
      final scope = ScopedRunGuard(pairId: 'pair', owner: owner);
      final borrowed = (await scope.tryAcquire('pair'))!;
      expect(requireAndroidRunLease(borrowed), same(owner));
      await borrowed.release();
      expect(() => requireAndroidRunLease(borrowed), throwsStateError);
      await scope.close();
      expect(await scope.tryAcquire('pair'), isNull);
      await owner.release();
    },
  );
  test('experimental block loop stops after the permission changes', () async {
    const guardChannel = MethodChannel('test/guard-block-loop');
    const appendChannel = MethodChannel('test/append-block-loop');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() {
      messenger.setMockMethodCallHandler(guardChannel, null);
      messenger.setMockMethodCallHandler(appendChannel, null);
    });
    messenger.setMockMethodCallHandler(
      guardChannel,
      (call) async => call.method == 'acquire' ? 'token' : true,
    );
    var allowed = true;
    final offsets = <int>[];
    messenger.setMockMethodCallHandler(appendChannel, (call) async {
      offsets.add(call.arguments['offset'] as int);
      allowed = false;
      return 262144;
    });
    final lease = (await AndroidForegroundGuard(
      channel: guardChannel,
      experimentalAppend: AndroidExperimentalJournalAppend(
        channel: appendChannel,
      ),
    ).tryAcquire('pair'))!;
    await expectLater(
      lease.appendAllExperimental(
        path: 'file',
        operationId: 'a' * 32,
        offset: 0,
        expectedSize: 300000,
        permitted: () => allowed,
      ),
      throwsStateError,
    );
    expect(offsets, [0]);
    await lease.release();
  });

  test('experimental block loop advances and verifies an empty file', () async {
    const guardChannel = MethodChannel('test/guard-loop-success');
    const appendChannel = MethodChannel('test/append-loop-success');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() {
      messenger.setMockMethodCallHandler(guardChannel, null);
      messenger.setMockMethodCallHandler(appendChannel, null);
    });
    messenger.setMockMethodCallHandler(
      guardChannel,
      (call) async => call.method == 'acquire' ? 'token' : true,
    );
    final offsets = <int>[];
    messenger.setMockMethodCallHandler(appendChannel, (call) async {
      final offset = call.arguments['offset'] as int;
      final size = call.arguments['expectedSize'] as int;
      offsets.add(offset);
      return (offset + 262144).clamp(0, size);
    });
    final lease = (await AndroidForegroundGuard(
      channel: guardChannel,
      experimentalAppend: AndroidExperimentalJournalAppend(
        channel: appendChannel,
      ),
    ).tryAcquire('pair'))!;
    await lease.appendAllExperimental(
      path: 'file',
      operationId: 'a' * 32,
      offset: 0,
      expectedSize: 300000,
      permitted: () => true,
    );
    await lease.appendAllExperimental(
      path: 'empty',
      operationId: 'b' * 32,
      offset: 0,
      expectedSize: 0,
      permitted: () => true,
    );
    expect(offsets, [0, 262144, 0]);
    await lease.release();
  });
  test('only one foreground operation holds the process guard', () async {
    const channel = MethodChannel('test/guard');
    String? owner;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'acquire') {
            if (owner != null) return null;
            return owner = 'token';
          }
          if (call.method == 'release' && call.arguments['token'] == owner) {
            owner = null;
            return true;
          }
          return false;
        });
    final guard = AndroidForegroundGuard(channel: channel);
    final lease = await guard.tryAcquire('a');
    expect(lease, isNotNull);
    expect(await guard.tryAcquire('b'), isNull);
    await lease!.release();
    await lease.release();
    expect(await guard.tryAcquire('b'), isNotNull);
  });

  test(
    'experimental append uses the held lease and rejects use after release',
    () async {
      const guardChannel = MethodChannel('test/guard-append');
      const appendChannel = MethodChannel('test/pinned-append');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() {
        messenger.setMockMethodCallHandler(guardChannel, null);
        messenger.setMockMethodCallHandler(appendChannel, null);
      });
      messenger.setMockMethodCallHandler(
        guardChannel,
        (call) async => call.method == 'acquire' ? 'opaque-test-token' : true,
      );
      messenger.setMockMethodCallHandler(appendChannel, (call) async {
        expect(call.arguments['token'], 'opaque-test-token');
        expect(call.arguments['pairId'], 'pair');
        expect(call.arguments['operationId'], 'a' * 32);
        return 3;
      });
      final guard = AndroidForegroundGuard(
        channel: guardChannel,
        experimentalAppend: AndroidExperimentalJournalAppend(
          channel: appendChannel,
        ),
      );
      final lease = (await guard.tryAcquire('pair'))!;
      expect(
        await lease.appendExperimental(
          path: 'file',
          operationId: 'a' * 32,
          offset: 0,
          expectedSize: 3,
        ),
        3,
      );
      await lease.release();
      expect(
        () => lease.appendExperimental(
          path: 'file',
          operationId: 'a' * 32,
          offset: 0,
          expectedSize: 3,
        ),
        throwsStateError,
      );
    },
  );

  test(
    'experimental creation binds the pair and rejects a released lease',
    () async {
      const guardChannel = MethodChannel('test/guard-create');
      const createChannel = MethodChannel('test/pinned-create');
      const root =
          'content://com.android.externalstorage.documents/tree/primary%3Atest';
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var creationCalls = 0;
      addTearDown(() {
        messenger.setMockMethodCallHandler(guardChannel, null);
        messenger.setMockMethodCallHandler(createChannel, null);
      });
      messenger.setMockMethodCallHandler(
        guardChannel,
        (call) async => call.method == 'acquire' ? 'opaque-test-token' : true,
      );
      messenger.setMockMethodCallHandler(createChannel, (call) async {
        creationCalls++;
        expect(call.arguments['token'], 'opaque-test-token');
        expect(call.arguments['pairId'], 'pair');
        return {
          'uri':
              'content://com.android.externalstorage.documents/document/test',
          'rootUri': root,
          'path': 'file',
          'type': 'file',
          'size': 0,
          'sha256':
              'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
          'modifiedMillis': 1,
        };
      });
      final lease = (await AndroidForegroundGuard(
        channel: guardChannel,
        experimentalCreate: AndroidExperimentalJournalCreate(
          channel: createChannel,
        ),
      ).tryAcquire('pair'))!;
      await lease.createExperimental(
        path: 'file',
        operationId: 'a' * 32,
        expectedRoot: root,
        expectedSize: 1,
      );
      await lease.release();
      expect(
        () => lease.createExperimental(
          path: 'file',
          operationId: 'a' * 32,
          expectedRoot: root,
          expectedSize: 1,
        ),
        throwsStateError,
      );
      expect(creationCalls, 1);
    },
  );
}

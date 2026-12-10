import 'package:drivesync/platform/android_recovery_inspector.dart';
import 'package:drivesync/platform/android_tree_scanner.dart';
import 'package:drivesync/sync/recover_published_download.dart';
import 'package:drivesync/sync/sync_planner.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/recovery-inspector');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const root = 'content://provider/tree/root';
  const document = 'content://provider/tree/root/document/file';
  final record = PublishedDownload(
    pairId: 'pair',
    path: 'folder/file',
    accountId: 'account',
    localRoot: root,
    localId: document,
    remoteRoot: 'root',
    remoteParent: 'parent',
    remoteId: 'remote',
    size: 3,
    remoteVersion: FileVersion(
      fingerprint: 'a' * 64,
      modifiedAt: DateTime.utc(2025),
    ),
  );
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('inspects the recorded local path and identity', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'inspectRelativeFile');
      expect(call.arguments['treeUri'], root);
      expect(call.arguments['name'], 'folder/file');
      return [
        {
          'path': 'folder/file',
          'uri': document,
          'size': 3,
          'sha256': 'a' * 64,
          'modifiedMillis': 1700000000000,
        },
      ];
    });
    final actual = await AndroidRecoveryInspector(
      AndroidTreeScanner(channel: channel),
    ).inspect(record);
    expect(actual.id, document);
    expect(actual.size, 3);
    expect(actual.version.fingerprint, 'a' * 64);
  });

  test('rejects absence, changed identity and permission errors', () async {
    final inspector = AndroidRecoveryInspector(
      AndroidTreeScanner(channel: channel),
    );
    for (final response in <List<Object?>>[
      [],
      [
        {
          'path': 'folder/file',
          'uri': 'content://provider/tree/root/document/other',
          'size': 3,
          'sha256': 'a' * 64,
          'modifiedMillis': 1700000000000,
        },
      ],
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => response);
      await expectLater(inspector.inspect(record), throwsStateError);
    }
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw PlatformException(code: 'permission'),
    );
    await expectLater(
      inspector.inspect(record),
      throwsA(isA<PlatformException>()),
    );
  });
}

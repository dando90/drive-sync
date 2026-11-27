import 'package:drivesync/platform/android_tree_scanner.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/tree');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('decodes native metadata and digest', () async {
    messenger.setMockMethodCallHandler(
        channel,
        (call) async => [
              {
                'path': 'folder/a',
                'sha256': 'a' * 64,
                'modifiedMillis': 1700000000000
              },
            ]);
    final result =
        await AndroidTreeScanner(channel: channel).scan('content://tree/id');
    expect(result.single.path, 'folder/a');
    expect(result.single.version.fingerprint, 'a' * 64);
  });

  test('does not accept missing or duplicate metadata', () async {
    messenger.setMockMethodCallHandler(
        channel,
        (call) async => [
              {'path': 'a', 'sha256': 'bad', 'modifiedMillis': 0},
            ]);
    await expectLater(
        AndroidTreeScanner(channel: channel).scan('content://tree/id'),
        throwsFormatException);
  });
}

import 'package:drivesync/drive/drive_checksum_resolver.dart';
import 'package:drivesync/drive/drive_lookup.dart';
import 'package:drivesync/drive/drive_recovery_inspector.dart';
import 'package:drivesync/platform/android_recovery_inspector.dart';
import 'package:drivesync/platform/android_tree_scanner.dart';
import 'package:drivesync/sync/recover_published_download.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'new_file_upload_test.dart' show Remote, digest, version;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/recovery-inspect');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  PublishedDownload record({String remoteParent = 'parent'}) =>
      PublishedDownload(
        pairId: 'pair',
        path: 'file.txt',
        accountId: 'account',
        localRoot: 'content://provider/tree/root',
        localId: 'content://provider/document/file',
        remoteRoot: 'parent',
        remoteParent: remoteParent,
        remoteId: 'file-id',
        size: 3,
        remoteVersion: version,
      );

  test(
    'Drive recovery checks the name, parent, identity and checksum',
    () async {
      final remote = Remote()..uploaded = true;
      Future<Map<String, String>> headers() async => {};
      final inspector = DriveRecoveryInspector(
        lookup: DriveLookup(
          client: remote.client,
          headers: headers,
          networkPermitted: () => true,
        ),
        checksum: DriveChecksumResolver(
          client: remote.client,
          headers: headers,
        ),
        permitted: () => true,
      );
      final entry = await inspector.inspect(record());
      expect(entry.id, 'file-id');
      expect(entry.version.fingerprint, digest);
      await expectLater(
        inspector.inspect(record(remoteParent: 'other')),
        throwsStateError,
      );
      remote.collideAfterUpload = true;
      await expectLater(inspector.inspect(record()), throwsStateError);
    },
  );

  test(
    'Android recovery re-scans the exact path and propagates lost access',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'inspectRelativeFile');
        expect(call.arguments['name'], 'file.txt');
        return [
          {
            'path': 'file.txt',
            'uri': 'content://provider/document/file',
            'size': 3,
            'sha256': digest,
            'modifiedMillis': 1735689600000,
          },
        ];
      });
      final inspector = AndroidRecoveryInspector(
        AndroidTreeScanner(channel: channel),
      );
      expect(
        (await inspector.inspect(record())).id,
        'content://provider/document/file',
      );
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => throw PlatformException(code: 'local_access_lost'),
      );
      await expectLater(
        inspector.inspect(record()),
        throwsA(isA<PlatformException>()),
      );
    },
  );
}

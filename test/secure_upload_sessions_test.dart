import 'package:drivesync/drive/secure_upload_sessions.dart';
import 'package:flutter_test/flutter_test.dart';

class MemoryVault implements SecretVault {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

void main() {
  test('persists and deletes sessions under a hashed identity', () async {
    final vault = MemoryVault();
    final store = SecureUploadSessions(vault: vault);
    final uri = Uri.parse(
      'https://www.googleapis.com/upload/session?upload_id=secret',
    );
    const identity = 'account:source-fingerprint:destination';
    await store.save(identity, uri);
    expect(vault.values.keys.single, isNot(contains(identity)));
    expect(await store.load(identity), uri);
    expect(await store.load('different'), isNull);
    await store.remove(identity);
    expect(await store.load(identity), isNull);
  });
  test('rejects malformed stored session', () async {
    final vault = MemoryVault();
    final store = SecureUploadSessions(vault: vault);
    await store.save('id', Uri.parse('https://www.googleapis.com/path'));
    vault.values[vault.values.keys.single] = 'not a URI';
    await expectLater(store.load('id'), throwsFormatException);
  });
}

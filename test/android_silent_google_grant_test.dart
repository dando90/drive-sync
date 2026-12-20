import 'dart:async';
import 'dart:convert';

import 'package:drivesync/drive/background_google_authorization.dart';
import 'package:drivesync/platform/android_silent_google_grant.dart';
import 'package:drivesync/platform/google_account_directory.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'new_file_upload_test.dart' show MemoryVault;

class DelayedVault extends MemoryVault {
  final entered = Completer<void>();
  final resume = Completer<void>();
  @override
  Future<String?> read(String key) async {
    entered.complete();
    await resume.future;
    return super.read(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/silent-google');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'account lookup is bound to the stable ID and stored in the vault',
    () async {
      final vault = MemoryVault();
      final directory = GoogleAccountDirectory(vault);
      await directory.remember('account-id', 'user@example.com');
      expect(await directory.find('account-id'), 'user@example.com');
      expect(await directory.find('other-id'), isNull);
      expect(vault.values.keys.single, isNot(contains('account-id')));
      await expectLater(
        directory.remember('account-id', 'a\nb@example.com'),
        throwsFormatException,
      );
    },
  );

  test(
    'silent grant is unavailable without an account or when consent is needed',
    () async {
      final directory = GoogleAccountDirectory(MemoryVault());
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        return null;
      });
      final source = AndroidSilentGoogleGrantSource(
        directory: directory,
        channel: channel,
      );
      expect(
        await source.tryAcquire('account-id', permitted: () => true),
        isNull,
      );
      expect(calls, 0);
      await directory.remember('account-id', 'user@example.com');
      expect(
        await source.tryAcquire('account-id', permitted: () => true),
        isNull,
      );
      expect(calls, 1);
    },
  );

  test(
    'native token cannot be used until its Google subject matches',
    () async {
      final directory = GoogleAccountDirectory(MemoryVault());
      await directory.remember('account-id', 'user@example.com');
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'acquire');
        expect(call.arguments['email'], 'user@example.com');
        return 'test-token';
      });
      var subject = 'wrong-id';
      final auth = BackgroundGoogleAuthorization(
        source: AndroidSilentGoogleGrantSource(
          directory: directory,
          channel: channel,
        ),
        networkPermitted: () => true,
        client: MockClient(
          (request) async => request.url.host == 'accounts.google.com'
              ? http.Response(
                  jsonEncode({
                    'issuer': 'https://accounts.google.com',
                    'userinfo_endpoint':
                        'https://openidconnect.googleapis.com/v1/userinfo',
                  }),
                  200,
                )
              : http.Response(jsonEncode({'sub': subject}), 200),
        ),
      );
      expect(
        await auth.tryAcquire('account-id', permitted: () => true),
        isNull,
      );
      subject = 'account-id';
      final lease = await auth.tryAcquire('account-id', permitted: () => true);
      expect(lease, isNotNull);
      expect(await lease!.headers(), {'Authorization': 'Bearer test-token'});
      await lease.close();
      expect(lease.valid, isFalse);
    },
  );

  test('native errors fail closed without exposing details', () async {
    final directory = GoogleAccountDirectory(MemoryVault());
    await directory.remember('account-id', 'user@example.com');
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw PlatformException(code: 'unavailable'),
    );
    final source = AndroidSilentGoogleGrantSource(
      directory: directory,
      channel: channel,
    );
    expect(
      await source.tryAcquire('account-id', permitted: () => true),
      isNull,
    );
  });

  test(
    'network denial during account lookup prevents the native request',
    () async {
      final vault = DelayedVault();
      final directory = GoogleAccountDirectory(vault);
      await directory.remember('account-id', 'user@example.com');
      var allowed = true;
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (_) async {
        calls++;
        return 'test-token';
      });
      final source = AndroidSilentGoogleGrantSource(
        directory: directory,
        channel: channel,
      );
      final pending = source.tryAcquire('account-id', permitted: () => allowed);
      await vault.entered.future;
      allowed = false;
      vault.resume.complete();
      expect(await pending, isNull);
      expect(calls, 0);
    },
  );

  test(
    'a rejected token is cleared once and the local grant is invalidated',
    () async {
      final directory = GoogleAccountDirectory(MemoryVault());
      await directory.remember('account-id', 'user@example.com');
      var clears = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'acquire') return 'test-token';
        expect(call.method, 'clear');
        expect(call.arguments['token'], 'test-token');
        clears++;
        throw PlatformException(code: 'unavailable');
      });
      final grant = (await AndroidSilentGoogleGrantSource(
        directory: directory,
        channel: channel,
      ).tryAcquire('account-id', permitted: () => true))!;
      await grant.invalidate();
      await grant.invalidate();
      expect(clears, 1);
      expect(grant.valid, isFalse);
      expect(await grant.accessToken(), isNull);
    },
  );
}

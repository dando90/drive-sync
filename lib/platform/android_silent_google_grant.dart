import 'package:flutter/services.dart';

import '../drive/background_google_authorization.dart';
import 'google_account_directory.dart';

/// No account picker or consent UI: missing grants return null. The returned
/// token is untrusted until BackgroundGoogleAuthorization verifies its subject.
class AndroidSilentGoogleGrantSource implements SilentGoogleGrantSource {
  AndroidSilentGoogleGrantSource({
    required this.directory,
    MethodChannel? channel,
  }) : _channel = channel ?? const MethodChannel('it.drivesync/silent_google');

  final GoogleAccountDirectory directory;
  final MethodChannel _channel;

  @override
  Future<SilentGoogleGrant?> tryAcquire(
    String expectedAccountId, {
    required bool Function() permitted,
  }) async {
    try {
      if (!permitted()) return null;
      final email = await directory.find(expectedAccountId);
      if (email == null || !permitted()) return null;
      final token = await _channel.invokeMethod<String>('acquire', {
        'email': email,
      });
      if (token == null || token.isEmpty || !permitted()) return null;
      return _AndroidSilentGrant(token, _channel);
    } catch (_) {
      return null;
    }
  }
}

class _AndroidSilentGrant implements SilentGoogleGrant {
  _AndroidSilentGrant(this._token, this._channel);
  String? _token;
  final MethodChannel _channel;
  @override
  bool get valid => _token != null;
  @override
  Future<String?> accessToken() async => _token;
  @override
  Future<void> invalidate() async {
    final token = _token;
    _token = null;
    if (token == null) return;
    try {
      await _channel.invokeMethod<void>('clear', {'token': token});
    } catch (_) {
      // The local lease remains invalid if Play Services cannot clear cache.
    }
  }

  @override
  Future<void> close() async => _token = null;
}

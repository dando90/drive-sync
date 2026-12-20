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
  Future<SilentGoogleGrant?> tryAcquire(String expectedAccountId) async {
    try {
      final email = await directory.find(expectedAccountId);
      if (email == null) return null;
      final token = await _channel.invokeMethod<String>('acquire', {
        'email': email,
      });
      if (token == null || token.isEmpty) return null;
      return _AndroidSilentGrant(token);
    } catch (_) {
      return null;
    }
  }
}

class _AndroidSilentGrant implements SilentGoogleGrant {
  _AndroidSilentGrant(this._token);
  String? _token;
  @override
  bool get valid => _token != null;
  @override
  Future<String?> accessToken() async => _token;
  @override
  Future<void> close() async => _token = null;
}

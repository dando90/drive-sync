import 'dart:convert';

import 'package:http/http.dart' as http;

import '../ports/drive_auth.dart';
import '../sync/background_sync_runner.dart';

/// A platform implementation must never start account selection or consent UI.
/// It must request the Drive and OpenID scopes and return null if user action
/// is required. The token exists only in memory and must not be logged.
abstract interface class SilentGoogleGrant {
  bool get valid;
  Future<String?> accessToken();
  Future<void> close();
}

abstract interface class SilentGoogleGrantSource {
  Future<SilentGoogleGrant?> tryAcquire(String expectedAccountId);
}

abstract interface class BackgroundDriveAccountLease
    implements BackgroundAccountLease {
  Future<Map<String, String>> headers();
}

/// Adapts the verified lease to existing Drive transfers without enabling an
/// interactive sign-in or allowing the transfer to revoke the shared account.
class BackgroundDriveAuth implements DriveAuth {
  BackgroundDriveAuth(this.lease);
  final BackgroundDriveAccountLease lease;

  @override
  String? get accountId => lease.valid ? lease.accountId : null;

  @override
  Future<Map<String, String>> headers() => lease.headers();

  @override
  Future<String> signIn({required String webClientId}) async =>
      throw UnsupportedError(
        'Accesso interattivo non disponibile in background',
      );

  @override
  Future<void> signOut() async =>
      throw UnsupportedError('Disconnessione non disponibile in background');
}

/// Verifies the subject of a non-interactively acquired token before use.
/// The supplied client must enforce the network policy and cancel requests on
/// changes; this class does not itself cancel an in-flight HTTP request.
class BackgroundGoogleAuthorization implements BackgroundAuthorization {
  BackgroundGoogleAuthorization({
    required this.source,
    required this.client,
    required this.networkPermitted,
  });
  final SilentGoogleGrantSource source;
  final http.Client client;
  final bool Function() networkPermitted;

  static final _discovery = Uri.https(
    'accounts.google.com',
    '/.well-known/openid-configuration',
  );

  Future<Map<String, dynamic>> _getJson(Uri uri, {String? bearer}) async {
    if (!networkPermitted()) throw StateError('Rete non consentita');
    final request = http.Request('GET', uri)..followRedirects = false;
    if (bearer != null) request.headers['Authorization'] = 'Bearer $bearer';
    final response = await client.send(request);
    if (!networkPermitted() || response.statusCode != 200) {
      await response.stream.listen(null).cancel();
      throw StateError('Verifica account non disponibile');
    }
    final bytes = <int>[];
    await for (final chunk in response.stream) {
      if (!networkPermitted() || bytes.length + chunk.length > 65536) {
        throw StateError('Verifica account non disponibile');
      }
      bytes.addAll(chunk);
    }
    if (!networkPermitted()) throw StateError('Rete non consentita');
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Risposta identità non valida');
    }
    return decoded;
  }

  @override
  Future<BackgroundDriveAccountLease?> tryAcquire(
    String expectedAccountId,
  ) async {
    if (expectedAccountId.isEmpty || !networkPermitted()) return null;
    SilentGoogleGrant? grant;
    var retained = false;
    try {
      grant = await source.tryAcquire(expectedAccountId);
      if (grant == null || !grant.valid || !networkPermitted()) return null;
      final token = await grant.accessToken();
      if (token == null ||
          !RegExp(r'^[A-Za-z0-9._~+/-]+=*$').hasMatch(token) ||
          !grant.valid ||
          !networkPermitted()) {
        return null;
      }
      final discovery = await _getJson(_discovery);
      final endpoint = Uri.tryParse(
        discovery['userinfo_endpoint'] is String
            ? discovery['userinfo_endpoint'] as String
            : '',
      );
      if (discovery['issuer'] != 'https://accounts.google.com' ||
          endpoint == null ||
          endpoint.scheme != 'https' ||
          endpoint.host != 'openidconnect.googleapis.com' ||
          endpoint.path != '/v1/userinfo' ||
          endpoint.hasPort ||
          endpoint.hasQuery ||
          endpoint.hasFragment ||
          endpoint.userInfo.isNotEmpty) {
        return null;
      }
      final user = await _getJson(endpoint, bearer: token);
      if (user['sub'] != expectedAccountId ||
          !grant.valid ||
          !networkPermitted()) {
        return null;
      }
      retained = true;
      return _GoogleAccountLease(expectedAccountId, grant, token);
    } catch (_) {
      return null;
    } finally {
      if (!retained) await grant?.close();
    }
  }
}

class _GoogleAccountLease implements BackgroundDriveAccountLease {
  _GoogleAccountLease(this.accountId, this._grant, this._token);
  @override
  final String accountId;
  final SilentGoogleGrant _grant;
  String? _token;
  @override
  bool get valid => _token != null && _grant.valid;

  @override
  Future<Map<String, String>> headers() async {
    final token = _token;
    if (token == null || !_grant.valid) {
      throw StateError('Autorizzazione scaduta');
    }
    return {'Authorization': 'Bearer $token'};
  }

  @override
  Future<void> close() async {
    if (_token == null) return;
    _token = null;
    await _grant.close();
  }
}

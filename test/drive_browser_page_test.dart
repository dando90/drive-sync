import 'dart:async';

import 'package:drivesync/drive/drive_browser_page.dart';
import 'package:drivesync/ports/drive_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class BrowserAuth implements DriveAuth {
  @override
  String? accountId = 'account';
  String nextAccount = 'other';
  @override
  Future<String> signIn({required String webClientId}) async {
    accountId ??= nextAccount;
    return 'user@example.com';
  }

  @override
  Future<Map<String, String>> headers() async => {};
  @override
  Future<void> signOut() async => accountId = null;
}

void main() {
  setUp(
    () => SharedPreferences.setMockInitialValues({
      'google_web_client_id': '123-client.apps.googleusercontent.com',
    }),
  );

  testWidgets('a failed listing cannot be selected as a verified folder', (
    tester,
  ) async {
    final auth = BrowserAuth();
    final client = MockClient((_) async => http.Response('error', 503));
    await tester.pumpWidget(
      MaterialApp(
        home: DriveBrowserPage(auth: auth, client: client),
      ),
    );
    await tester.tap(find.text('Accedi con Google'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Seleziona questa cartella'),
          )
          .onPressed,
      isNull,
    );
    expect(
      find.textContaining('Lettura cartelle non riuscita'),
      findsOneWidget,
    );
  });

  testWidgets('listing errors do not reveal technical request details', (
    tester,
  ) async {
    final auth = BrowserAuth();
    final client = MockClient(
      (_) async => throw StateError('private-session-token'),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: DriveBrowserPage(auth: auth, client: client),
      ),
    );
    await tester.tap(find.text('Accedi con Google'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Lettura cartelle non riuscita'),
      findsOneWidget,
    );
    expect(find.textContaining('private-session-token'), findsNothing);
  });

  testWidgets('account change during listing blocks selection', (tester) async {
    final auth = BrowserAuth();
    final response = Completer<http.Response>();
    final client = MockClient(
      (request) => request.url.path == '/drive/v3/files/root'
          ? Future.value(
              http.Response(
                '{"id":"root","mimeType":"application/vnd.google-apps.folder","trashed":false}',
                200,
              ),
            )
          : response.future,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: DriveBrowserPage(auth: auth, client: client),
      ),
    );
    await tester.tap(find.text('Accedi con Google'));
    await tester.pump();
    await tester.pump();
    auth.accountId = 'other';
    response.complete(http.Response('{"files":[]}', 200));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Seleziona questa cartella'),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('account change after listing is caught when selecting', (
    tester,
  ) async {
    final auth = BrowserAuth();
    final client = MockClient(
      (request) async => request.url.path == '/drive/v3/files/root'
          ? http.Response(
              '{"id":"root","mimeType":"application/vnd.google-apps.folder","trashed":false}',
              200,
            )
          : http.Response('{"files":[]}', 200),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: DriveBrowserPage(auth: auth, client: client),
      ),
    );
    await tester.tap(find.text('Accedi con Google'));
    await tester.pumpAndSettle();
    auth.accountId = 'other';
    await tester.tap(find.text('Seleziona questa cartella'));
    await tester.pump();
    expect(find.textContaining('Account Google cambiato'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Seleziona questa cartella'),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('switching account returns to the new Drive root', (
    tester,
  ) async {
    final auth = BrowserAuth();
    final requests = <String>[];
    final client = MockClient((request) async {
      if (request.url.path.startsWith('/drive/v3/files/')) {
        final id = request.url.pathSegments.last;
        return http.Response(
          '{"id":"$id","mimeType":"application/vnd.google-apps.folder","trashed":false}',
          200,
        );
      }
      final query = request.url.queryParameters['q']!;
      requests.add(query);
      return http.Response(
        query.contains("'root'")
            ? '{"files":[{"id":"folder","name":"Cartella"}]}'
            : '{"files":[]}',
        200,
      );
    });
    await tester.pumpWidget(
      MaterialApp(
        home: DriveBrowserPage(auth: auth, client: client),
      ),
    );
    await tester.tap(find.text('Accedi con Google'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cartella'));
    await tester.pumpAndSettle();
    expect(find.text('Cartella: Cartella'), findsOneWidget);
    await tester.tap(find.text('Usa un altro account'));
    await tester.pumpAndSettle();
    expect(auth.accountId, 'other');
    expect(find.text('Cartella: Il mio Drive'), findsOneWidget);
    expect(requests.last, contains("'root'"));
  });
}

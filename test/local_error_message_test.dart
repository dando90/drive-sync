import 'package:drivesync/sync/local_error_message.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('explains a pending upload of an older version', () {
    expect(
      uploadErrorMessage(
        StateError('Un caricamento precedente richiede recupero'),
      ),
      contains('versione precedente'),
    );
  });
  test('explains unavailable Drive folder and preserves uncertain results', () {
    final errors = [
      StateError('Cartella Drive non disponibile (HTTP 404)'),
      const FormatException('Cartella Drive non verificabile'),
      StateError('Percorso della cartella Drive cambiato'),
    ];
    for (final error in errors) {
      expect(uploadErrorMessage(error), contains('cartella Drive selezionata'));
      expect(
        uploadErrorMessage(error),
        contains('potrebbe essere già stato caricato'),
      );
      expect(
        directoryErrorMessage(error),
        contains('potrebbe essere già stata creata'),
      );
      expect(
        previewErrorMessage(error),
        contains('cartella Drive selezionata'),
      );
    }
  });
  test('explains missing permission without leaking provider details', () {
    final text = localErrorMessage(
      PlatformException(
        code: 'local_access_lost',
        message: 'private provider URI',
      ),
    )!;
    expect(text, contains('Cartella locale non disponibile'));
    expect(text, contains('selezionala nuovamente'));
    expect(text, isNot(contains('private provider URI')));
  });
  test('does not confuse other scan failures with permission denial', () {
    final text = localErrorMessage(
      PlatformException(
        code: 'scan_failed',
        message: 'unexpected provider detail',
      ),
    )!;
    expect(text, contains('Impossibile leggere'));
    expect(text, isNot(contains('unexpected provider detail')));
    expect(localErrorMessage(StateError('different')), isNull);
  });
  test('never exposes session urls from upload errors', () {
    final text = uploadErrorMessage(
      StateError(
        'unexpected https://www.googleapis.com/upload/private-session',
      ),
    );
    expect(text, contains('potrebbe essere già presente'));
    expect(text, isNot(contains('private-session')));
  });
  test('explains changed authorization without exposing request details', () {
    expect(
      uploadErrorMessage(StateError('Rete o account non consentiti')),
      contains('account Google'),
    );
    expect(
      previewErrorMessage(StateError('Rete non consentita')),
      contains('Rete non consentita'),
    );
    expect(
      previewErrorMessage(StateError('https://example.com/private-token')),
      isNot(contains('private-token')),
    );
  });
}

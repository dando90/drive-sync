import 'package:drivesync/config/folder_labels.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('shows readable Android storage paths from existing selections', () {
    expect(
      localFolderLabel(
        'content://com.android.externalstorage.documents/tree/primary%3ADownload%2Ftest-sottocartelle',
      ),
      'Memoria interna / Download / test-sottocartelle',
    );
  });
  test('does not present unknown provider identifiers as paths', () {
    expect(
      localFolderLabel('content://unknown.provider/tree/opaque'),
      'Cartella locale selezionata',
    );
    expect(
      driveFolderLabel('opaque-id', null),
      contains('Nome non disponibile'),
    );
    expect(driveFolderLabel('root', null), 'Il mio Drive');
    expect(
      driveFolderLabel('opaque-id', 'Il mio Drive / Prove'),
      'Il mio Drive / Prove',
    );
  });
}

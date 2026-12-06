import 'package:drivesync/config/manual_run_repository.dart';
import 'package:drivesync/sync/sync_preview_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  ManualRunIssue classify(
    Object error, {
    bool allowed = true,
    bool foreground = true,
  }) => manualRunIssueFor(
    error,
    interruptedByBackground: false,
    allowed: allowed,
    foreground: foreground,
  );

  test('classifies known errors without retaining raw details', () {
    expect(
      classify(PlatformException(code: 'local_access_lost')),
      ManualRunIssue.localAccess,
    );
    expect(
      classify(StateError('Esiste già un elemento Drive con questo nome')),
      ManualRunIssue.collision,
    );
    expect(
      classify(
        StateError('Il file locale è cambiato durante il trasferimento'),
      ),
      ManualRunIssue.sourceChanged,
    );
    expect(
      classify(Exception('https://example.invalid/session/secret')),
      ManualRunIssue.other,
    );
    expect(
      classify(Exception('unknown'), allowed: false),
      ManualRunIssue.connectionOrBackground,
    );
    expect(
      classify(Exception('unknown'), foreground: false),
      ManualRunIssue.connectionOrBackground,
    );
  });
}

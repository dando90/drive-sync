import 'package:drivesync/sync/sync_planner.dart';
import 'package:drivesync/sync/sync_preview_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('explains why mobile data is blocked when Wi-Fi is required', () {
    final message = networkAvailabilityMessage(
      NetworkPolicy.wifiOnly,
      NetworkKind.mobile,
    );
    expect(message, contains('solo il Wi-Fi'));
    expect(message, contains('Connettiti al Wi-Fi'));
  });
  test('explains roaming and unknown connectivity', () {
    expect(
      networkAvailabilityMessage(NetworkPolicy.mobile, NetworkKind.roaming),
      contains('roaming'),
    );
    expect(
      networkAvailabilityMessage(NetworkPolicy.roaming, NetworkKind.unknown),
      contains('non identificata'),
    );
    expect(
      networkAvailabilityMessage(NetworkPolicy.wifiOnly, NetworkKind.wifi),
      'Rete consentita',
    );
  });
}

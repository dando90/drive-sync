import 'package:flutter_test/flutter_test.dart';
import 'package:drivesync/sync/sync_planner.dart';

void main() {
  final old = FileVersion(fingerprint: 'old', modifiedAt: DateTime.utc(2024));
  final newer = FileVersion(fingerprint: 'new', modifiedAt: DateTime.utc(2025));
  final latest = FileVersion(fingerprint: 'latest', modifiedAt: DateTime.utc(2026));
  const planner = SyncPlanner();
  final baseline = PreviousVersions(local: old, cloud: old);

  test('prima sincronizzazione non elimina i file nella destinazione', () {
    expect(planner.decide(direction: SyncDirection.localToCloud, local: null, cloud: old), SyncAction.none);
    expect(planner.decide(direction: SyncDirection.cloudToLocal, local: old, cloud: null), SyncAction.none);
  });
  test('prima sincronizzazione conserva file diversi già nella destinazione', () {
    expect(planner.decide(direction: SyncDirection.localToCloud, local: newer, cloud: old), SyncAction.conflict);
    expect(planner.decide(direction: SyncDirection.cloudToLocal, local: old, cloud: newer), SyncAction.conflict);
  });
  test('prima sincronizzazione bidirezionale conserva entrambe le versioni diverse', () {
    expect(planner.decide(direction: SyncDirection.bidirectional, local: newer, cloud: old), SyncAction.conflict);
    expect(planner.decide(direction: SyncDirection.bidirectional, local: old, cloud: newer), SyncAction.conflict);
  });
  test('propaga modifiche ed eliminazioni nella direzione prevista', () {
    expect(planner.decide(direction: SyncDirection.bidirectional, local: newer, cloud: old, previous: baseline), SyncAction.upload);
    expect(planner.decide(direction: SyncDirection.bidirectional, local: null, cloud: old, previous: baseline), SyncAction.deleteCloud);
    expect(planner.decide(direction: SyncDirection.cloudToLocal, local: old, cloud: null, previous: baseline), SyncAction.deleteLocal);
    expect(planner.decide(direction: SyncDirection.localToCloud, local: old, cloud: null, previous: baseline), SyncAction.none);
  });
  test('modifica concorrente e cancellazione genera un conflitto', () {
    expect(planner.decide(direction: SyncDirection.bidirectional, local: null, cloud: newer, previous: baseline), SyncAction.conflict);
    expect(planner.decide(direction: SyncDirection.localToCloud, local: null, cloud: newer, previous: baseline), SyncAction.conflict);
  });
  test('cancellazione della destinazione e modifica della sorgente è conflitto', () {
    expect(planner.decide(direction: SyncDirection.localToCloud, local: newer, cloud: null, previous: baseline), SyncAction.conflict);
    expect(planner.decide(direction: SyncDirection.cloudToLocal, local: null, cloud: newer, previous: baseline), SyncAction.conflict);
  });
  test('creazione della destinazione assente non è una cancellazione', () {
    expect(planner.decide(direction: SyncDirection.localToCloud, local: newer, cloud: null, previous: PreviousVersions(local: old)), SyncAction.upload);
    expect(planner.decide(direction: SyncDirection.cloudToLocal, local: null, cloud: newer, previous: PreviousVersions(cloud: old)), SyncAction.download);
  });
  test('vince la modifica più recente, parità segnalata', () {
    expect(planner.decide(direction: SyncDirection.bidirectional, local: newer, cloud: latest, previous: baseline), SyncAction.download);
    final tie = FileVersion(fingerprint: 'other', modifiedAt: newer.modifiedAt);
    expect(planner.decide(direction: SyncDirection.bidirectional, local: newer, cloud: tie, previous: baseline), SyncAction.conflict);
  });
  test('preferenza della coppia prevale e la rete sconosciuta è negata', () {
    expect(effectivePolicy(NetworkPolicy.wifiOnly, null), NetworkPolicy.wifiOnly);
    expect(effectivePolicy(NetworkPolicy.wifiOnly, NetworkPolicy.roaming), NetworkPolicy.roaming);
    expect(networkAllowed(NetworkPolicy.mobile, NetworkKind.roaming), isFalse);
    expect(networkAllowed(NetworkPolicy.roaming, NetworkKind.roaming), isTrue);
    expect(networkAllowed(NetworkPolicy.roaming, NetworkKind.unknown), isFalse);
  });
}

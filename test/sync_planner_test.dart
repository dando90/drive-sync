import 'package:flutter_test/flutter_test.dart';
import 'package:drivesync/sync/sync_planner.dart';

void main() {
  final old = FileVersion(fingerprint: 'old', modifiedAt: DateTime.utc(2024));
  final newer = FileVersion(fingerprint: 'new', modifiedAt: DateTime.utc(2025));
  final latest = FileVersion(
    fingerprint: 'latest',
    modifiedAt: DateTime.utc(2026),
  );
  const planner = SyncPlanner();
  final baseline = PreviousVersions(local: old, cloud: old);

  test('a timestamp-only change conflicts with a concurrent deletion', () {
    final touched = FileVersion(
      fingerprint: old.fingerprint,
      modifiedAt: DateTime.utc(2025),
    );
    for (final direction in [
      SyncDirection.bidirectional,
      SyncDirection.localToCloud,
    ]) {
      expect(
        planner.decide(
          direction: direction,
          local: null,
          cloud: touched,
          previous: baseline,
        ),
        SyncAction.conflict,
      );
    }
    for (final direction in [
      SyncDirection.bidirectional,
      SyncDirection.cloudToLocal,
    ]) {
      expect(
        planner.decide(
          direction: direction,
          local: touched,
          cloud: null,
          previous: baseline,
        ),
        SyncAction.conflict,
      );
    }
    final differentBaselineTimes = PreviousVersions(local: old, cloud: touched);
    expect(
      planner.decide(
        direction: SyncDirection.bidirectional,
        local: old,
        cloud: touched,
        previous: differentBaselineTimes,
      ),
      SyncAction.none,
    );
  });

  test('timestamp-only changes never win over content changes', () {
    final touched = FileVersion(
      fingerprint: old.fingerprint,
      modifiedAt: DateTime.utc(2026),
    );
    for (final direction in SyncDirection.values) {
      expect(
        planner.decide(
          direction: direction,
          local: touched,
          cloud: newer,
          previous: baseline,
        ),
        SyncAction.conflict,
      );
      expect(
        planner.decide(
          direction: direction,
          local: newer,
          cloud: touched,
          previous: baseline,
        ),
        SyncAction.conflict,
      );
      expect(
        planner.decide(
          direction: direction,
          local: touched,
          cloud: old,
          previous: baseline,
        ),
        SyncAction.none,
      );
    }
  });

  test('prima sincronizzazione non elimina i file nella destinazione', () {
    expect(
      planner.decide(
        direction: SyncDirection.localToCloud,
        local: null,
        cloud: old,
      ),
      SyncAction.none,
    );
    expect(
      planner.decide(
        direction: SyncDirection.cloudToLocal,
        local: old,
        cloud: null,
      ),
      SyncAction.none,
    );
  });
  test(
    'prima sincronizzazione conserva file diversi già nella destinazione',
    () {
      expect(
        planner.decide(
          direction: SyncDirection.localToCloud,
          local: newer,
          cloud: old,
        ),
        SyncAction.conflict,
      );
      expect(
        planner.decide(
          direction: SyncDirection.cloudToLocal,
          local: old,
          cloud: newer,
        ),
        SyncAction.conflict,
      );
    },
  );
  test(
    'prima sincronizzazione bidirezionale conserva entrambe le versioni diverse',
    () {
      expect(
        planner.decide(
          direction: SyncDirection.bidirectional,
          local: newer,
          cloud: old,
        ),
        SyncAction.conflict,
      );
      expect(
        planner.decide(
          direction: SyncDirection.bidirectional,
          local: old,
          cloud: newer,
        ),
        SyncAction.conflict,
      );
    },
  );
  test('propaga modifiche ed eliminazioni nella direzione prevista', () {
    expect(
      planner.decide(
        direction: SyncDirection.bidirectional,
        local: newer,
        cloud: old,
        previous: baseline,
      ),
      SyncAction.upload,
    );
    expect(
      planner.decide(
        direction: SyncDirection.bidirectional,
        local: null,
        cloud: old,
        previous: baseline,
      ),
      SyncAction.deleteCloud,
    );
    expect(
      planner.decide(
        direction: SyncDirection.cloudToLocal,
        local: old,
        cloud: null,
        previous: baseline,
      ),
      SyncAction.deleteLocal,
    );
    expect(
      planner.decide(
        direction: SyncDirection.localToCloud,
        local: old,
        cloud: null,
        previous: baseline,
      ),
      SyncAction.conflict,
    );
  });
  test(
    'one-way destination divergence is reported without reverse transfer',
    () {
      final touched = FileVersion(
        fingerprint: 'old',
        modifiedAt: DateTime.utc(2025),
      );
      for (final (direction, local, cloud, expected) in [
        (SyncDirection.localToCloud, old, newer, SyncAction.conflict),
        (SyncDirection.localToCloud, old, null, SyncAction.conflict),
        (SyncDirection.localToCloud, old, touched, SyncAction.none),
        (SyncDirection.cloudToLocal, newer, old, SyncAction.conflict),
        (SyncDirection.cloudToLocal, null, old, SyncAction.conflict),
        (SyncDirection.cloudToLocal, touched, old, SyncAction.none),
      ]) {
        expect(
          planner.decide(
            direction: direction,
            local: local,
            cloud: cloud,
            previous: baseline,
          ),
          expected,
        );
      }
    },
  );
  test('modifica concorrente e cancellazione genera un conflitto', () {
    expect(
      planner.decide(
        direction: SyncDirection.bidirectional,
        local: null,
        cloud: newer,
        previous: baseline,
      ),
      SyncAction.conflict,
    );
    expect(
      planner.decide(
        direction: SyncDirection.localToCloud,
        local: null,
        cloud: newer,
        previous: baseline,
      ),
      SyncAction.conflict,
    );
  });
  test(
    'cancellazione della destinazione e modifica della sorgente è conflitto',
    () {
      expect(
        planner.decide(
          direction: SyncDirection.localToCloud,
          local: newer,
          cloud: null,
          previous: baseline,
        ),
        SyncAction.conflict,
      );
      expect(
        planner.decide(
          direction: SyncDirection.cloudToLocal,
          local: null,
          cloud: newer,
          previous: baseline,
        ),
        SyncAction.conflict,
      );
    },
  );
  test('creazione della destinazione assente non è una cancellazione', () {
    expect(
      planner.decide(
        direction: SyncDirection.localToCloud,
        local: newer,
        cloud: null,
        previous: PreviousVersions(local: old),
      ),
      SyncAction.upload,
    );
    expect(
      planner.decide(
        direction: SyncDirection.cloudToLocal,
        local: null,
        cloud: newer,
        previous: PreviousVersions(cloud: old),
      ),
      SyncAction.download,
    );
  });
  test(
    'uno storico con un solo lato applica sempre le regole del primo avvio',
    () {
      for (final direction in SyncDirection.values) {
        for (final previous in [
          PreviousVersions(local: old),
          PreviousVersions(cloud: old),
        ]) {
          for (final local in [null, old, newer]) {
            for (final cloud in [null, old, newer]) {
              expect(
                planner.decide(
                  direction: direction,
                  local: local,
                  cloud: cloud,
                  previous: previous,
                ),
                planner.decide(
                  direction: direction,
                  local: local,
                  cloud: cloud,
                ),
                reason:
                    'Una copia non condivisa non autorizza eliminazioni o sovrascritture',
              );
            }
          }
        }
      }
    },
  );
  test('vince la modifica più recente, parità segnalata', () {
    expect(
      planner.decide(
        direction: SyncDirection.bidirectional,
        local: newer,
        cloud: latest,
        previous: baseline,
      ),
      SyncAction.download,
    );
    final tie = FileVersion(fingerprint: 'other', modifiedAt: newer.modifiedAt);
    expect(
      planner.decide(
        direction: SyncDirection.bidirectional,
        local: newer,
        cloud: tie,
        previous: baseline,
      ),
      SyncAction.conflict,
    );
  });
  test(
    'modifiche concorrenti unidirezionali non sovrascrivono la destinazione più recente',
    () {
      expect(
        planner.decide(
          direction: SyncDirection.localToCloud,
          local: latest,
          cloud: newer,
          previous: baseline,
        ),
        SyncAction.upload,
      );
      expect(
        planner.decide(
          direction: SyncDirection.localToCloud,
          local: newer,
          cloud: latest,
          previous: baseline,
        ),
        SyncAction.conflict,
      );
      expect(
        planner.decide(
          direction: SyncDirection.cloudToLocal,
          local: newer,
          cloud: latest,
          previous: baseline,
        ),
        SyncAction.download,
      );
      expect(
        planner.decide(
          direction: SyncDirection.cloudToLocal,
          local: latest,
          cloud: newer,
          previous: baseline,
        ),
        SyncAction.conflict,
      );
      final tie = FileVersion(
        fingerprint: 'other',
        modifiedAt: newer.modifiedAt,
      );
      expect(
        planner.decide(
          direction: SyncDirection.localToCloud,
          local: newer,
          cloud: tie,
          previous: baseline,
        ),
        SyncAction.conflict,
      );
      expect(
        planner.decide(
          direction: SyncDirection.cloudToLocal,
          local: tie,
          cloud: newer,
          previous: baseline,
        ),
        SyncAction.conflict,
      );
    },
  );
  test(
    'storici con un solo lato non autorizzano sovrascritture di copie indipendenti',
    () {
      final onlyCloud = PreviousVersions(cloud: old);
      final onlyLocal = PreviousVersions(local: old);
      for (final direction in SyncDirection.values) {
        expect(
          planner.decide(
            direction: direction,
            local: newer,
            cloud: old,
            previous: onlyCloud,
          ),
          SyncAction.conflict,
        );
        expect(
          planner.decide(
            direction: direction,
            local: old,
            cloud: newer,
            previous: onlyLocal,
          ),
          SyncAction.conflict,
        );
        expect(
          planner.decide(
            direction: direction,
            local: old,
            cloud: old,
            previous: onlyCloud,
          ),
          SyncAction.none,
        );
      }
    },
  );
  test('rifiuta impronte mancanti e storico vuoto', () {
    final unknown = FileVersion(
      fingerprint: '',
      modifiedAt: DateTime.utc(2025),
    );
    expect(
      () => planner.decide(
        direction: SyncDirection.bidirectional,
        local: unknown,
        cloud: old,
      ),
      throwsFormatException,
    );
    expect(
      () => planner.decide(
        direction: SyncDirection.bidirectional,
        local: old,
        cloud: old,
        previous: const PreviousVersions(),
      ),
      throwsFormatException,
    );
  });
  test('storico divergente non giustifica sovrascritture o cancellazioni', () {
    final divergent = PreviousVersions(local: old, cloud: newer);
    for (final direction in SyncDirection.values) {
      expect(
        planner.decide(
          direction: direction,
          local: null,
          cloud: newer,
          previous: divergent,
        ),
        SyncAction.conflict,
      );
      expect(
        planner.decide(
          direction: direction,
          local: old,
          cloud: null,
          previous: divergent,
        ),
        SyncAction.conflict,
      );
      expect(
        planner.decide(
          direction: direction,
          local: old,
          cloud: newer,
          previous: divergent,
        ),
        SyncAction.conflict,
      );
      expect(
        planner.decide(
          direction: direction,
          local: latest,
          cloud: latest,
          previous: divergent,
        ),
        SyncAction.none,
      );
    }
  });
  test('preferenza della coppia prevale e la rete sconosciuta è negata', () {
    expect(
      effectivePolicy(NetworkPolicy.wifiOnly, null),
      NetworkPolicy.wifiOnly,
    );
    expect(
      effectivePolicy(NetworkPolicy.wifiOnly, NetworkPolicy.roaming),
      NetworkPolicy.roaming,
    );
    expect(networkAllowed(NetworkPolicy.mobile, NetworkKind.roaming), isFalse);
    expect(networkAllowed(NetworkPolicy.roaming, NetworkKind.roaming), isTrue);
    expect(networkAllowed(NetworkPolicy.roaming, NetworkKind.unknown), isFalse);
  });
}

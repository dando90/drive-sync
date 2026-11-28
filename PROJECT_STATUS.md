# Stato del progetto — 29 novembre 2026

Promemoria per riprendere il lavoro: verificare sempre `git status`, gli ultimi commit e i test. Lo sviluppo è fermo per oggi su richiesta dell'utente.

## Obiettivo

MVP Flutter per Android/Pixel: sincronizzare coppie di cartelle con Google Drive, con direzione e rete configurabili, avvio manuale e periodico. Il motore deve restare indipendente dalla piattaforma e preparato alla futura separazione dei provider; iOS, Windows, macOS e Linux non sono ancora implementati. La visione universale e l'eventuale supporto alla cartella Download completa sono nella [roadmap](ROADMAP.md).

## Stato effettivo

- Prototipo sperimentale: usare solo cartelle e file di prova. La sincronizzazione completa e quella periodica non sono disponibili.
- Configurazione di più coppie, scelta delle cartelle, preferenze di rete, accesso Google e anteprima in sola lettura sono collegati all'app Android. I documenti Google nativi sono segnalati come non supportati.
- È disponibile il caricamento manuale di nuovi file, singolarmente o in sequenza, anche nelle sottocartelle. L'utente ha verificato su Pixel e Drive file vuoti e non vuoti, 10 file in sequenza, sottocartelle e anteprima successiva. Le cartelle vuote non vengono create. Download, aggiornamenti ed eliminazioni reali non sono attivi; la direzione bidirezionale non rappresenta ancora una sincronizzazione completa.
- Le sessioni di upload usano ID Drive prenotati e archivio sicuro; dopo interruzioni il recupero è stato verificato in test simulati e in una prova riferita dall'utente. La creazione concorrente di elementi omonimi da altri client può comunque produrre duplicati prima del rilevamento.
- Un errore tecnico durante il caricamento di uno screenshot non è stato riprodotto; il secondo tentativo è riuscito. La successiva prova ha mostrato che il blocco dello schermo interrompe il caricamento, ma non è possibile affermare che fosse la causa del primo errore.
- Quando la cartella locale di una coppia è stata eliminata, Android ha negato l'accesso e l'anteprima si è fermata. Il messaggio comprensibile introdotto in seguito è stato verificato dall'utente. Non interpretare un errore di accesso o una scansione incompleta come eliminazione dei file.
- L'anteprima e gli upload applicano la policy di rete e interrompono le richieste quando rilevano una rete vietata; Android può comunicare le variazioni in ritardo. La verifica di rete e roaming in tutte le condizioni resta incompleta.

## Ultima prova e build

L'ultima build debug è `build/app/outputs/flutter-apk/drivesync-display-cartelle-debug.apk`. L'utente riferisce che la prova richiesta per lo schermo e le etichette delle cartelle è andata bene, senza fornire dettagli separati su ogni sottocaso. Il codice richiede che il display rimanga acceso durante l'upload in primo piano e rilascia la richiesta al termine; non implementa trasferimenti con schermo spento o in background. Le etichette sono descrittive e non sostituiscono gli identificativi. Per le vecchie coppie senza nome Drive, riselezionare la stessa cartella con account e direzione invariati conserva l'identità della coppia.

L'analisi completa e 136 test sono passati prima dell'ultima piccola modifica al messaggio; successivamente sono passati analisi e test mirati dell'interfaccia e della configurazione. La build Android è riuscita. Non sono state eseguite nuove verifiche automatiche durante questo aggiornamento della documentazione.

## Prossime attività

1. Completare e verificare la ripresa sicura in caso di sessioni Drive scadute, risposte perse, collisioni, cambio rete e permessi revocati, senza esporre token o URL di sessione.
2. Collegare in modo sicuro download, aggiornamenti, cartelle vuote e storico transazionale. La base iniziale per file identici è un componente preliminare non ancora collegato; coppie ricreate hanno uno storico nuovo. Verificare concorrenza, recupero, file modificati durante le operazioni e scansioni incomplete prima di abilitare azioni distruttive.
3. Implementare sincronizzazione manuale completa e, successivamente, attività Android periodiche e trasferimenti a schermo spento, con vincoli di rete, processi e autenticazione adeguati. La richiesta di mantenere acceso il display non è uno scheduler.
4. Definire e provare su dispositivo conflitti, eliminazioni e ripristino, rispettando le regole concordate: nessuna cancellazione alla prima sincronizzazione; propagazione solo nella direzione scelta dopo una base verificata; modifica concorrente a cancellazione conservata e segnalata.
5. Continuare a isolare filesystem, autenticazione, rete, segreti, storico e scheduler; seguire la roadmap per rimuovere gradualmente gli accoppiamenti fra lato locale e Drive senza anticipare nuovi provider o piattaforme.

## Repository e comandi

- Repository Git su `main`; `origin` è `https://github.com/dando90/drive-sync.git`. Non effettuare push senza istruzione dell'utente.
- Analisi e test: `docker compose run --rm flutter`. Test mirati: `docker compose run --rm flutter flutter test --no-pub test/NOME_test.dart`.
- Build debug ai traguardi: `docker compose run --rm android`; APK in `build/app/outputs/flutter-apk/app-debug.apk`. Le copie di prova sono ignorate da Git.
- Non eliminare i volumi Docker: conservano cache SDK/Gradle/pub e chiave di firma debug, necessaria anche per aggiornamenti APK e OAuth.
- [Sviluppo e collaudo](docs/DEVELOPMENT.md), [configurazione Google Cloud](docs/GOOGLE_CLOUD_SETUP.md), [roadmap](ROADMAP.md) e [istruzioni per gli agenti](AGENTS.md).

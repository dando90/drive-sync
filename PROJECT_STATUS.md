# Stato del progetto — 1 dicembre 2026

Promemoria per riprendere il lavoro: verificare sempre `git status`, gli ultimi commit e i test.

## Obiettivo

MVP Flutter per Android/Pixel: sincronizzare coppie di cartelle con Google Drive, con direzione e rete configurabili, avvio manuale e periodico. Il motore deve restare indipendente dalla piattaforma e preparato alla futura separazione dei provider; iOS, Windows, macOS e Linux non sono ancora implementati. La visione universale e l'eventuale supporto alla cartella Download completa sono nella [roadmap](ROADMAP.md).

## Stato effettivo

- Prototipo sperimentale: usare solo cartelle e file di prova. La sincronizzazione completa e quella periodica non sono disponibili.
- Configurazione di più coppie, scelta delle cartelle, preferenze di rete, accesso Google e anteprima in sola lettura sono collegati all'app Android. I documenti Google nativi sono segnalati come non supportati.
- È disponibile il caricamento manuale di nuovi file, singolarmente o in sequenza, anche nelle sottocartelle. L'utente ha verificato su Pixel e Drive file vuoti e non vuoti, 10 file in sequenza, sottocartelle e anteprima successiva. È stata aggiunta la creazione manuale di cartelle locali vuote su Drive, testata solo con simulatori. Download, aggiornamenti ed eliminazioni reali non sono attivi; la direzione bidirezionale non rappresenta ancora una sincronizzazione completa.
- Le sessioni di upload usano ID Drive prenotati e archivio sicuro; dopo interruzioni il recupero è stato verificato in test simulati e in una prova riferita dall'utente. La creazione concorrente di elementi omonimi da altri client può comunque produrre duplicati prima del rilevamento.
- Un errore tecnico durante il caricamento di uno screenshot non è stato riprodotto; il secondo tentativo è riuscito. La successiva prova ha mostrato che il blocco dello schermo interrompe il caricamento, ma non è possibile affermare che fosse la causa del primo errore.
- Quando la cartella locale di una coppia è stata eliminata, Android ha negato l'accesso e l'anteprima si è fermata. Il messaggio comprensibile introdotto in seguito è stato verificato dall'utente. Non interpretare un errore di accesso o una scansione incompleta come eliminazione dei file.
- L'anteprima e gli upload applicano la policy di rete e interrompono le richieste quando rilevano una rete vietata; Android può comunicare le variazioni in ritardo. La verifica di rete e roaming in tutte le condizioni resta incompleta.

## Ultima prova e build

L'utente ha riferito esito positivo della prova raggruppata del 1 dicembre (cartelle vuote, avanzamento e upload), senza dettagli separati sui singoli sottocasi. La ripresa di sessioni realmente scadute resta verificata solo in simulazione.

È in preparazione il download di nuovi file: un archivio temporaneo privato conserva i dati parziali identificandoli per account, file, versione e destinazione; verifica dimensione e SHA-256 prima della pubblicazione. Il protocollo verifica anche la versione Drive prima della pubblicazione. Un coordinatore preliminare rifiuta destinazioni esistenti e aggiorna lo storico solo dopo verifica; test simulati coprono ripresa, file remoto modificato, collisione e storico fallito. **Non è collegato all'app**: manca un adattatore Android capace di pubblicazione condizionale e recupero sicuro con SAF, oltre ai test reali. Un'interruzione dopo pubblicazione ma prima dello storico richiede ancora riconciliazione; non sostituire file esistenti né presentare il download come funzionante.

Ripresa del 1 dicembre: è stato aggiunto il recupero delle sessioni di upload scadute per i nuovi file, riutilizzando l'ID riservato e verificando di nuovo collisioni, sorgente e destinazione; se Drive rifiuta l'ID non ne viene prenotato un altro. È stato aggiunto l'avanzamento del file corrente, calcolato sui blocchi confermati. Analisi completa e 141 test passati prima degli ultimi test aggiuntivi; poi analisi completa e 27 test mirati passati. I nuovi comportamenti non sono ancora verificati su Pixel e Drive reali; il recupero dipende dalla garanzia di unicità degli ID pre-generati documentata da Google e non elimina i rischi di collisioni con file creati contemporaneamente da altri client.

È stata aggiunta all'anteprima la creazione manuale di cartelle locali vuote su Drive, con nuova scansione locale prima di ciascuna creazione e stop in caso di collisioni o rete vietata. Analisi completa e 148 test passati; un successivo test di integrazione simulato verifica anche la ripetizione senza duplicati. La funzione richiede ancora verifica sul Pixel. Non comprende cartelle vuote da Drive al telefono né eliminazioni.

Build debug raggruppata riuscita: `build/app/outputs/flutter-apk/drivesync-cartelle-vuote-progresso-debug.apk`. Cartella di prova locale: `build/test-cartelle-vuote`, con due percorsi vuoti, un piccolo file e un file sintetico da 8 MiB per osservare la percentuale. Da provare su Pixel e Drive: creazione cartelle vuote, upload e anteprima successiva. Le sessioni Drive scadute sono state provate solo in simulazione e non vanno dichiarate verificate sul dispositivo.

L'ultima build debug è `build/app/outputs/flutter-apk/drivesync-display-cartelle-debug.apk`. L'utente riferisce che la prova richiesta per lo schermo e le etichette delle cartelle è andata bene, senza fornire dettagli separati su ogni sottocaso. Il codice richiede che il display rimanga acceso durante l'upload in primo piano e rilascia la richiesta al termine; non implementa trasferimenti con schermo spento o in background. Le etichette sono descrittive e non sostituiscono gli identificativi. Per le vecchie coppie senza nome Drive, riselezionare la stessa cartella con account e direzione invariati conserva l'identità della coppia.

L'analisi completa e 136 test sono passati prima dell'ultima piccola modifica al messaggio; successivamente sono passati analisi e test mirati dell'interfaccia e della configurazione. La build Android è riuscita. Non sono state eseguite nuove verifiche automatiche durante questo aggiornamento della documentazione.

## Dettagli tecnici da preservare

- **Coordinamento delle esecuzioni:** la prova manuale usa `AndroidForegroundGuard`, un blocco valido nel processo Android corrente. È presente anche `SqliteRunGuard`, sperimentale e globale tra connessioni/processi, ma non è collegato ai trasferimenti reali. Dopo un arresto può lasciare un blocco persistente: **manca una procedura sicura per accertare che non ci siano operazioni attive e recuperarlo**. Non attivarlo nei flussi reali prima di implementare e verificare il recupero; non considerare sufficiente la sola età del blocco. La migrazione SQLite dalla versione 1 alla 2 conserva lo storico ed è stata testata.
- **Storico:** `SqliteSyncHistory` salva in modo transazionale le versioni per coppia; esistono test per rollback, dati corrotti e riapertura. L'integrazione completa, la concorrenza e il recupero su Android vanno ancora verificati. `InitialBaseline`, che prepara una base per file identici, è testato con archivi simulati ma non collegato alla UI: prima dell'uso reale servono scansioni complete, impronte attendibili e coordinamento fra tutti gli scrittori. Le preferenze su `shared_preferences` non sono uno storico affidabile per decisioni distruttive.
- **Pianificazione:** senza uno storico, due file diversi allo stesso percorso sono un conflitto e vengono conservati su entrambi i lati; dopo una base verificata, per modifiche concorrenti il pianificatore sceglie la data più recente, con parità segnalata. La cancellazione concorrente a una modifica è un conflitto, anche nelle direzioni a senso unico. Il motore preliminare non è collegato alla sincronizzazione completa: i controlli prima e dopo le operazioni non le rendono atomiche e non bastano ad abilitare scritture o eliminazioni reali.
- **Upload e ripresa:** ogni nuovo file usa un ID Drive prenotato associato alla coppia, all'account, alla destinazione, al percorso e all'impronta; storico e contenuto vengono verificati prima di registrare l'esito. L'anteprima propone la ripresa di un file già presente solo se il suo ID corrisponde alla prenotazione della stessa coppia. Per sessioni scadute il coordinatore sperimentale può riconciliare il file o riavviare usando lo stesso ID; i casi simulati sono passati, ma occorre verificarli con Drive reale. Una collisione concorrente può comunque creare duplicati prima del rilevamento.
- **Indagine sull'errore intermittente:** lo screenshot coinvolto misurava 278459 byte, oltre il blocco di upload da 256 KiB. Test simulati con nome e dimensione analoghi, inclusa una risposta HTTP 308, sono passati; non è stata identificata né corretta con certezza la causa originaria. Evitare di chiedere o registrare URL di sessione e token.
- **Rete e portabilità:** la preferenza della coppia prevale su quella generale; reti sconosciute o VPN non classificabili sono negate. Le notifiche Android possono arrivare in ritardo. `google_sign_in` è sostituibile e non supporta direttamente Windows/Linux; gli altri sistemi, i loro adattatori e i processi in background restano da implementare e verificare. Dettagli sulle dipendenze nella [guida di sviluppo](docs/DEVELOPMENT.md).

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

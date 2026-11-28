# Stato del progetto — 28 novembre 2026

Questo file è un promemoria aggiornabile, non una garanzia che il lavoro sia completo. Controllare sempre `git status`, gli ultimi commit e i test prima di riprendere.

## Obiettivo e decisioni

MVP Flutter di sincronizzazione Google Drive per Android/Pixel, con possibile porting futuro a iOS, Windows, macOS e forse Linux. La visione successiva è una sincronizzazione universale tra provider e archivi locali o cloud; dettagli e accoppiamenti attuali sono documentati in ROADMAP.md. Le nuove modalità e piattaforme non sono autorizzate per l'MVP corrente. Direzione e policy rete configurabili per coppia; fallback globale della rete. Prima sincronizzazione non elimina contenuti preesistenti nella destinazione. Eliminazioni successive seguono la direzione; modifiche concorrenti: data più recente; cancellazione concorrente a modifica: conservare e segnalare. Sync manuale e periodica Android. Documenti Google nativi non supportati nella prima versione.

## Stato effettivo

- Repository locale Git inizializzato su `main`; `origin` punta a `https://github.com/dando90/drive-sync.git`. Nessun push GitHub eseguito dall'assistente.
- Progetto Flutter con scaffold Android/iOS, Dockerfile/Compose, istruzioni OAuth, configurazione coppie e policy, selettore SAF e scansione Android in sola lettura.
- L'utente ha provato sul telefono l'APK `build/app/outputs/flutter-apk/drivesync-scansione-debug.apk`: la scansione di una cartella scelta ha restituito il numero di file atteso. Non equivale a una verifica completa dei provider o dei trasferimenti.
- Esiste un'anteprima di sincronizzazione in sola lettura con associazione all'account Google, inventario Drive, rilevamento conflitti file/cartella e documenti non supportati. L'utente ha riferito che accesso, anteprima e primo caricamento hanno funzionato con Drive reale. La gestione delle cartelle vuote è ancora incompleta.
- Motore di confronto, monitor rete Android, lettura locale a blocchi, storico, protocolli di upload/download riprendibili, sessioni di upload cifrate e relativi test esistono in forma parziale. Diversi componenti non sono ancora collegati al flusso effettivo.
- **La prova manuale sperimentale di upload di un file nuovo è stata verificata dall'utente con Drive reale:** su tre file ha caricato un file tramite coppia telefono→Drive e l'anteprima successiva mostrava correttamente solo gli altri due. Non esiste ancora la sincronizzazione completa né pianificazione periodica. Usare solo file e cartelle di prova.
- L'utente ha poi riferito che un file già caricato con un'altra coppia compariva con «Nessuna operazione» e il pulsante di ripresa; premendolo l'app ha rifiutato il duplicato. L'anteprima ora offre la ripresa solo se l'ID Drive corrisponde alla prenotazione della stessa coppia; l'utente ha confermato sul telefono che il file già presente non compare più. Le coppie ricreate hanno uno storico nuovo: la definizione iniziale di uno storico per i file identici e la gestione sicura delle successive eliminazioni restano da implementare.
- La build Android raggruppata dopo il refactoring, le cartelle vuote e l'aggiunta di SQLite è riuscita. L'APK risultante non è stato installato né verificato con OAuth e Drive reali. I volumi Docker mantengono SDK, NDK, Gradle, pub e keystore debug. L'utente preferisce evitare build APK dopo ogni piccola modifica.
- L'utente desidera in futuro copiare su Drive l'intera cartella Download del telefono. Il selettore attuale non permette di scegliere la cartella principale: valutazioni, permessi e regole di backup da definire sono nella roadmap. Nessun accesso esteso è stato implementato.

## Priorità e questioni tecniche

1. Applicare l'istruzione multipiattaforma: interfacce indipendenti per filesystem, rete, OAuth, segreti, archivio e scheduler; adattatori Android concreti, altri sistemi non implementati. Separare i riferimenti diretti ai plugin dalla logica applicativa dove necessario.
2. Lo storico ora usa un adattatore SQLite transazionale dietro `SyncHistory`, con test di rollback, dati danneggiati e riapertura. Verificare l'integrazione Android, la concorrenza e il recupero prima di attivare operazioni reali. Non esistono sincronizzazioni reali pregresse da migrare.
3. Google Sign-In corrente supporta Android/iOS/macOS/web, non direttamente Windows/Linux; prevedere un'interfaccia OAuth e un futuro adattatore desktop. `flutter_secure_storage` e `shared_preferences` dichiarano supporto a tutte le piattaforme desiderate; verificare requisiti specifici al momento del porting. I job in background richiederanno adattatori e limiti specifici per ogni OS.
4. Collegare in sicurezza scansioni complete, download e upload riprendibili, scritture SAF recuperabili, storico transazionale, prevenzione duplicati e conflitti. Gestire file vuoti, cartelle vuote, collisioni, modifiche simultanee, autorizzazioni revocate e documenti nativi. Prima di scrivere file reali servono test rappresentativi e recupero affidabile dopo arresti.
5. Collegare policy rete a tutte le richieste e interrompere le richieste in corso quando la rete diventa vietata; implementare lavoro periodico Android con vincoli realistici. Verificare su Pixel e Drive reali dopo configurazione OAuth personale, senza chiedere credenziali in chat.

## Ultimo progresso verificato

L'utente ha confermato sul Pixel che il messaggio per la cartella locale eliminata funziona. Ha inoltre segnalato che il caricamento si interrompe quando si spegne il display e che gli identificativi delle cartelle sono poco leggibili. Ora durante la prova manuale Android mantiene acceso il display mentre l'app è in primo piano e lo rilascia al termine; blocco manuale o passaggio in background interrompono ancora l'upload e mostrano un messaggio di ripresa. Non è lavoro in background. Sono mostrate etichette locali leggibili quando ricavabili dal selettore Android e il percorso Drive salvato alla selezione; per coppie precedenti senza nome Drive occorre riselezionare la stessa cartella, preservando l'identità se gli altri parametri non cambiano. Analisi completa e 136 test passati, seguiti da analisi e nove test mirati dopo l'ultimo aggiornamento del messaggio. Richiede verifica su Pixel.

Build Android riuscita: `build/app/outputs/flutter-apk/drivesync-display-cartelle-debug.apk`. Attende verifica sul Pixel del mantenimento dello schermo acceso durante il caricamento, del rilascio al termine, della ripresa dopo blocco manuale e delle etichette delle coppie.

Il caricamento sperimentale dei nuovi file nelle sottocartelle è stato collegato: l'app verifica i componenti del percorso, crea le cartelle Drive mancanti, controlla il file locale e verifica di nuovo il percorso prima di registrare lo storico. L'utente ha confermato sul Pixel il caricamento della cartella di prova e delle sottocartelle su Drive reale. Le cartelle vuote, aggiornamenti, download ed eliminazioni non sono abilitati. La creazione concorrente da un altro client può produrre duplicati prima del rilevamento. Usare solo cartelle di prova.

Build debug riuscita: `build/app/outputs/flutter-apk/drivesync-sottocartelle-debug.apk`. L'utente ha verificato la cartella di prova con cinque file, incluso un file vuoto, su tre livelli. Eliminando una cartella locale di una coppia, l'anteprima è stata bloccata da un errore Android di accesso negato: sostituito con un messaggio che invita a controllare e riselezionare la cartella; non inferire eliminazioni da questo errore.

L'utente ha riferito un errore tecnico non più disponibile durante il caricamento di uno screenshot; il file era presente su Drive e, ripetendo anteprima e caricamento, il recupero è riuscito. Causa non determinata. Lo screenshot misura 278459 byte, quindi supera un blocco di upload; i test simulati con stessa dimensione e tipo di nome e un test HTTP reale della risposta 308 passano, senza riprodurre l'errore. Il messaggio di upload ora non espone eccezioni o indirizzi di sessione e invita a verificare e ricalcolare l'anteprima. La nuova messaggistica non è ancora verificata sul Pixel.

Build debug della messaggistica riuscita: `build/app/outputs/flutter-apk/drivesync-errori-chiari-debug.apk`; analisi e test automatici passati. Attende la verifica sul Pixel con una coppia di prova la cui cartella locale non è più disponibile. Nessuna correzione della causa sconosciuta dell'errore sullo screenshot è stata dichiarata.

È stato preparato un componente Drive per creare o riutilizzare una singola cartella: usa un ID prenotato, controlla nome, tipo e cartella padre, recupera dopo risposta persa e si ferma su collisioni. Analisi e 11 test mirati simulati passati; la creazione concorrente di una cartella omonima può comunque produrre un duplicato prima del rilevamento, come per i file. Il componente non è collegato all'interfaccia né verificato con Drive reale. Restano da completare la risoluzione dei percorsi e il collegamento al trasferimento prima di offrire le sottocartelle.

È stato preparato anche l'accesso mirato Android ai file locali in sottocartelle: percorre i componenti, rifiuta percorsi invalidi, nomi duplicati e conflitti file/cartella e legge solo il file richiesto. Analisi e 10 test Dart del canale simulato passati; la build Android è riuscita. Il nuovo percorso nativo non è ancora collegato ai trasferimenti e richiede verifica su dispositivo.

Un ulteriore componente risolve in sola lettura i percorsi di cartelle Drive esistenti, verificando ogni componente e segnalando nomi ambigui; analisi e 11 test mirati su risoluzione e creazione passati. Non è collegato alla UI; restano da coordinare creazione delle cartelle mancanti, accesso locale, trasferimento e ripresa end-to-end prima di abilitare i file annidati.

Per il caricamento di file direttamente nella cartella selezionata, l'adattatore Android ora rilegge e calcola l'impronta solo del file interessato, controllando l'elenco dei nomi nella cartella per rilevare duplicati; permessi, metadati e contenuto vengono comunque verificati. Inoltre le sessioni di upload appena create inviano subito i dati, evitando una richiesta di stato per ogni nuovo file non vuoto; le sessioni riprese continuano a interrogare Drive. Analisi completa e 110 test passati, inclusi mock del canale Android e casi di ripresa. Con la build `build/app/outputs/flutter-apk/drivesync-trasferimento-ottimizzato-debug.apk` l'utente ha confermato sul Pixel un caricamento senza errori e un'anteprima successiva corretta; ha riferito un tempo sensibilmente ridotto, senza misurazioni numeriche.

È stato collegato un pulsante sperimentale per caricare in sequenza i file nuovi idonei direttamente nella cartella selezionata. Ogni file passa attraverso il coordinatore di upload già esistente e viene confrontato con la versione dell'anteprima; la sequenza si ferma al primo errore e richiede una nuova anteprima prima della ripresa. Analisi completa e 106 test complessivi passati prima dell'ultimo controllo sulla versione; dopo quest'ultimo passano analisi e 25 test mirati. L'utente ha verificato su Pixel e Drive il caricamento di 10 file e una successiva anteprima corretta, segnalando tempi lunghi. Non è una sincronizzazione completa.

Build debug riuscita: `build/app/outputs/flutter-apk/drivesync-caricamento-multiplo-debug.apk`. L'utente ha verificato con esito positivo il caricamento multiplo e la correzione dell'area di navigazione.

Il caricamento sequenziale inizialmente risultava lento anche per file piccoli: per ogni file erano eseguite quattro scansioni ricorsive locali e diverse richieste Drive in serie. I successivi miglioramenti, descritti sopra, hanno sostituito le scansioni ricorsive ripetute con verifiche del singolo file e ridotto le richieste Drive.

È stato preparato un componente indipendente dalla piattaforma per registrare una base iniziale per file identici già presenti su entrambi i lati. Ripete le scansioni, conserva lo storico esistente e interrompe su errori o rete non consentita; cinque test simulati passano. Non è collegato all'app: prima dell'uso reale servono archivi con scansioni complete e impronte attendibili, coordinamento condiviso fra processi e una strategia per modifiche dopo la verifica. Non abilita eliminazioni reali.

Il caricamento manuale di un file vuoto nella cartella principale è stato implementato usando una sessione Drive e un PUT vuoto; sono passati 97 test complessivi e l'analisi mirata, inclusa la riconciliazione dopo risposta persa. L'utente ha confermato il caricamento di un file vuoto sul Pixel con Drive reale. Restano valide le restrizioni del caricamento sperimentale e la necessità di usare file di prova.

Build debug Android riuscita; APK di prova `build/app/outputs/flutter-apk/drivesync-file-vuoti-debug.apk`. L'utente ha confermato il caricamento del file vuoto e segnalato che l'ultimo elemento dell'anteprima è troppo vicino alla barra di navigazione Android.

L'anteprima ora rispetta l'area sicura inferiore del sistema, mantenendo anche il margine della lista. Analisi mirata e 14 test esistenti passati; la correzione non è ancora inclusa nell'APK di prova e richiede verifica visiva sul Pixel alla prossima build raggruppata.

Nel motore preliminare, due file diversi allo stesso percorso senza storico sono ora segnalati come conflitto, anche in modalità bidirezionale: senza una base comune non è possibile stabilire quali modifiche siano successive, quindi entrambe le copie vengono conservate. La regola della data più recente continua ad applicarsi alle modifiche concorrenti dopo una base verificata. Dopo trasferimenti ed eliminazioni simulate, il motore controlla che anche la sorgente sia rimasta coerente prima di registrare lo storico. Questo controllo non rende atomiche le operazioni reali: il motore non è collegato ai trasferimenti completi e non va attivato senza operazioni condizionali o recupero sicuro.

Le richieste Drive dell'anteprima usano ora il client che interrompe le richieste attive al rilevamento di una rete non consentita. Scansione e anteprima rifiutano anche un risultato vuoto se la rete diventa vietata durante l'ultima richiesta. Analisi mirata e 88 test complessivi passati, più un successivo test mirato sull'ultima pagina; la modifica non è ancora stata verificata sul Pixel. Le notifiche Android di cambio rete possono arrivare in ritardo.

Il pianificatore segnala ora come conflitto anche la modifica della sorgente contemporanea alla cancellazione della destinazione nelle due direzioni a senso unico. La destinazione già assente nello storico non viene scambiata per una cancellazione. Sono passati 86 test e l'analisi mirata dei file modificati; l'analisi completa non è terminata in tempi utili. Il pianificatore resta preliminare: questa modifica non abilita trasferimenti o eliminazioni reali.

Il componente sperimentale di upload richiede un ID Drive pre-generato per i nuovi file, conservato in modo da poter riutilizzare lo stesso ID dopo un'interruzione. I nove test mirati di prenotazione ID e upload sono passati, insieme all'analisi mirata. Questi componenti non sono ancora collegati alla sincronizzazione reale, e la riconciliazione completa dopo la scadenza di una sessione resta da implementare. Queste modifiche sono incluse nella successiva build Android raggruppata, riuscita.

## Ultimo refactoring multipiattaforma

Le porte per autenticazione, filesystem, rete e segreti sono state separate dagli adattatori Android/Google; il motore usa contratti Dart. L'analisi e 17 test mirati sono passati. Le altre piattaforme non sono implementate; il refactoring è incluso nella successiva build Android raggruppata, riuscita. Lo storico usa ora SQLite tramite un adattatore separato; integrazione Android e recupero end-to-end rimangono da verificare. Il modello e l'anteprima restano legati ai ruoli locale/Drive: vedere ROADMAP.md per l'audit e l'evoluzione futura.

## Ultimo progresso: storico transazionale

L'adattatore `SqliteSyncHistory` sostituisce il precedente storico su `shared_preferences`. Cinque test con SQLite verificano isolamento tra coppie, rollback, dati corrotti, percorsi invalidi e riapertura del database. L'anteprima apre lo storico tramite il punto di composizione della piattaforma. Analisi completa e 58 test passano; la build Android raggruppata è riuscita. Non esistono ancora trasferimenti o eliminazioni reali e restano necessari test end-to-end su dispositivo.

## Ultimo progresso: coordinamento delle esecuzioni

È disponibile un blocco SQLite globale sperimentale per serializzare le esecuzioni, anche quando coppie diverse si sovrappongono. La migrazione dello schema dalla versione 1 alla 2 conserva lo storico; nove test mirati di concorrenza, blocco persistente, migrazione e storico passano. Il blocco non è ancora collegato a trasferimenti reali: dopo un arresto lascia intenzionalmente una traccia e **manca ancora una procedura sicura per verificare e recuperare un blocco abbandonato**. Non abilitarlo nei flussi reali prima del recupero e dei test end-to-end. La prossima build Android raggruppata dovrà includere queste modifiche.

## Ultimo progresso: controlli Drive prima dell'upload

Il componente `DriveLookup` risolve la radice dell'account, cerca tutti i file con lo stesso nome e verifica identità, cartella padre e metadati. I quattro test mirati passano; il componente non è ancora collegato all'interfaccia né autorizza scritture. Il primo upload reale, il recupero del blocco abbandonato e la verifica con Drive restano da implementare.

## Ultimo progresso: coordinamento del primo upload

Il coordinatore sperimentale per caricare un file nuovo verifica identità, collisioni, contenuto e storico; sette test mirati e analisi mirata sono passati, inclusi recupero dopo risposta persa e collisione durante il trasferimento. Il flusso è ora collegato all'interfaccia per una prova manuale limitata; non è verificato con Drive reale. Una collisione concorrente può creare un duplicato prima di essere rilevata: non viene aggiornata la cronologia. Restano da risolvere il recupero del blocco abbandonato, le richieste in corso durante cambi rete e i test su dispositivo.

## Ultimo progresso: interruzione delle richieste

Il client HTTP sperimentale applica la policy di rete e segnala l'annullamento delle richieste attive quando la rete diventa vietata. Analisi mirata e sei test su rete e client simulato passano. Non è ancora collegato all'upload né verificato con IO reale e su Android; il sistema può segnalare il cambio rete in ritardo, quindi non è una garanzia assoluta contro traffico mobile. Restano necessari integrazione, test reali e recupero sicuro del blocco prima dell'APK di trasferimento.

## Prova manuale del primo upload

È collegato il caricamento manuale di un singolo file non vuoto direttamente nella cartella locale scelta, per coppie locale→cloud o bidirezionali; quest'ultima modalità non offre ancora la sincronizzazione completa. L'utente riferisce un upload riuscito tramite coppia locale→cloud, con anteprima successiva corretta; la correzione per le coppie bidirezionali e il riutilizzo dell'accesso richiedono verifica su Pixel. Il client applica la policy di rete e interrompe richieste quando rileva una rete vietata; il sistema può notificare il cambio in ritardo. L'app deve rimanere in primo piano. Un blocco Android di processo serializza solo questa prova; non sostituisce il coordinamento cross-process necessario per il futuro background. L'ID OAuth web pubblico può essere inserito sul telefono. Dopo interruzione l'ID Drive prenotato consente di riconciliare un file già creato; collisioni concorrenti possono produrre duplicati prima del rilevamento. Nessuna modifica o eliminazione di file esistenti è attivata. Usare file di prova e dati mobili disattivati nella prova.

## Comandi utili

- Analisi e test: `docker compose run --rm flutter`.
- Test mirati senza risolvere nuovamente le dipendenze: `docker compose run --rm flutter flutter test --no-pub test/NOME_test.dart`.
- Build debug al prossimo traguardo: `docker compose run --rm android`.
- L'APK di build è in `build/app/outputs/flutter-apk/app-debug.apk`; le copie di prova nella stessa directory sono ignorate da Git.
- Setup OAuth, ID web e SHA-1 della chiave debug sono nella [guida Google Cloud](docs/GOOGLE_CLOUD_SETUP.md); il trasferimento tra PC è nella [guida di sviluppo](docs/DEVELOPMENT.md). Non eliminare i volumi Docker; la chiave debug persistente serve per aggiornare l'app e mantenere valida la registrazione OAuth.

# Sviluppo e test

## Architettura

- `lib/sync`: pianificazione, contratti degli archivi e motore preliminare. Lo storico usa SQLite. La prova manuale usa un blocco Android su file condiviso fra processi collaboranti; il blocco SQLite persistente non è ancora collegato e richiede una procedura di recupero per la sincronizzazione futura.
- `lib/config`: modello serializzabile delle coppie e delle politiche di rete. La configurazione è salvata localmente tramite shared_preferences.
- `lib/platform`: selettore Android tramite Storage Access Framework. Android conserva il permesso sull'URI scelto, che può essere salvato nella configurazione di una coppia. La scansione locale in sola lettura è sperimentale; una prima prova manuale ha restituito il numero atteso di file in una cartella scelta. Restano da verificare altri casi e provider.
- `lib/drive`: lettura paginata, inventario e componenti di trasferimento. Il caricamento manuale di file nuovi è stato verificato su dispositivo; anche una prova di download di un file è riuscita sul Pixel. Il download resta sperimentale nelle build debug.

La scansione e la lettura SAF rifiutano metadati mancanti, ambigui o segnalati come incompleti dal provider, inclusi flag di documento parziale o virtuale. Il campo [`COLUMN_FLAGS`](https://developer.android.com/reference/android/provider/DocumentsContract.Document#COLUMN_FLAGS) è richiesto dal contratto Android; provider non conformi possono quindi essere rifiutati. Non considerare questi errori come eliminazioni. I controlli Kotlin aggiunti richiedono ancora prove con provider reali e casi avversi.

La scansione SAF ricontrolla alla fine i documenti cartella e i rispettivi elenchi, confrontando identificativi, nomi e tipi degli elementi con quelli letti all'inizio. Questa verifica può individuare aggiunte, rimozioni o spostamenti avvenuti durante la scansione, ma non garantisce uno stato atomico né rileva necessariamente modifiche successive ai controlli. Rispetto alla lettura iniziale aggiunge due richieste al provider per cartella più una per la radice: le cartelle molto grandi o con molte sottocartelle possono quindi richiedere più tempo. Il comportamento reale e le prestazioni devono ancora essere verificati sul Pixel.

L'inventario Drive verifica la radice prima della scansione e ricontrolla alla fine identità, disponibilità e posizione delle cartelle attraversate. Un elenco vuoto da solo non dimostra che la cartella esista ancora. Il controllo aggiunge una richiesta per cartella più una per la radice e non rende atomica la scansione rispetto a modifiche concorrenti.

Il download dispone di un protocollo riprendibile, di uno stage privato verificato con SHA-256 e di coordinatori per nuovi file e recupero di file già pubblicati. La build debug collega un percorso sperimentale, da usare esclusivamente con cartelle di prova, e segnala le operazioni interrotte. L'utente ha riferito una prova riuscita di un file sul Pixel; i test automatici simulano rete e canali Android e restano necessarie prove reali di interruzione, ripresa e concorrenza. Manca una garanzia generale di pubblicazione SAF condizionale: in una [versione del provider filesystem AOSP](https://android.googlesource.com/platform/frameworks/base/+/ef7605be2ebbaab97e65ff7597b0ca21fb6df7e3/core/java/com/android/internal/content/FileSystemProvider.java) la scelta del nome e la rinomina sono separate, quindi una creazione concorrente può intervenire fra le due. Non assumere che la stessa implementazione sia presente sul Pixel né che tutti i provider offrano le stesse garanzie.

Il coordinatore `SqliteNewFilePublication` sperimenta la creazione esclusiva al nome finale e l'aggiunta senza troncamento, con registro e recupero conservativo. È verificato solo con un provider simulato che implementa tali garanzie; non esiste ancora un'implementazione Android che le garantisca. Una copia parziale potrebbe essere visibile durante il trasferimento: non collegarlo al contratto `DownloadStage`, che richiede pubblicazione atomica, né presentarlo come funzione pronta prima di risolvere questa differenza e le prove di interferenza del provider reale.

La documentazione di [`DocumentsContract.createDocument`](https://developer.android.com/reference/android/provider/DocumentsContract#createDocument(android.content.ContentResolver,%20android.net.Uri,%20java.lang.String,%20java.lang.String)) descrive la creazione di un nuovo documento, ma non specifica una garanzia generale di creazione esclusiva con il nome esatto. In una [revisione AOSP del provider filesystem](https://android.googlesource.com/platform/frameworks/base/+/01cd624ac1c185acef0ce51d4e5d65e7095c3692/core/java/com/android/internal/content/FileSystemProvider.java) l'implementazione sceglie un nome disponibile e usa `createNewFile`; può quindi scegliere un nome differente. Questa evidenza non stabilisce il comportamento del provider installato sul Pixel né degli altri provider SAF. La diagnostica sperimentale rifiuta nomi o URI diversi e lascia eventuali risultati incerti per verifica manuale; servono ancora garanzie sulla concorrenza durante la scrittura.

Dopo aver calcolato l'anteprima, l'azione sperimentale «Riconosci file già identici» ripete le scansioni e registra solo nuove corrispondenze verificate nello storico SQLite, senza modificare file. È utile anche dopo aver ricreato una coppia; documenti Google non supportati o scansioni incomplete interrompono l'azione. L'utente ha riferito il riconoscimento di un file identico sul Pixel con Drive reale; gli altri casi sono coperti da test simulati e richiedono ulteriori prove reali. Le eliminazioni restano disattivate.

Le build Android di debug includono nell'anteprima una diagnostica facoltativa «Verifica compatibilità download». Esegue la scansione della cartella locale e, su un file di prova scelto dall'utente, prova ad aprire senza troncamento un descrittore in aggiunta senza scrivere contenuti; confronta il file prima e dopo. Il controllo è limitato al provider di archiviazione esterna di sistema con permesso persistente. Un esito positivo riguarda solo quella prova e non garantisce pubblicazione atomica, stabilità dell'identità o ripresa dopo arresto. Per contenere tempo e dati letti usare una cartella di prova piccola.

Per verificare le due fasi del download sul Pixel, consulta il nome dell'APK in [stato del progetto](../PROJECT_STATUS.md#ultima-prova-e-build).

Per la prova di download nella cartella della coppia, usa una cartella locale vuota e una cartella Drive dedicate, senza dati personali. Metti su Drive piccoli file assenti sul telefono, seleziona la coppia e calcola l'anteprima; scegli «Scarica per prova» o «Scarica tutti i file disponibili per prova», conferma e mantieni l'app in primo piano. La nuova build sperimentale crea anche le sottocartelle necessarie ai file: questa funzione richiede ancora verifica sul Pixel. Controlla contenuti e nuova anteprima, senza modificare i file con altre app durante la prova. Se si interrompe, ricalcola l'anteprima e segui le indicazioni sulle operazioni pendenti; una creazione incerta richiede controllo manuale. Un esito positivo non dimostra sicurezza in caso di concorrenza o arresto improvviso.

1. In una coppia di prova bidirezionale o Drive → telefono, aggiungi su Drive un piccolo file assente sul telefono. Ricalcola l'anteprima e premi «Prova download». Il messaggio atteso è «Download di prova verificato». L'app verifica il contenuto nella cache privata e la cartella della coppia resta intatta.
2. Nella stessa schermata premi «Prova scrittura in cartella di test» e scegli una cartella locale vuota, separata dalla coppia. Il risultato atteso è «Prova di scrittura e ripresa riuscita». La prova usa un registro isolato, verifica che una discordanza di identità faccia rifiutare la scrittura, poi completa il file di prova. Il file generato può essere rimosso a mano.

Sul Pixel dell'utente la prova su un file locale ha riportato «Accesso in aggiunta non disponibile»: il risultato non identifica la causa e riguarda questa specifica tecnica di riapertura, non tutte le possibilità di scrittura SAF. Non attivare il metodo sulla base delle sole simulazioni; progettare e verificare un'alternativa, conservando il comportamento prudente in caso di collisioni e interruzioni.

Il pulsante sperimentale «Carica tutti i file disponibili» carica in sequenza i file nuovi idonei, anche nelle sottocartelle, creando se necessario le cartelle Drive. Si ferma al primo errore o alla perdita della rete consentita; per riprendere occorre ricalcolare l'anteprima. Una prova delle sottocartelle sul Pixel è riuscita; un successivo upload ha mostrato un errore tecnico non riproducibile e il recupero è riuscito al secondo tentativo. La creazione concorrente di elementi omonimi da un altro client può causare duplicati prima del rilevamento.

La lista delle coppie può mostrare l'ultimo caricamento manuale o la creazione manuale di cartelle: data, conteggio verificato e categoria di interruzione. Se l'app viene chiusa prima della registrazione finale, lo stato avviato resta incerto. Questi riepiloghi sono indicazioni non critiche in `shared_preferences`: non contengono nomi di file, errori grezzi o credenziali e non sono usati dallo storico di sincronizzazione. La rimozione o modifica sostanziale della coppia rimuove il relativo riepilogo, se possibile. La funzione richiede ancora verifica sul Pixel.

L'anteprima offre separatamente la creazione su Drive delle cartelle locali vuote quando la direzione lo consente. Prima della creazione l'app verifica che la cartella locale sia ancora presente e vuota; errori, rete vietata e collisioni fermano l'operazione. L'utente ha riferito esito positivo della prova raggruppata che comprendeva questa funzione, senza dettagli separati sui singoli sottocasi. La funzione è sperimentale: le cartelle vuote su Drive non vengono ancora create sul telefono e le eliminazioni di cartelle non vengono propagate.

La percentuale del file corrente riflette i blocchi confermati da Drive; la verifica finale può continuare anche dopo il 100%. Per un nuovo file con sessione scaduta, il coordinatore tenta la riconciliazione e, se necessario, una nuova sessione con lo stesso ID riservato. La ripresa di sessioni scadute è stata verificata con simulazioni e richiede ancora prove con Drive reale.

Durante il caricamento manuale l'attività Android richiede che lo schermo rimanga acceso finché l'app è visibile e rilascia la richiesta al termine. Un blocco manuale o il passaggio in background interrompono ancora l'operazione: rientrare nell'app e ricalcolare l'anteprima. Le prove background descritte sotto sono separate e non costituiscono uno scheduler periodico. Le etichette delle cartelle sono solo descrittive: le coppie esistenti senza nome Drive conservano l'identificativo e possono acquisire un nome riselezionando la stessa cartella.

Per la futura esecuzione periodica, `BackgroundSyncRunner` coordina configurazione, blocco, autorizzazione non interattiva e policy di rete tramite interfacce; è verificato solo con simulazioni e non è collegato a uno scheduler o agli endpoint reali. Il runner ascolta le variazioni di rete e invalida permanentemente l'esecuzione se riceve uno stato vietato o perde il monitoraggio. L'esecutore deve anche interrompere attivamente le richieste in corso: il controllo del permesso non basta e Android può notificare i cambiamenti in ritardo. L'attuale `attemptLightweightAuthentication` di Google può mostrare interfaccia su Android e non va usato come garanzia di accesso silenzioso ([documentazione Google Sign-In](https://pub.dev/documentation/google_sign_in/latest/google_sign_in/GoogleSignIn/attemptLightweightAuthentication.html)); serve un adattatore che verifichi l'identità dell'account e fallisca senza interazione se l'autorizzazione non è disponibile.

L'interfaccia salva le impostazioni acquisendo il blocco globale delle sincronizzazioni e confrontando la configurazione letta con quella corrente: se il blocco è occupato o i dati sono cambiati, il salvataggio viene rifiutato. Questa protezione richiede che tutti i futuri processi e punti di scrittura usino lo stesso blocco; non sostituisce la gestione delle richieste di rete in corso. Il runner presta un ambito del blocco a operazioni sequenziali della stessa coppia e attende il rilascio dei prestiti prima di lasciare il blocco originale. Un upload è stato verificato con componenti simulati. I ponti Android sperimentali di download e creazione cartelle possono usare il blocco prestato, controllandone la validità prima delle operazioni native; i test usano canali simulati e non verificano ancora il funzionamento nel worker o sul Pixel.

Per l'accesso Android senza interazione, [AuthorizationRequest.Builder.setAccount](https://developers.google.com/android/reference/com/google/android/gms/auth/api/identity/AuthorizationRequest.Builder) consente di specificare un account; [AuthorizationClient](https://developer.android.com/identity/authorization) può richiedere un'azione dell'utente, che il worker segnala senza avviare interfacce. Un token Drive non identifica da solo l'account selezionato: il coordinatore verifica l'identificativo `sub` secondo [OpenID Connect](https://developers.google.com/identity/openid-connect/openid-connect) e lo confronta con la coppia. Nome o email da soli non sono una verifica sufficiente. L'accesso silenzioso è usato nelle prove background sperimentali; rinnovo e scadenza richiedono ulteriori verifiche sul dispositivo.

Il componente `BackgroundGoogleAuthorization` prepara tale verifica: riceve un'autorizzazione non interattiva tramite una porta, legge il documento di discovery Google, accetta soltanto l'endpoint HTTPS Google previsto e confronta il `sub` restituito con l'ID della coppia. Il token è tenuto in memoria, non viene messo negli URL e viene rilasciato con la sessione; risposte errate, redirect e identità diverse impediscono l'accesso. `BackgroundDriveAuth` espone l'account verificato ai trasferimenti senza abilitare l'accesso interattivo. Sono testati con HTTP e credenziali simulati e non sono collegati all'app. Serve ancora verificare e collegare la sorgente Android, usare un client che interrompa attivamente le richieste al cambio di rete e verificare credenziali e rinnovo sul Pixel. Se il consenso o gli scope non sono disponibili, il worker dovrà attendere l'intervento dell'utente, senza aprire interfacce autonomamente.

Il coordinatore trasmette all'autorizzazione il controllo di rete e cancellazione, che rimane negato dopo una transizione vietata anche se la rete torna consentita. La sorgente Android controlla il permesso prima e dopo la lettura dell'account e dopo la risposta nativa; il verificatore lo usa anche durante discovery e userinfo. Un test con `PolicyHttpClient` verifica l'annullamento di una richiesta d'identità simulata già in corso. Il futuro worker dovrà utilizzare quel client nella composizione reale: la richiesta interna di Google Identity, una volta avviata, non è cancellabile da questo codice e il ritardo delle notifiche Android resta un limite.

Per preparare un engine Android senza attività, `AndroidRuntimePlugin` fornisce i canali di blocco e rete usando il contesto applicativo. La lettura SAF con permessi già persistenti usa `HeadlessSafReadPlugin` e lo stesso gestore di scansione e lettura dell'attività; il selettore rimane nell'interfaccia. `BackgroundEnginePlugins.register` registra i tre ponti applicativi (runtime, lettura SAF e Google Identity), mentre i plugin Flutter ordinari devono essere disponibili nell'engine. `PlatformServices.androidBackground` compone i servizi di lettura con un'autenticazione già verificata. Non è uno scheduler: scritture SAF e download sperimentali non sono esposti tramite questo canale e nessun worker è ancora collegato. Il comportamento headless e i canali nativi richiedono verifica su Android reale.

È stato preparato un ponte Android per richiedere senza interfaccia gli scope Drive e OpenID a un account specifico tramite Google Identity. L'email usata come indicazione viene conservata nell'archivio sicuro al successivo accesso interattivo; le coppie già esistenti non vengono migrate automaticamente e l'identità va comunque verificata tramite `sub`. Se il risultato richiede consenso, il ponte restituisce assenza di autorizzazione senza avviare il `PendingIntent`. Il ponte è registrato nell'engine dell'attività; un futuro engine headless dovrà registrarlo esplicitamente. Non è collegato a un worker, non gestisce rinnovo o scadenza del token e non garantisce l'interruzione di una richiesta interna di Google Identity se la rete cambia: verificare questi aspetti prima dell'attivazione. Test Dart con canali simulati; il comportamento effettivo richiede prova sul Pixel.

Un token rifiutato con HTTP 401 durante la verifica di identità invalida l'autorizzazione e richiede a Google Identity di rimuoverlo dalla cache tramite [`clearToken`](https://developers.google.com/android/reference/com/google/android/gms/auth/api/identity/AuthorizationClient#clearToken(com.google.android.gms.auth.api.identity.ClearTokenRequest)). Per i trasferimenti, `BackgroundDriveCredentialClient` effettua la stessa invalidazione su 401 senza ripetere la richiesta, lasciando al registro il recupero di eventuali scritture incerte; risposte 403 non invalidano automaticamente il token. Il futuro worker dovrà comporre esplicitamente questo client con il client che applica la policy di rete. Una successiva esecuzione potrà richiedere un nuovo token senza interfaccia, ma la riuscita e il comportamento se la pulizia della cache fallisce richiedono prova sul Pixel. Non si presume una scadenza calcolata dall'ora di acquisizione: Google Identity può restituire un token già in cache.

La dipendenza nativa `play-services-auth` 21.6.0 è esplicitata nel modulo Android ed è la stessa versione usata da `google_sign_in_android` 7.2.19; non viene aggiunta alcuna dipendenza Dart. Google Play Services è specifico di Android: le altre piattaforme richiedono un'implementazione distinta della porta di autorizzazione e non sono abilitate da questo ponte.

Un'opzione da valutare per Android è WorkManager: le attività periodiche hanno un intervallo minimo di 15 minuti e possono essere ritardate dal sistema ([PeriodicWorkRequest](https://developer.android.com/reference/androidx/work/PeriodicWorkRequest)). Il vincolo `UNMETERED` indica una rete non a consumo, non necessariamente Wi-Fi: la policy dell'app va ricontrollata anche durante il lavoro ([NetworkType](https://developer.android.com/reference/androidx/work/NetworkType)). Il pacchetto Flutter [workmanager](https://pub.dev/packages/workmanager) dichiara Android, iOS e macOS, con supporto Linux e web sperimentale; Windows richiederebbe un'alternativa. Non è stato aggiunto come dipendenza né attivato nell'app.

L'utente riferisce esito positivo della prova sul Pixel della build con gestione del display ed etichette; non ha specificato separatamente il risultato di ogni sottocaso. Lo [stato del progetto](../PROJECT_STATUS.md) distingue le prove effettuate dalle funzionalità ancora mancanti.

Il pianificatore descrive le regole della sincronizzazione futura, comprese eliminazioni e conflitti, che non sono ancora collegate ai trasferimenti reali. La policy della coppia prevale su quella generale; reti sconosciute o VPN non classificabili sono negate. L'anteprima e la prova di upload interrompono le richieste Drive al cambio di rete rilevato, ma Android può notificare la variazione in ritardo: la limitazione e la nuova gestione nell'anteprima vanno verificate sul dispositivo.

Alla prima sincronizzazione, file diversi con lo stesso percorso sono segnalati come conflitto e conservati su entrambi i lati. Dopo una base comune verificata, il pianificatore bidirezionale sceglie la versione più recente; nelle direzioni a senso unico segnala conflitto se la copia più recente è sulla destinazione, anziché sovrascriverla o trasferire nella direzione opposta. Segnala inoltre come conflitto una modifica del contenuto o un'eliminazione avvenuta soltanto sulla destinazione; una variazione della sola data con contenuti ancora uguali non è un conflitto. Storici incompleti o divergenti non autorizzano operazioni distruttive ambigue. Il motore simulato non registra file ignorati o diversi come base comune e ricontrolla contenuto e data prima di una modifica. I controlli del motore preliminare prima e dopo una modifica non sostituiscono operazioni condizionali o atomiche: non abilitare scritture e cancellazioni reali tramite quel motore finché non esistono garanzie e recupero adeguati.

Prima di registrare file identici, l'adattatore Drive controlla sotto il blocco il registro SQLite degli upload pendenti per coppia e percorso, anche se l'impronta è cambiata, e le prenotazioni nell'archivio sicuro per l'impronta corrente. Un upload pendente impedisce il salvataggio finché non viene riconciliato. La migrazione allo schema 9 non può ricostruire il registro delle prenotazioni create in precedenza: per queste resta disponibile il solo controllo dell'impronta corrente. La verifica aggiunge richieste per le cartelle genitrici e non impedisce modifiche concorrenti esterne all'app.

Dallo schema 10 il registro conserva anche la data della versione locale originale. «Verifica caricamento» può riconciliare un upload già comparso su Drive anche se la sorgente è stata modificata, verificando l'ID riservato, l'impronta originale, la cartella e la presenza stabile del file locale prima di registrare la base comune. Non modifica i file; occorre ricalcolare l'anteprima. Le operazioni migrate dallo schema 9 non hanno la data originale e non sono automaticamente recuperabili in questo modo; restano esclusi anche file locali mancanti o upload non ancora completati. Le verifiche ripetute non sono atomiche rispetto a modifiche esterne, e il percorso richiede prove reali sul Pixel.

Per gli aggiornamenti di file Drive esistenti, il protocollo sperimentale rifiuta attualmente la sostituzione. La [documentazione di `files.update`](https://developers.google.com/workspace/drive/api/reference/rest/v3/files/update) e la [guida ai caricamenti riprendibili](https://developers.google.com/workspace/drive/api/guides/manage-uploads) descrivono l'aggiornamento e le sessioni, ma nella revisione del 9 dicembre 2026 non è stata individuata una garanzia esplicita che una precondizione sulla versione rimanga valida fino al completamento dell'upload riprendibile. La [corrispondenza tra API v2 e v3](https://developers.google.com/workspace/drive/api/guides/v2-to-v3-reference) indica inoltre che `etag` non è un campo `files.list` nella v3. Non dedurre da questo che un'intestazione HTTP non sia supportata: prima di abilitare sostituzioni occorrono una garanzia pertinente al punto effettivo di commit, prove con modifiche concorrenti e recupero dopo risposte perse. Una scansione seguita da PATCH senza precondizioni non basta.

La documentazione del server Drive MCP descrive una [precondizione `etag` per `upload_file_revision`](https://developers.google.com/workspace/drive/api/reference/mcp/tools_list/upload_file_revision), ma è un'interfaccia distinta: riceve il contenuto nella richiesta e Google la documenta per agenti, con [configurazione OAuth dedicata](https://developers.google.com/workspace/drive/api/guides/configure-mcp-server). Non dimostra le garanzie dell'upload REST riprendibile né risolve automaticamente trasferimenti grandi, ripresa o uso senza agenti. Non è integrata nell'app; eventuali alternative richiedono una valutazione esplicita di accesso, limiti, recupero e prove di concorrenza.

Le eliminazioni reali non sono ancora abilitate. La [guida Drive su cestino ed eliminazione](https://developers.google.com/workspace/drive/api/guides/delete) distingue il cestino dalla cancellazione permanente e segnala che l'eliminazione di una cartella può coinvolgere i suoi discendenti. Prima di propagare eliminazioni occorre definire il comportamento di recupero, verificare una precondizione applicabile alla versione al momento della mutazione e provare concorrenza, permessi, cartelle e risposte perse. La documentazione esaminata non ha chiarito tale precondizione: non assumere che un controllo precedente o le garanzie di un altro prodotto Google siano sufficienti.

## Compatibilità delle dipendenze

La tabella indica il supporto dichiarato dalle librerie, non piattaforme già implementate o testate dall'app. L'MVP rimane Android.

| Componente | Stato e portabilità |
| --- | --- |
| Filesystem e selezione cartelle | L'adattatore attuale usa SAF Android; iOS e desktop richiederanno adattatori e permessi propri dietro le stesse porte. |
| [google_sign_in](https://pub.dev/packages/google_sign_in) | Supporta Android, iOS e macOS; Windows e Linux richiederanno un diverso adattatore OAuth. |
| [sqflite](https://pub.dev/packages/sqflite) | SQLite nativo su Android, iOS e macOS; Windows e Linux possono usare l'adattatore `sqflite_common_ffi`, da integrare e verificare in futuro. |
| [shared_preferences](https://pub.dev/packages/shared_preferences) | Supporta le cinque piattaforme previste, ma è destinato solo a impostazioni non critiche; non garantisce la durabilità richiesta dallo storico. |
| [flutter_secure_storage](https://pub.dev/packages/flutter_secure_storage) | Supporta le cinque piattaforme previste; chiavi, portachiavi e requisiti di sistema vanno verificati separatamente per ogni porting. |
| Rete e background | Monitor rete attuale Android; schedulazione periodica ancora da implementare. Le altre piattaforme richiederanno adattatori e rispettivi vincoli di sistema. |
| HTTP e impronte | `http` e `crypto` sono usati dalla logica Dart; autenticazione e accesso alle risorse rimangono separati. |

## Configurazione Google Cloud

Seguire la [guida Google Cloud e OAuth](GOOGLE_CLOUD_SETUP.md), che distingue lo stato noto dai passaggi manuali e riporta i collegamenti diretti alla console e alla documentazione ufficiale. L'app richiede accesso Drive ampio; accesso interattivo e primo caricamento sono stati provati dall'utente sul dispositivo.

## Primo caricamento di prova

Usare una cartella locale dedicata con un piccolo file non vuoto e una cartella Drive di prova vuota. Disattivare i dati mobili sul telefono per questa prima verifica. Configurare OAuth come sopra, avviare l'app, aggiungere una coppia selezionando le due cartelle e scegliere «Dal telefono a Drive» o «Bidirezionale». Aprire l'anteprima, accedere con Google e scegliere «Carica / riprendi» accanto al file direttamente nella cartella locale selezionata. Tenere l'app aperta e il telefono attivo. Verificare su Google Drive nome e contenuto del file. L'app non sostituisce intenzionalmente file esistenti; una creazione contemporanea con lo stesso nome da un altro client può causare duplicati e viene segnalata. Il test non comprende sottocartelle, download, eliminazioni o attività in background. Anche il caricamento di un file vuoto è stato provato sul dispositivo. La scelta «Bidirezionale» non abilita ancora la sincronizzazione completa in entrambe le direzioni.

## Analisi, test e build

La build debug include, negli strumenti di diagnostica dell'anteprima, tre prove in background **su richiesta**: nuovi caricamenti; nuovi file nelle direzioni consentite; oppure nuovi file e, con consenso separato, creazione su Drive delle cartelle locali vuote. Quest'ultima verifica ancora la cartella locale e l'identità della destinazione prima di creare; non crea sul telefono le cartelle vuote presenti solo su Drive. Usare esclusivamente cartelle dedicate ai test e accedere prima a Google dalla stessa coppia. La prova affida ad Android un job non periodico e può essere interrotta dagli stessi strumenti; Android può differirne l'avvio o ritentarlo. Un download interrotto può lasciare un file visibile: il job può tentare la ripresa di una singola operazione riconoscibile, mentre creazioni incerte, altri registri pendenti o verifiche fallite richiedono controllo manuale dall'anteprima. Gli aggiornamenti e le eliminazioni non sono eseguiti. La policy di rete effettiva è verificata dal job. La lista delle coppie mostra il risultato e se Android ha ancora in attesa o in corso la prova; «Aggiorna stato» rilegge questi dati. Un errore prima dell'avvio Dart può non essere visibile. L'utente riferisce che nella prova sul Pixel con nuovi file e cartella vuota i file sono stati trasferiti, la cartella è stata creata su Drive e l'anteprima successiva era vuota; non ha riferito una prova di ripresa dopo interruzione. SAF non garantisce pubblicazione atomica rispetto ad altre app. La pianificazione usa [JobScheduler](https://developer.android.com/reference/android/app/job/JobScheduler); pianificare di nuovo lo stesso ID può interrompere un job già attivo, quindi la diagnostica rifiuta una nuova richiesta finché quel job è presente.

Con Flutter e Android SDK installati: `flutter pub get`, `flutter analyze`, `flutter test`, quindi `flutter build apk --debug --dart-define=GOOGLE_WEB_CLIENT_ID=<id-client-web>`.

Con Docker Desktop avviato, `docker compose run --rm flutter` esegue analisi e test; `docker compose run --rm android` crea una build debug senza ID web incorporato, configurabile nell'app. L'APK è prodotto in `build/app/outputs/flutter-apk/app-debug.apk`. I volumi Docker conservano le cache delle dipendenze; per provare l'interfaccia e i permessi serve un dispositivo o emulatore Android. Per incorporare l'ID web nella build vedere la [guida OAuth](GOOGLE_CLOUD_SETUP.md#9-configurazione-flutter-già-presente).

Compose conserva il keystore di debug nel volume `android_debug`; eliminare il volume comporta la rigenerazione della chiave e richiede una nuova configurazione OAuth. La [guida OAuth](GOOGLE_CLOUD_SETUP.md#verifica-del-certificato-nel-container-docker) spiega come verificare l'impronta.

## Roadmap

La visione futura e l'audit degli accoppiamenti del progetto sono in [ROADMAP.md](../ROADMAP.md). Le istruzioni operative sono in [AGENTS.md](../AGENTS.md) e lo stato di ripresa in [PROJECT_STATUS.md](../PROJECT_STATUS.md).

## Lavoro ancora necessario

- Completare la gestione dei permessi revocati e la pulizia dello storico delle coppie eliminate o riconfigurate.
- Collegare e completare le scansioni ricorsive, gli archivi reali, i trasferimenti riprendibili e lo storico persistente; gestire le cartelle vuote e segnalare i documenti nativi Google.
- Applicare le politiche di rete durante i trasferimenti, pianificare il lavoro periodico Android e mostrare avanzamento, errori e conflitti.
- Verificare accesso Google, selezione cartelle e sincronizzazione su dispositivo reale; implementare e provare separatamente l'accesso ai file e il background su iOS/macOS.

Le sessioni di upload sono progettate per essere conservate cifrate tramite l'archivio sicuro della piattaforma. Su Android il backup automatico dell'app è disabilitato per evitare il ripristino di dati cifrati senza la chiave originale; configurazioni e stato non vengono quindi ripristinati automaticamente su un altro dispositivo. Non inserire credenziali, keystore o token nel repository.



## Trasferimento su un altro computer

Copiare l'intera cartella del progetto, inclusa `.git` e ogni modifica non ancora committata. Installare Docker Desktop sul nuovo computer. Le immagini e i volumi possono essere ricreati scaricandoli, oppure esportati per evitare nuovi download. Attendere che le build siano terminate prima di copiare i volumi.

In PowerShell, creare una cartella di backup esterna al progetto e salvare l'immagine e i volumi (controllare i nomi effettivi con `docker volume ls`):

```powershell
$backupDir = 'C:\DriveSyncBackup'
New-Item -ItemType Directory -Force -Path $backupDir | Out-Null
docker save -o "$backupDir\flutter-image.tar" ghcr.io/cirruslabs/flutter:stable
$volumes = @('drivesync_pub_cache', 'drivesync_gradle_cache', 'drivesync_android_sdk', 'drivesync_android_debug')
foreach ($volume in $volumes) {
  docker run --rm --mount "type=volume,src=$volume,dst=/data,readonly" --mount "type=bind,src=$backupDir,dst=/backup" ghcr.io/cirruslabs/flutter:stable tar -czf "/backup/$volume.tar.gz" -C /data .
}
```

Sul nuovo computer, copiare la cartella di backup e, dopo aver verificato che i volumi di destinazione non esistano o siano vuoti, importarli:

```powershell
$backupDir = 'C:\DriveSyncBackup'
docker load -i "$backupDir\flutter-image.tar"
$volumes = @('drivesync_pub_cache', 'drivesync_gradle_cache', 'drivesync_android_sdk', 'drivesync_android_debug')
foreach ($volume in $volumes) {
  docker volume create $volume
  docker run --rm --mount "type=volume,src=$volume,dst=/data" --mount "type=bind,src=$backupDir,dst=/backup,readonly" ghcr.io/cirruslabs/flutter:stable tar -xzf "/backup/$volume.tar.gz" -C /data
}
```

Il volume `android_debug` contiene la chiave di firma: proteggere il backup. Questa procedura trasferisce le cache Docker, non le credenziali o le configurazioni Google Cloud, che vanno conservate separatamente. Trasferire volumi tra sistemi con architetture CPU diverse può richiedere il riscaricamento delle dipendenze appropriate.
## Verifica del blocco fra processi

Il blocco Android usa un file privato condiviso dai processi collaboranti. Non eliminare o sostituire tale file mentre l'app è in esecuzione. Il test seguente verifica esclusione e rilascio dopo terminazione su JVM Linux nel container; non sostituisce una prova su Android:

```sh
docker compose run --rm android sh -c 'mkdir -p build/native-lock-test && javac -d build/native-lock-test android/app/src/main/java/it/drivesync/drivesync/ProcessFileLock.java test/native/ProcessFileLockHarness.java && java -cp build/native-lock-test ProcessFileLockHarness'
```

Il blocco non protegge da modifiche di altre app né riconcilia richieste remote già inviate; un proprietario abbandonato in un processo ancora attivo non viene fatto scadere automaticamente.

La preparazione del blocco da aggiungere a un download parziale ha anche un test JVM indipendente da Android:

```sh
docker compose run --rm android sh -c 'mkdir -p build/native-append-test && javac -d build/native-append-test android/app/src/main/java/it/drivesync/drivesync/AppendPrefix.java test/native/AppendPrefixHarness.java && java -cp build/native-append-test AppendPrefixHarness'
```

Il test confronta prefissi e letture incomplete senza scrivere sulla destinazione; non verifica i descrittori SAF, le modifiche concorrenti o il comportamento sul dispositivo.

Il confronto degli elenchi locali ha un test JVM senza dipendenze Android:

```sh
docker compose run --rm android sh -c 'mkdir -p build/native-listing-test && javac -d build/native-listing-test android/app/src/main/java/it/drivesync/drivesync/DirectoryListing.java test/native/DirectoryListingHarness.java && java -cp build/native-listing-test DirectoryListingHarness'
```

Il test copre cambi d'ordine, aggiunte, rimozioni, rinomine, sostituzioni, tipi diversi e duplicati. Non esegue le query SAF né sostituisce le prove con provider reali.

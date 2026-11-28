# Roadmap e architettura di DriveSync

## Visione

DriveSync punta nel lungo periodo a diventare un'app universale di sincronizzazione multipiattaforma, con coppie di archivi locali o cloud. La visione comprende storage locale–locale, locale–cloud e cloud–cloud; USB, HDD e SSD; avvio alla connessione di un dispositivo; modalità backup, mirror, bidirezionale e move; provider cloud aggiuntivi. La semantica precisa delle modalità future, in particolare cancellazioni e spostamenti, verrà concordata prima della loro implementazione.

## Priorità attuale: MVP Android ↔ Google Drive

Completare e verificare prima la sincronizzazione Android/Drive richiesta: accesso e selezione cartelle, tre direzioni, rete e roaming per coppia con fallback globale, sincronizzazione manuale e periodica, trasferimenti recuperabili, conflitti, eliminazioni e storico affidabile. Le prove con Drive e Pixel reali richiedono la [configurazione OAuth personale](docs/GOOGLE_CLOUD_SETUP.md). L'app non è ancora pronta per sincronizzare file reali: vedere `PROJECT_STATUS.md` per lo stato aggiornato.

## Obiettivo futuro: cartella Download su Android

L'utente desidera poter copiare su Drive anche i file dell'intera cartella Download. Il selettore SAF attuale non consente di concedere accesso alla cartella Download principale su Android 11 e successivi; una sottocartella eventualmente selezionabile non comprende i file salvati direttamente in Download. Vedere le [restrizioni Android](https://developer.android.com/training/data-storage/shared/documents-files#access-restrictions).

Valutare in seguito un adattatore Android per l'accesso all'archiviazione condivisa: confrontare le alternative disponibili e, se necessaria, l'autorizzazione esplicita [accesso a tutti i file](https://developer.android.com/training/data-storage/manage-all-files). Questa concede accesso più ampio e non elimina le restrizioni sulle cartelle private delle altre app; il selettore SAF conserva comunque i propri limiti. In caso di futura pubblicazione su Google Play, verificare i requisiti aggiornati e l'eventuale dichiarazione e approvazione previste dalla [policy Google Play](https://support.google.com/googleplay/android-developer/answer/10467955).

Prima di implementare: definire con l'utente le regole della modalità backup, soprattutto la conservazione su Drive dei file eliminati dal telefono; isolare l'accesso Android dietro le porte di storage; gestire permessi mancanti o revocati senza interpretare scansioni incomplete come eliminazioni; testare trasferimenti, ripresa e modifiche concorrenti sul Pixel. L'accesso esteso non è attualmente implementato né richiesto dall'app.

## Valutazione dell'architettura attuale

La direzione è **parzialmente compatibile** con la visione: il pianificatore usa modelli Dart e il contratto `FileStore` non dipende direttamente da Android o dagli SDK Google. I confini introdotti per filesystem, rete, autenticazione e segreti aiutano a sostituire gli adattatori. Queste basi non costituiscono ancora un motore universale completo.

Gli accoppiamenti e i limiti da affrontare prima di ampliare lo scope sono:

- **Due lati con ruoli fissi:** `SyncEngine`, `SyncPlanner`, direzioni, azioni e storico parlano di `local`/`cloud`, upload/download e relative eliminazioni. Per locale–locale e cloud–cloud serviranno due endpoint generici e direzioni relative ad essi; i dati persistiti richiederanno una migrazione esplicita.
- **Anteprima legata a Drive:** `SyncPreview` usa tipi e inventario Drive; l'interfaccia e la composizione creano direttamente i servizi Google. Inventario, impronte e oggetti non supportati dovranno passare da contratti indipendenti dal provider prima di riutilizzare il flusso con altri archivi.
- **Configurazione specifica:** `FolderPair` memorizza URI SAF, ID cartella e account Drive. Una futura configurazione dovrà identificare provider, account e radice di ciascun endpoint senza perdere o reinterpretare le coppie Android/Drive esistenti.
- **Contratto storage incompleto:** `FileStore` offre scansione, lettura, scrittura ed eliminazione, ma non descrive ancora cartelle vuote, operazioni condizionali o atomiche, trasferimenti riprendibili, versioni/revisioni, capacità, permessi revocati e garanzie di recupero. Provider diversi possono non supportare le stesse operazioni. Non sostituire le verifiche di sicurezza con un'interfaccia che prometta garanzie inesistenti.
- **Rete, identità e dispositivi:** il controllo rete attuale presume che la sincronizzazione richieda una connessione; locale–locale non dovrebbe dipendervi. USB e dischi rimovibili richiederanno identità stabili, rilevamento connessione/disconnessione e gestione delle modifiche durante l'assenza; un percorso o punto di mount da solo potrebbe cambiare.
- **Impronte e metadati:** l'MVP confronta SHA-256 e date di modifica, ma provider e filesystem differiscono per disponibilità degli hash, precisione degli orologi, nomi, maiuscole/minuscole e file virtuali. Serviranno strategie esplicite per il confronto e i conflitti.
- **Persistenza e operazioni:** lo storico dispone di un adattatore SQLite transazionale con test di rollback e riapertura; integrazione Android, concorrenza e recupero devono essere verificati prima di attivare sincronizzazioni reali. `shared_preferences` resta inadatto come fonte critica per decisioni distruttive. Anche concorrenza, interruzioni e recupero di scritture/spostamenti richiedono verifiche specifiche.

## Passi successivi per rendere indipendenti locale e Drive

Questi passi sono preparatori alla visione futura: non abilitano da soli nuovi provider o modalità e non sostituiscono il completamento dell'MVP Android/Drive.

1. **Definire due endpoint neutri.** Rappresentare ogni lato con identità stabile del provider, eventuale account e identificativo opaco della radice. Evitare che il motore interpreti un URI Android o un ID Drive. Mantenere separati selezione, autorizzazione e accesso ai contenuti.
2. **Generalizzare inventari e capacità.** Esporre attraverso il contratto storage file, directory, versioni, limiti e voci non supportate. Dichiarare quali operazioni sono effettivamente disponibili, incluse scritture condizionali e atomiche, eliminazioni e ripresa; se una garanzia manca, fermarsi o segnalare il limite invece di simularla.
3. **Rendere neutri pianificatore e storico.** Sostituire progressivamente i ruoli fissi `local`/`cloud` e le azioni upload/download con riferimenti ai due lati e direzioni relative. Mantenere indipendenti le policy di rete: una coppia locale–locale non deve richiedere Internet.
4. **Separare l'anteprima dagli SDK.** Fare in modo che confronto, conflitti e piano operino su inventari neutri. Tradurre metadati, impronte, documenti Google e errori nell'adattatore Drive; conservare nell'interfaccia i nomi comprensibili all'utente.
5. **Migrare senza perdere identità o storico.** Versionare le configurazioni persistite e convertire esplicitamente le coppie Android/Drive esistenti nei due endpoint, preservando associazione dell'account, direzione, policy e storico verificato. In caso di dati ambigui o permessi non ripristinabili, sospendere e chiedere una nuova selezione senza interpretare l'assenza come eliminazione.
6. **Verificare prima di ampliare lo scope.** Eseguire i test di regressione dell'MVP e test del motore con due provider simulati, inclusi errori, collisioni e assenza di capacità. Solo successivamente progettare e implementare, su richiesta, adattatori desktop, dispositivi rimovibili e altre modalità.
## Evoluzione successiva all'MVP

1. Estrarre progressivamente un modello a due endpoint e un'interfaccia provider con capacità dichiarate, mantenendo Android/Drive funzionante e migrando in modo verificabile le configurazioni e lo storico.
2. Introdurre solo su richiesta gli adattatori locali e desktop necessari, poi altri provider cloud, ciascuno con test indipendenti e prove di interoperabilità. Autenticazione, accesso filesystem e processi in background richiederanno implementazioni specifiche per piattaforma.
3. Definire e verificare le modalità aggiuntive e il comportamento per dispositivi rimovibili, inclusi rimozione improvvisa, riconnessione, collisioni, permessi e recupero. La modalità move richiederà conferma della copia verificata prima di qualsiasi rimozione della sorgente.

Questa roadmap esprime la direzione, non autorizza l'implementazione anticipata di nuove modalità o piattaforme.

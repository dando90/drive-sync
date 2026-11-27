# Istruzioni del progetto DriveSync

## Obiettivo e piattaforme

- DriveSync è un'app Flutter per sincronizzare coppie di cartelle locali e Google Drive, con direzione bidirezionale, locale → Drive o Drive → locale per ogni coppia.
- Implementare e verificare **solo Android** per ora. Preparare l'architettura per futuri porting iOS, Windows, macOS ed eventualmente Linux, senza aggiungere implementazioni o complessità non necessarie prima che siano richieste.
- Il motore di sincronizzazione e le regole applicative devono restare indipendenti dal sistema operativo. Isolare selezione/accesso ai file, OAuth, rete, archivio sicuro, database e scheduler dietro interfacce; collocare gli adattatori nativi nella sezione di piattaforma.
- Prima di introdurre o sostituire dipendenze, verificare il supporto alle piattaforme previste e documentare limiti e alternative. `google_sign_in` attuale non supporta direttamente Windows/Linux: mantenere l'autenticazione sostituibile. Non affermare che i porting siano già funzionanti.

## Sicurezza e comportamento

- Le policy di rete sono per coppia, con fallback globale: solo Wi-Fi, dati senza roaming oppure dati anche in roaming. Rete sconosciuta o VPN non classificabile deve essere trattata prudentemente. Gestire cambi rete e interruzioni anche durante le richieste in corso; i controlli tra blocchi da soli non completano questo requisito.
- Prima sincronizzazione: conservare i file già presenti nella destinazione. In seguito, propagare le eliminazioni solo nella direzione configurata; bidirezionale in entrambi i sensi. Con modifiche concorrenti prevale la data più recente; in caso di eliminazione concorrente a modifica, conservare il contenuto e segnalare conflitto.
- Non dedurre eliminazioni da scansioni incomplete, permessi revocati, file Google nativi non supportati, errori o conflitti file/cartella. Evitare sovrascritture in presenza di dati cambiati durante la scansione. Registrare lo storico solo dopo successo e verifica.
- Usare un database transazionale per lo storico critico e le operazioni riprendibili. `shared_preferences` non garantisce durabilità per dati critici e non deve essere usato come fonte affidabile per decisioni distruttive. È ammesso per semplici preferenze non critiche.
- Sessioni di upload e token sono sensibili: conservarli nell'archivio sicuro della piattaforma; non inserirli in log, commit, documentazione o chat. Gestire in modo sicuro sessioni scadute e risposte perse per evitare duplicati. I documenti nativi Google non sono supportati nella prima versione e devono essere segnalati.
- Conservare i dati dell'utente: prima di eliminare, sostituire o spostare file reali verificare identità, stato e possibilità di ripresa. Non presentare componenti simulati o sperimentali come sincronizzazione funzionante.

## Lavoro e verifiche

- Leggere `PROJECT_STATUS.md` all'inizio di una sessione e aggiornarlo ai traguardi significativi o prima di un passaggio di consegne. Distinguere codice completato, testato con simulatori, verificato sul dispositivo e ancora mancante.
- Fare commit locali piccoli e coerenti su `main`, come richiesto dall'utente; non pubblicare su GitHub senza istruzioni. Escludere credenziali, keystore, cache, APK e file generati.
- Eseguire analisi e test mirati durante lo sviluppo; raggruppare le build Android ai traguardi significativi. Per la sincronizzazione servono test di conflitto, cancellazioni, errori, rete, ripresa, duplicati e scansioni incomplete, oltre a prove reali prima di dichiararla pronta.
- Docker Compose usa volumi persistenti per pub, Gradle, SDK Android e chiave debug. Non eliminare i volumi: la chiave di firma serve anche alla configurazione OAuth e agli aggiornamenti dell'APK.
- Non chiedere password, token, codici Google o client secret in chat. La configurazione Google Cloud e il consenso vengono eseguiti dall'utente; il client ID OAuth web è pubblico e può essere passato localmente alla build.
- La documentazione e le comunicazioni all'utente sono in italiano, salvo richiesta diversa.

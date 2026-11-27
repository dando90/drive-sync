# Roadmap e architettura di DriveSync

## Visione

DriveSync punta nel lungo periodo a diventare un'app universale di sincronizzazione multipiattaforma, con coppie di archivi locali o cloud. La visione comprende storage locale–locale, locale–cloud e cloud–cloud; USB, HDD e SSD; avvio alla connessione di un dispositivo; modalità backup, mirror, bidirezionale e move; provider cloud aggiuntivi. La semantica precisa delle modalità future, in particolare cancellazioni e spostamenti, verrà concordata prima della loro implementazione.

## Priorità attuale: MVP Android ↔ Google Drive

Completare e verificare prima la sincronizzazione Android/Drive richiesta: accesso e selezione cartelle, tre direzioni, rete e roaming per coppia con fallback globale, sincronizzazione manuale e periodica, trasferimenti recuperabili, conflitti, eliminazioni e storico affidabile. Le prove con Drive e Pixel reali richiedono la configurazione OAuth personale. L'app non è ancora pronta per sincronizzare file reali: vedere `PROJECT_STATUS.md` per lo stato aggiornato.

## Valutazione dell'architettura attuale

La direzione è **parzialmente compatibile** con la visione: il pianificatore usa modelli Dart e il contratto `FileStore` non dipende direttamente da Android o dagli SDK Google. I confini introdotti per filesystem, rete, autenticazione e segreti aiutano a sostituire gli adattatori. Queste basi non costituiscono ancora un motore universale completo.

Gli accoppiamenti e i limiti da affrontare prima di ampliare lo scope sono:

- **Due lati con ruoli fissi:** `SyncEngine`, `SyncPlanner`, direzioni, azioni e storico parlano di `local`/`cloud`, upload/download e relative eliminazioni. Per locale–locale e cloud–cloud serviranno due endpoint generici e direzioni relative ad essi; i dati persistiti richiederanno una migrazione esplicita.
- **Anteprima legata a Drive:** `SyncPreview` usa tipi e inventario Drive; l'interfaccia e la composizione creano direttamente i servizi Google. Inventario, impronte e oggetti non supportati dovranno passare da contratti indipendenti dal provider prima di riutilizzare il flusso con altri archivi.
- **Configurazione specifica:** `FolderPair` memorizza URI SAF, ID cartella e account Drive. Una futura configurazione dovrà identificare provider, account e radice di ciascun endpoint senza perdere o reinterpretare le coppie Android/Drive esistenti.
- **Contratto storage incompleto:** `FileStore` offre scansione, lettura, scrittura ed eliminazione, ma non descrive ancora cartelle vuote, operazioni condizionali o atomiche, trasferimenti riprendibili, versioni/revisioni, capacità, permessi revocati e garanzie di recupero. Provider diversi possono non supportare le stesse operazioni. Non sostituire le verifiche di sicurezza con un'interfaccia che prometta garanzie inesistenti.
- **Rete, identità e dispositivi:** il controllo rete attuale presume che la sincronizzazione richieda una connessione; locale–locale non dovrebbe dipendervi. USB e dischi rimovibili richiederanno identità stabili, rilevamento connessione/disconnessione e gestione delle modifiche durante l'assenza; un percorso o punto di mount da solo potrebbe cambiare.
- **Impronte e metadati:** l'MVP confronta SHA-256 e date di modifica, ma provider e filesystem differiscono per disponibilità degli hash, precisione degli orologi, nomi, maiuscole/minuscole e file virtuali. Serviranno strategie esplicite per il confronto e i conflitti.
- **Persistenza e operazioni:** lo storico sperimentale attuale usa `shared_preferences`, inadatto come fonte critica per decisioni distruttive. È prioritario un archivio transazionale prima di attivare sincronizzazioni reali. Anche concorrenza, interruzioni e recupero di scritture/spostamenti richiedono verifiche specifiche.

## Evoluzione successiva all'MVP

1. Estrarre progressivamente un modello a due endpoint e un'interfaccia provider con capacità dichiarate, mantenendo Android/Drive funzionante e migrando in modo verificabile le configurazioni e lo storico.
2. Introdurre solo su richiesta gli adattatori locali e desktop necessari, poi altri provider cloud, ciascuno con test indipendenti e prove di interoperabilità. Autenticazione, accesso filesystem e processi in background richiederanno implementazioni specifiche per piattaforma.
3. Definire e verificare le modalità aggiuntive e il comportamento per dispositivi rimovibili, inclusi rimozione improvvisa, riconnessione, collisioni, permessi e recupero. La modalità move richiederà conferma della copia verificata prima di qualsiasi rimozione della sorgente.

Questa roadmap esprime la direzione, non autorizza l'implementazione anticipata di nuove modalità o piattaforme.

# DriveSync

DriveSync è un prototipo Flutter per sincronizzare cartelle tra Android e Google Drive. Il progetto è pensato per evolvere verso più piattaforme e provider di archiviazione.

> **Stato: prototipo sperimentale.** La sincronizzazione completa non è ancora disponibile. Usare soltanto file e cartelle di prova, non dati importanti.

## Cosa funziona oggi

- Selezione di cartelle locali Android e cartelle Google Drive, con più coppie configurabili.
- Anteprima delle operazioni e preferenze di rete generali o per coppia.
- Caricamento manuale sperimentale dei file nuovi su Drive, singolarmente o in sequenza, anche nelle sottocartelle. Le prove sul Pixel sono riuscite; resta da chiarire un errore intermittente segnalato in una prova precedente.
- Nelle build debug, download sperimentale dei nuovi file e creazione delle cartelle necessarie sul telefono, anche in sequenza. Una prova raggruppata sul Pixel ha trasferito file in entrambe le direzioni, creato cartelle vuote e mostrato un'anteprima successiva senza operazioni.
- Creazione manuale sperimentale su Drive delle cartelle locali vuote rilevate nell'anteprima; una prova raggruppata sul Pixel è stata riferita come positiva.
- Riconoscimento manuale sperimentale dei file già identici nelle due cartelle: salva le corrispondenze senza modificare i file. L'utente ha riferito il riconoscimento di un file identico sul Pixel.
- Nelle build debug, prove in background avviate esplicitamente per i nuovi file e, con consenso separato, per creare su Drive le cartelle locali vuote. Nell'ultima prova sul Pixel i file sono stati trasferiti, la cartella vuota è stata creata e l'anteprima successiva non mostrava altre operazioni.

L'accesso a Drive richiede il consenso dell'utente allo scope completo `drive`, classificato da Google come limitato. La configurazione OAuth personale è descritta nella [guida Google Cloud](docs/GOOGLE_CLOUD_SETUP.md).

## Cosa manca

Le prove in background non sono ancora una sincronizzazione periodica e la creazione sul telefono delle cartelle vuote presenti solo su Drive non è inclusa nel job. La ripresa dei download dopo interruzioni e le modifiche concorrenti richiedono ulteriori verifiche sul dispositivo. Aggiornamento ed eliminazione dei file, sincronizzazione bidirezionale completa e attività periodiche in background non sono ancora disponibili. La scelta «Bidirezionale» nell'app non abilita ancora una sincronizzazione completa in entrambe le direzioni. Le funzioni progettate e i porting futuri sono descritti nella [roadmap](ROADMAP.md).

## Provare il progetto

Servono Flutter e Android SDK oppure Docker, un dispositivo o emulatore Android e una configurazione Google Cloud personale. L'APK debug può essere generato con `docker compose run --rm android` e si trova in `build/app/outputs/flutter-apk/app-debug.apk`.

Per configurazione, build, test e precauzioni della prima prova, consultare:

- [Guida allo sviluppo e al collaudo](docs/DEVELOPMENT.md)
- [Configurazione Google Cloud e OAuth](docs/GOOGLE_CLOUD_SETUP.md)
- [Roadmap e obiettivi multipiattaforma](ROADMAP.md)
- [Stato dettagliato del progetto](PROJECT_STATUS.md)

## Piattaforme

L'MVP viene sviluppato e verificato su Android. iOS, Windows, macOS e Linux sono obiettivi futuri e richiedono adattatori, build e verifiche specifici; non sono attualmente supportati.

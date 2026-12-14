# DriveSync

DriveSync è un prototipo Flutter per sincronizzare cartelle tra Android e Google Drive. Il progetto è pensato per evolvere verso più piattaforme e provider di archiviazione.

> **Stato: prototipo sperimentale.** La sincronizzazione completa non è ancora disponibile. Usare soltanto file e cartelle di prova, non dati importanti.

## Cosa funziona oggi

- Selezione di cartelle locali Android e cartelle Google Drive, con più coppie configurabili.
- Anteprima delle operazioni e preferenze di rete generali o per coppia.
- Caricamento manuale sperimentale dei file nuovi, uno alla volta o in sequenza, anche nelle sottocartelle. Le prove iniziali sul Pixel hanno avuto esito positivo; resta da indagare un errore intermittente segnalato durante un ulteriore caricamento.
- Creazione manuale sperimentale su Drive delle cartelle locali vuote rilevate nell'anteprima; la prova raggruppata sul Pixel è stata riferita come positiva.
- Riconoscimento manuale sperimentale dei file già identici nelle due cartelle: salva le corrispondenze senza modificare i file. Verificato con test simulati, non ancora sul Pixel.

L'accesso a Drive richiede il consenso dell'utente allo scope completo `drive`, classificato da Google come limitato. La configurazione OAuth personale è descritta nella [guida Google Cloud](docs/GOOGLE_CLOUD_SETUP.md).

## Cosa manca

Le build Android di debug includono una prova sperimentale di download di nuovi file, da usare solo con cartelle dedicate ai test. Una prova con un file su Pixel e Drive è riuscita; il download in sequenza e la creazione delle sottocartelle sono stati aggiunti successivamente e richiedono prove sul dispositivo, così come ripresa e concorrenza. Aggiornamento ed eliminazione dei file, sincronizzazione bidirezionale completa, propagazione delle cartelle vuote da Drive al telefono e attività periodiche in background non sono ancora disponibili. La scelta «Bidirezionale» nell'app non abilita ancora una sincronizzazione completa in entrambe le direzioni. Le funzioni progettate e i porting futuri sono descritti nella [roadmap](ROADMAP.md).

## Provare il progetto

Servono Flutter e Android SDK oppure Docker, un dispositivo o emulatore Android e una configurazione Google Cloud personale. L'APK debug può essere generato con `docker compose run --rm android` e si trova in `build/app/outputs/flutter-apk/app-debug.apk`.

Per configurazione, build, test e precauzioni della prima prova, consultare:

- [Guida allo sviluppo e al collaudo](docs/DEVELOPMENT.md)
- [Configurazione Google Cloud e OAuth](docs/GOOGLE_CLOUD_SETUP.md)
- [Roadmap e obiettivi multipiattaforma](ROADMAP.md)
- [Stato dettagliato del progetto](PROJECT_STATUS.md)

## Piattaforme

L'MVP viene sviluppato e verificato su Android. iOS, Windows, macOS e Linux sono obiettivi futuri e richiedono adattatori, build e verifiche specifici; non sono attualmente supportati.

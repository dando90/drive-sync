# DriveSync

> **Prototipo incompleto.** Non sincronizza ancora file. Non usare con dati reali fino al completamento e alla verifica delle funzioni di sincronizzazione.

DriveSync è un'app Flutter per la futura sincronizzazione di cartelle tra Android e Google Drive. Il progetto include i progetti Android e iOS generati, un selettore Android con permesso persistente e una scansione locale sperimentale in sola lettura, una schermata per consultare le cartelle Drive, il modello delle coppie, un motore di confronto e test con archivi simulati. Le coppie e le preferenze di rete sono salvate sul dispositivo. È disponibile un'anteprima sperimentale in sola lettura; la sincronizzazione vera e propria non è ancora attiva.

## Architettura

- `lib/sync`: pianificazione delle operazioni, contratti degli archivi e motore preliminare. Lo storico SQLite transazionale è disponibile tramite un adattatore separato. Un blocco globale sperimentale serializza le esecuzioni, ma non è collegato ai trasferimenti e il recupero dopo un arresto è ancora da implementare. Il motore richiede archivi reali e verifiche di recupero prima di operare sui file.
- `lib/config`: modello serializzabile delle coppie e delle politiche di rete. La configurazione è salvata localmente tramite shared_preferences.
- `lib/platform`: selettore Android tramite Storage Access Framework. Android conserva il permesso sull'URI scelto, che può essere salvato nella configurazione di una coppia. La scansione locale in sola lettura è sperimentale; una prima prova manuale ha restituito il numero atteso di file in una cartella scelta. Restano da verificare altri casi e provider.
- `lib/drive`: lettura paginata delle cartelle, inventario ricorsivo sperimentale e componenti isolati per upload e download riprendibili. Non sono ancora collegati all'app; l'upload non gestisce ancora i file vuoti. La navigazione e l'anteprima richiedono una configurazione OAuth personale e non sono ancora state verificate su un dispositivo. Le coppie sono associate all'account Google selezionato; quelle create prima di tale associazione richiedono di scegliere nuovamente la cartella Drive.

Il pianificatore non elimina file presenti solo nella destinazione alla prima sincronizzazione. Le eliminazioni successive seguono la direzione configurata; una cancellazione concorrente a una modifica genera un conflitto. In caso di modifiche concorrenti vince la data più recente; date identiche con contenuti diversi generano un conflitto. La rete della coppia prevale su quella generale; una rete sconosciuta o una VPN è negata per precauzione. Il monitor di rete è sperimentale e non è ancora collegato ai trasferimenti effettivi.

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

## Configurazione Google Cloud per la prova del browser

1. Creare un progetto Google Cloud e abilitare Google Drive API.
2. Configurare la schermata di consenso OAuth, aggiungere lo scope `https://www.googleapis.com/auth/drive` e, se l'app è in modalità test, aggiungere il proprio account tra gli utenti di test. Lo scope concede accesso completo a Drive ed è classificato da Google come limitato; la pubblicazione può richiedere verifiche aggiuntive.
3. Creare un client OAuth Android con package `it.drivesync.drivesync` e impronta SHA-1 del certificato che firma l'APK. Il certificato di debug viene generato nell'ambiente di build; ottenere la sua impronta con `keytool -list -v -keystore <percorso-debug.keystore> -alias androiddebugkey` (la password predefinita del keystore di debug è `android`). Per un APK firmato diversamente serve registrare anche la relativa impronta.
4. Creare anche un client OAuth di tipo applicazione web nello stesso progetto. Passare il suo ID pubblico alla build tramite `--dart-define=GOOGLE_WEB_CLIENT_ID=<id-client-web>`; non inserire secret o credenziali nel repository.

La configurazione è preliminare: la compilazione con un client ID valido non abilita ancora la sincronizzazione e l'accesso interattivo va verificato su dispositivo.

## Analisi, test e build

Con Flutter e Android SDK installati: `flutter pub get`, `flutter analyze`, `flutter test`, quindi `flutter build apk --debug --dart-define=GOOGLE_WEB_CLIENT_ID=<id-client-web>`.

Con Docker Desktop avviato, `docker compose run --rm flutter` esegue analisi e test; `docker compose run --rm android` crea una build debug senza client OAuth. Per includere l'ID web, usare `docker compose run --rm android flutter build apk --debug --dart-define=GOOGLE_WEB_CLIENT_ID=<id-client-web>`. L'APK è prodotto in `build/app/outputs/flutter-apk/app-debug.apk`. I volumi Docker conservano le cache delle dipendenze; per provare l'interfaccia e i permessi serve un dispositivo o emulatore Android.

Compose conserva il keystore di debug nel volume android_debug. Dopo la prima build, leggere la relativa impronta con `docker compose run --rm android keytool -list -v -keystore /root/.android/debug.keystore -alias androiddebugkey -storepass android` e registrarla nel client OAuth Android. Eliminare il volume rigenera il keystore e richiede la registrazione della nuova impronta.

## Roadmap

La visione futura e l'audit degli accoppiamenti del progetto sono in [ROADMAP.md](ROADMAP.md). Le istruzioni operative sono in [AGENTS.md](AGENTS.md) e lo stato di ripresa in [PROJECT_STATUS.md](PROJECT_STATUS.md).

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

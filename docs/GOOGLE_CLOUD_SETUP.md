# Drive Sync — Configurazione Google Cloud e OAuth 2.0

Guida per sviluppatori • Android / Flutter • 27 novembre 2026

## 1. Obiettivo e prerequisiti

Questa guida prepara il collegamento diretto tra l'app Android e Google Drive tramite Drive API v3 e consenso OAuth. La sincronizzazione bidirezionale è un obiettivo futuro: oggi è disponibile soltanto una prova manuale di caricamento di un file nuovo, non vuoto, nella cartella Drive scelta. Il telefono comunica direttamente con Google; per questo flusso non sono necessari backend, Firebase, macchina virtuale, service account o API key.

Per la prova non è necessario attivare la prova Cloud da 300 USD né scegliere servizi a pagamento. Verificare le condizioni e le quote applicabili al progetto: lo spazio Drive e le quote API sono limiti distinti. Consultare le [quote ufficiali](https://developers.google.com/workspace/drive/api/guides/quotas) e i [livelli di utilizzo Google Workspace](https://developers.google.com/workspace/guides/quota-usage-tiers).

### Stato noto

- **Completato e verificato dall'utente:** l'accesso, l'anteprima e il caricamento manuale di un file hanno funzionato con Drive reale; l'anteprima successiva mostrava correttamente solo i due file rimanenti. L'app richiede lo scope Drive, dispone di un campo per l'ID OAuth web pubblico e la build debug sperimentale è stata prodotta con Docker.
- **Comunicati come completati nell'allegato:** progetto Google Cloud creato e Drive API abilitata. Non sono stati verificati direttamente in console; selezionare il progetto esistente, senza crearne un altro.
- **Da verificare ulteriormente:** i dettagli della configurazione Cloud non sono stati verificati direttamente in console. Restano da provare il caricamento dalla coppia bidirezionale e l'eventuale recupero dell'accesso senza selezione dell'account con la nuova build.

## 2. Selezionare il progetto Google Cloud

1. Aprire [Google Cloud Console](https://console.cloud.google.com/).
2. Aprire il selettore e scegliere il progetto esistente. Annotare Project ID e Project Number, senza confonderli con i client ID OAuth.
3. Solo se occorre configurare un ambiente separato, usare [Nuovo progetto](https://console.cloud.google.com/projectcreate), indicare un nome, scegliere un Project ID univoco e selezionare Nessuna organizzazione se applicabile.

**Stato riportato nell'allegato:** progetto già creato. Non crearne un secondo; verificare che sia selezionato quello corretto.

## 3. Abilitare Google Drive API

1. Aprire [Google Drive API nella libreria](https://console.cloud.google.com/apis/library/drive.googleapis.com).
2. Verificare che sia selezionato Drive Sync.
3. Premere **Enable / Abilita**. Se appare Manage / Gestisci, il servizio è già attivo.
4. Verificare in [API abilitate](https://console.cloud.google.com/apis/dashboard).

**Stato riportato nell'allegato:** API già abilitata; verificare il progetto selezionato e lo stato senza ripetere inutilmente il passaggio.

## 4. Configurare il consenso OAuth

Aprire [Google Auth Platform — Overview](https://console.cloud.google.com/auth/overview), quindi Get started / Inizia se richiesto.

| Campo | Valore |
|---|---|
| App name | Drive Sync |
| User support email | Indirizzo email del proprietario |
| Audience | External / Esterno |
| Contact information | Indirizzo email del proprietario |

Leggere e accettare le condizioni applicabili, quindi creare la configurazione. La scelta External permette di utilizzare account Google personali; Internal è destinato alle organizzazioni Workspace idonee.

La sezione [Branding](https://console.cloud.google.com/auth/branding) permette di modificare nome, contatti, logo e informazioni dell'app. Per i test compilare i campi obbligatori; per la futura pubblicazione preparare sito, privacy policy, domini autorizzati e altri elementi richiesti da Google. Non inventare URL o dichiarazioni di conformità.

## 5. Aggiungere gli utenti di test

Aprire [Audience](https://console.cloud.google.com/auth/audience).

- Lasciare lo stato di pubblicazione su **Testing / In fase di test**.
- In Test users, premere Add users e inserire il proprio account Google, lo stesso che verrà utilizzato sul telefono. Salvare.
- Aggiungere eventuali altri collaudatori esplicitamente autorizzati (massimo 100 utenti di test).
- Non pubblicare l'app soltanto per evitare la verifica durante lo sviluppo.

Per un'app esterna in Testing che richiede accesso a Drive, gli eventuali refresh token emessi scadono dopo sette giorni secondo la [documentazione OAuth](https://developers.google.com/identity/protocols/oauth2#expiration). Può essere necessaria la riautorizzazione; non assumere una sessione permanente.

## 6. Configurare gli scope Drive

Aprire [Data Access](https://console.cloud.google.com/auth/scopes), premere Add or remove scopes e selezionare lo scope necessario. Se non compare, inserirne manualmente l'URI. Salvare le modifiche.

| Scope | Accesso | Classificazione |
|---|---|---|
| `https://www.googleapis.com/auth/drive.file` | File creati dall'app o specificamente condivisi/autorizzati per l'app | Non-sensitive |
| `https://www.googleapis.com/auth/drive.readonly` | Lettura e download dei file Drive | Restricted |
| `https://www.googleapis.com/auth/drive` | Lettura e gestione dei file Drive accessibili all'utente | Restricted |

L'implementazione attuale richiede esplicitamente lo scope `drive` in `lib/platform/google_drive_sign_in.dart`, per navigare le cartelle Drive esistenti e la futura sincronizzazione generica. `drive.file` non autorizza automaticamente tutti i file di una cartella selezionata. Prima di una futura pubblicazione valutare se il prodotto possa usare un accesso più ristretto; non richiedere scope ridondanti.

Lo scope va dichiarato nella console e richiesto esplicitamente nel codice. Autenticazione dell'identità e autorizzazione all'accesso Drive sono operazioni distinte.

## 7. Creare il client OAuth Android Debug

Aprire [Clients](https://console.cloud.google.com/auth/clients), premere Create client.

| Campo | Valore |
|---|---|
| Application type | Android |
| Name | Drive Sync Android Debug |
| Package name | `it.drivesync.drivesync` |
| SHA-1 | `BC:44:18:F1:F1:7E:AE:51:1E:18:0D:AB:F5:4B:19:67:5D:15:DC:7A` |

Premere Create. Annotare il client ID Android per riferimento.

L'`applicationId` è confermato in `android/app/build.gradle.kts`. La SHA-1 è stata letta dal keystore debug persistente di questo ambiente Docker; verificare che coincida ancora con il certificato dell'APK installato, soprattutto dopo un cambio computer, volume o metodo di build.

### Verifica del certificato nel container Docker

Dalla radice del repository, con Docker Desktop avviato:

```powershell
docker compose run --rm android keytool -list -v -keystore /root/.android/debug.keystore -alias androiddebugkey -storepass android
```

Controllare il campo SHA1. In alternativa, dall'ambiente Android corretto si può usare `keytool -list -v -keystore <percorso-keystore>`, `./gradlew signingReport` nella directory `android`, oppure `apksigner verify --print-certs <apk>` per controllare l'APK finale.

Il servizio `android` di Compose monta già il volume `android_debug` su `/root/.android`, conservando il keystore tra i container. Non eliminare il volume o rigenerare la chiave senza aggiornare OAuth: una firma diversa impedisce anche l'aggiornamento diretto dell'app installata.

## 8. Creare il client OAuth Applicazione web

Sempre in [Clients](https://console.cloud.google.com/auth/clients), premere Create client.

| Campo | Valore |
|---|---|
| Application type | Web application / Applicazione web |
| Name | Drive Sync Web Client |
| Authorized JavaScript origins | Vuoto |
| Authorized redirect URIs | Vuoto |

Premere Create. Copiare soltanto il **Client ID** pubblico, normalmente nella forma `...apps.googleusercontent.com`.

Il client Web serve come `serverClientId` quando si utilizza `google_sign_in` su Android senza configurazione Gradle tramite `google-services.json`. Non implica la creazione di un server o di un sito. Non usare il client ID Android al posto del Web ID. Le origini e i redirect possono restare vuoti per questo specifico flusso nativo; andranno configurati se in futuro si implementa un vero flusso web che li richiede.

Non copiare il client secret nell'app, nei prompt, nel repository o nei log. Non scaricare o condividere JSON contenenti segreti senza necessità.

## 9. Configurazione Flutter già presente

Il progetto dichiara `google_sign_in: ^7.2.0`. L'adattatore `lib/platform/google_drive_sign_in.dart` inizializza Google Sign-In una sola volta con `serverClientId`, richiede lo scope tramite `authorizeScopes` e ottiene gli header con `authorizationHeaders`. Il client ID Android non va passato al posto dell'ID web.

L'APK di prova può ricevere l'ID web pubblico direttamente sul telefono: nella schermata di scelta della cartella Drive usare **Configura ID Google**, oppure inserirlo quando richiesto. L'ID è salvato nelle preferenze locali; se è già stato tentato un accesso e viene cambiato, riavviare l'app. Non inserire il client secret.

In alternativa si può incorporare l'ID pubblico in una nuova build dalla radice del repository:

```bash
docker compose run --rm android flutter build apk --debug --dart-define=GOOGLE_WEB_CLIENT_ID=<WEB_CLIENT_ID>
```

Il valore sopra è un segnaposto, non un ID reale. Un ID incorporato non vuoto prevale su quello salvato nell'app: cambiarlo richiede una nuova build. Il client ID è pubblico, ma `--dart-define` non è un deposito sicuro per segreti.

La gestione completa di revoca, cambio account, limiti API e rinnovo per le attività in background resta da verificare e completare. Non registrare token o dati dei file nei log e non introdurre un client secret per accesso offline. Non è garantito un rinnovo automatico indefinito.

## 10. Collaudo

- [ ] Confermare progetto selezionato e Drive API attiva.
- [ ] Confermare Audience External / Testing e account di test.
- [ ] Confermare scope minimo necessario nella console e nel codice.
- [ ] Confermare client Android con package e SHA-1 corretti.
- [ ] Confermare client Web e configurare il suo ID pubblico.
- [x] Compilare l'APK debug sperimentale nel container.
- [x] L'utente ha installato l'APK precedente, effettuato l'accesso e caricato un file; l'anteprima successiva ha mostrato i due rimanenti.
- [ ] Installare la nuova build e provare il caricamento da una coppia bidirezionale seguendo la [guida di sviluppo](DEVELOPMENT.md#primo-caricamento-di-prova); verificare su Drive nome e contenuto.
- [ ] In futuro, quando implementati, verificare download, modifica ed eliminazione di file di prova, sincronizzazione incrementale, backoff e conflitti. La Changes API non è attualmente integrata: la scelta del meccanismo rimane da valutare.
- [ ] Verificare riavvio, uscita, cambio account, revoca e riautorizzazione.
- [ ] Eseguire analisi statica e test secondo le istruzioni del repository. Aggiornare la documentazione e lo stato del progetto con risultati effettivi, non presunti.

## 11. Troubleshooting

| Sintomo | Controlli |
|---|---|
| Access blocked / app in testing | Account presente in Test users, progetto corretto, consenso e policy account |
| DEVELOPER_ERROR / clientConfigurationError | Package, SHA-1, client Android e Web ID dello stesso progetto |
| Login annullato dopo la selezione account | Può anche indicare configurazione errata; verificare SHA-1 e Web ID |
| serverClientId must be provided | Inizializzazione con Web ID o configurazione Gradle appropriata |
| HTTP 401 | Access token mancante, non valido o scaduto |
| HTTP 403 | Leggere il motivo: scope insufficiente, autorizzazioni del file, API disabilitata, quota o policy |
| HTTP 429 | Ridurre frequenza, applicare exponential backoff con jitter |
| Funziona debug ma non release | Registrare il certificato della build release effettiva |

## 12. Release, GitHub Actions e pubblicazione futura

Creare, quando necessario, un secondo client OAuth Android chiamato `Drive Sync Android Release` con lo stesso applicationId (se invariato) e SHA-1 del certificato release. Per APK distribuiti direttamente usare il certificato che firma effettivamente l'APK; con Google Play App Signing, usare quello della firma dell'app distribuita da Play, non confonderlo con la upload key.

Conservare in modo sicuro e stabile la chiave release. In GitHub Actions usare secrets per keystore e relative password; il Web client ID pubblico può essere una variabile di configurazione. Non committare chiavi private. Non serve un nuovo progetto Google Cloud per ogni certificato; ambienti separati potranno essere valutati in futuro.

Prima della distribuzione pubblica esaminare i requisiti OAuth di Google. Lo scope `drive` è restricted: backup e sincronizzazione sono categorie ammesse, ma questo non garantisce l'approvazione. Potrebbero servire verifica dell'app, privacy policy e dimostrazione della necessità degli scope. Una valutazione di sicurezza può essere richiesta se dati restricted sono memorizzati o transitano su server; l'architettura diretta dispositivo-Drive può ridurre tali obblighi, senza eliminare automaticamente ogni requisito. Consultare la policy vigente.

La configurazione Gradle attuale firma temporaneamente anche `release` con la chiave debug: non costituisce una firma release idonea alla distribuzione. Prima di pubblicare occorre predisporre e verificare una firma release separata.

## 13. Riferimenti ufficiali

- [Configurazione consenso OAuth](https://developers.google.com/workspace/guides/configure-oauth-consent)
- [Creazione credenziali OAuth](https://developers.google.com/workspace/guides/create-credentials)
- [Scope Drive e verifica](https://developers.google.com/workspace/drive/api/guides/api-specific-auth)
- [Drive API v3](https://developers.google.com/workspace/drive/api/reference/rest/v3)
- [Changes API](https://developers.google.com/workspace/drive/api/guides/manage-changes)
- [Quote API](https://developers.google.com/workspace/drive/api/guides/quotas)
- [OAuth 2.0 e scadenza token](https://developers.google.com/identity/protocols/oauth2#expiration)
- [Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy)
- [Flutter google_sign_in](https://pub.dev/packages/google_sign_in)
- [Configurazione google_sign_in_android](https://pub.dev/packages/google_sign_in_android)

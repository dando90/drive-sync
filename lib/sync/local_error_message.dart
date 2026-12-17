import 'package:flutter/services.dart';
import 'pending_download_guard.dart';

bool _driveFolderUnavailable(Object error) =>
    (error is FormatException &&
        error.message == 'Cartella Drive non verificabile') ||
    (error is StateError &&
        (error.message == 'Cartella Drive non disponibile' ||
            error.message == 'Cartella Drive cambiata' ||
            error.message == 'Percorso Drive cambiato' ||
            error.message == 'Percorso della cartella Drive cambiato' ||
            error.message.startsWith('Cartella Drive non disponibile (HTTP ')));

/// Presents storage access failures without exposing provider URIs or claiming
/// whether the directory was deleted or its permission was revoked.
String? localErrorMessage(Object error) {
  if (error is! PlatformException) return null;
  if (error.code == 'local_access_lost' || error.code == 'permission_denied') {
    return 'Cartella locale non disponibile o autorizzazione revocata. Verifica che la cartella esista e selezionala nuovamente nelle impostazioni della coppia. Nessun file è stato eliminato da Drive.';
  }
  if (error.code == 'scan_failed' || error.code == 'read_failed') {
    return 'Impossibile leggere la cartella o un file locale. Verifica che siano disponibili e che l’app abbia ancora accesso, poi riprova.';
  }
  return null;
}

/// Do not expose HTTP exceptions: resumable-session URLs are sensitive.
String uploadErrorMessage(Object error) {
  if (error is PendingDownloadsExist) {
    return 'Ci sono download o cartelle da controllare. Calcola di nuovo l’anteprima per visualizzarli.';
  }
  final local = localErrorMessage(error);
  if (local != null) return local;
  if (_driveFolderUnavailable(error)) {
    return 'Impossibile verificare la cartella Drive selezionata. Controlla che esista e sia accessibile, poi ricalcola l’anteprima. Il file potrebbe essere già stato caricato.';
  }
  if (error is StateError) {
    final message = error.message;
    if (message == 'Un caricamento precedente richiede recupero') {
      return 'Una versione precedente del file ha un caricamento da verificare. Controlla Drive e conserva entrambe le versioni prima di riprovare.';
    }
    if (message == 'Rete o account non consentiti' ||
        message == 'Account Google non corrispondente alla coppia') {
      return 'La rete non è consentita oppure l’account Google è cambiato. Controlla la rete e accedi con l’account associato alla coppia, poi ricalcola l’anteprima.';
    }
    if (message ==
        'La cartella non è più vuota o non è disponibile: ricalcola l’anteprima') {
      return 'La cartella non è più vuota o non è disponibile. Ricalcola l’anteprima.';
    }
    if (message == 'Rete non consentita' ||
        message == 'Rete non consentita o app non attiva') {
      return 'Rete non consentita o app non attiva.';
    }
    if (message == 'Esiste già un elemento Drive con questo nome' ||
        message == 'Esiste un elemento ambiguo con questo nome') {
      return 'Esiste già un elemento su Drive con lo stesso nome. Controlla la destinazione.';
    }
    if (message ==
            'File locale cambiato dopo l’anteprima: ricalcola l’anteprima' ||
        message == 'Il file locale è cambiato durante il trasferimento' ||
        message == 'Il file locale è cambiato prima del trasferimento') {
      return 'Il file locale è cambiato. Calcola di nuovo l’anteprima.';
    }
  }
  return 'Non è stato possibile completare o verificare il caricamento. Il file potrebbe essere già presente su Drive; ricalcola l’anteprima per verificare e riprendere.';
}

/// Preview errors can contain provider URIs or HTTP request details.
String previewErrorMessage(Object error) {
  final local = localErrorMessage(error);
  if (local != null) return local;
  if (_driveFolderUnavailable(error)) {
    return 'Impossibile verificare la cartella Drive selezionata. Controlla che esista e sia accessibile, poi riprova.';
  }
  if (error is StateError) {
    if (error.message == 'Rete non consentita') {
      return 'Rete non consentita. Controlla la connessione e le impostazioni di rete.';
    }
    if (error.message == 'Rete o account non consentiti' ||
        error.message ==
            'L’account scelto è diverso da quello associato alla coppia') {
      return 'La rete non è consentita oppure l’account Google è diverso da quello associato alla coppia. Controlla la rete e l’account, poi riprova.';
    }
  }
  return 'Non è stato possibile calcolare l’anteprima. Controlla la connessione e le cartelle selezionate, poi riprova.';
}

String directoryErrorMessage(Object error) {
  if (error is PendingDownloadsExist) {
    return 'Ci sono download o cartelle da controllare. Calcola di nuovo l’anteprima per visualizzarli.';
  }
  final local = localErrorMessage(error);
  if (local != null) return local;
  if (_driveFolderUnavailable(error)) {
    return 'Impossibile verificare la cartella Drive selezionata. Controlla che esista e sia accessibile, poi ricalcola l’anteprima. Una cartella potrebbe essere già stata creata.';
  }
  if (error is StateError &&
      (error.message == 'Rete o account non consentiti' ||
          error.message == 'Account Google non corrispondente alla coppia')) {
    return 'Controlla la rete e l’account Google associato alla coppia, poi ricalcola l’anteprima. Una cartella potrebbe essere già stata creata su Drive.';
  }
  if (error is StateError &&
      error.message ==
          'La cartella non è più vuota o non è disponibile: ricalcola l’anteprima') {
    return 'La cartella non è più vuota o non è disponibile. Ricalcola l’anteprima.';
  }
  return 'Controlla la rete e la cartella di destinazione, quindi ricalcola l’anteprima. Una cartella potrebbe essere già stata creata su Drive.';
}

import 'dart:io';

import 'package:flutter/services.dart';

/// Returns an Android document-tree URI with a persistable grant, not a path.
class LocalFolderPicker {
  static const _channel = MethodChannel('it.drivesync/folders');

  Future<String?> pick() async {
    if (!Platform.isAndroid) {
      throw UnsupportedError('Selezione cartelle disponibile solo su Android');
    }
    return _channel.invokeMethod<String>('pickFolder');
  }
}

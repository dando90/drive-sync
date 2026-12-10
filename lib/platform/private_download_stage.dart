import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import '../drive/drive_download.dart';

/// Stable private contents failed verification. This says nothing about the
/// remote file or any document already created in the destination.
class InvalidDownloadBuffer extends StateError {
  InvalidDownloadBuffer() : super('Copia temporanea del download non valida');
}

/// Identifies the precise source version and destination of a partial download.
class DownloadStageIdentity {
  const DownloadStageIdentity({
    required this.pairId,
    required this.accountId,
    required this.remoteId,
    required this.fingerprint,
    required this.size,
    required this.destinationRoot,
    required this.destinationPath,
  });
  final String pairId;
  final String accountId;
  final String remoteId;
  final String fingerprint;
  final int size;
  final String destinationRoot;
  final String destinationPath;

  String get key {
    if ([
          pairId,
          accountId,
          remoteId,
          destinationRoot,
        ].any((value) => value.isEmpty) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(fingerprint) ||
        size < 0 ||
        destinationPath.contains(r'\') ||
        destinationPath
            .split('/')
            .any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Identità download non valida');
    }
    return sha256
        .convert(
          utf8.encode(
            jsonEncode([
              pairId,
              accountId,
              remoteId,
              fingerprint,
              size,
              destinationRoot,
              destinationPath,
            ]),
          ),
        )
        .toString();
  }
}

/// Private durable partial file. If supplied, the publisher must guarantee
/// atomic conditional publication and recovery; no Android publisher is wired.
/// The caller owns a run lock and must retain the stage until history is saved.
class PrivateDownloadStage implements DownloadStage, DownloadBuffer {
  PrivateDownloadStage({
    required Directory directory,
    required this.identity,
    this.publish,
  }) : _file = File(path.join(directory.path, '${identity.key}.partial'));
  final DownloadStageIdentity identity;
  final File _file;
  final Future<void> Function(File verifiedFile)? publish;

  Future<void> _ensureSafeFile() async {
    await _file.parent.create(recursive: true);
    final type = await FileSystemEntity.type(_file.path, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.file) {
      throw StateError('File temporaneo non valido');
    }
  }

  @override
  Future<int> length() async {
    await _ensureSafeFile();
    if (!await _file.exists()) return 0;
    final size = await _file.length();
    if (size > identity.size) throw InvalidDownloadBuffer();
    return size;
  }

  @override
  Future<void> append(Uint8List data) async {
    await _ensureSafeFile();
    final before = await length();
    if (data.length > identity.size - before) {
      throw StateError('Dimensione download inattesa');
    }
    final output = await _file.open(mode: FileMode.append);
    try {
      await output.writeFrom(data);
      await output.flush();
    } finally {
      await output.close();
    }
  }

  @override
  Future<void> verifyAndCommit({
    required int length,
    required String sha256,
  }) async {
    final publisher = publish;
    if (publisher == null) throw StateError('Pubblicazione non configurata');
    await verifyComplete(length: length, sha256: sha256);
    await publisher(_file);
  }

  @override
  Future<void> verifyComplete({
    required int length,
    required String sha256,
  }) async {
    if (length != identity.size || sha256 != identity.fingerprint) {
      throw StateError('Identità download non corrispondente');
    }
    await _ensureSafeFile();
    if (length == 0 && !await _file.exists()) await _file.create();
    final before = await _file.stat();
    if (before.size != length) {
      throw StateError('Dimensione download non valida');
    }
    final digest = (await sha256Hash(_file)).toString();
    final after = await _file.stat();
    if (after.size != before.size || after.modified != before.modified) {
      throw StateError('Verifica download non riuscita');
    }
    if (digest != sha256) throw InvalidDownloadBuffer();
  }

  /// Only for a caller holding the run guard. The operation must retain the
  /// buffer through durable reconciliation and must validate its own target.
  Future<T> withVerifiedFile<T>(Future<T> Function(File file) action) async {
    await verifyComplete(length: identity.size, sha256: identity.fingerprint);
    return action(_file);
  }

  Future<Digest> sha256Hash(File file) => sha256.bind(file.openRead()).first;

  /// Call only after publication and history are durably reconciled.
  Future<void> discard() async {
    await _ensureSafeFile();
    if (await _file.exists()) await _file.delete();
  }
}

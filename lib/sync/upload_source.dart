import 'dart:typed_data';

/// Stable random access to a file, independent of its storage provider.
abstract interface class UploadSource {
  int get length;
  Future<Uint8List> read(int offset, int length);
}

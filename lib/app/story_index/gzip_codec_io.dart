import 'dart:io';
import 'dart:typed_data';

Uint8List decodeGzipBytes(Uint8List bytes) =>
    Uint8List.fromList(gzip.decode(bytes));

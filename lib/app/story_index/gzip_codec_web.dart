import 'dart:typed_data';

import 'package:archive/archive.dart';

Uint8List decodeGzipBytes(Uint8List bytes) =>
    Uint8List.fromList(GZipDecoder().decodeBytes(bytes));

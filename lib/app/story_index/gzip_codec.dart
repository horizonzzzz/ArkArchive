import 'dart:typed_data';

import 'gzip_codec_web.dart'
    if (dart.library.io) 'gzip_codec_io.dart' as impl;

/// 跨平台 GZip 解压：原生端使用 `dart:io`，Web 端使用 `archive`。
Uint8List decodeGzipBytes(Uint8List bytes) => impl.decodeGzipBytes(bytes);

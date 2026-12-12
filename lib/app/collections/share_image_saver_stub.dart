import 'dart:typed_data';

import 'share_image_saver.dart';

Future<ShareImageSaveResult> saveOrSharePngImage({
  required Uint8List pngBytes,
  required String suggestedName,
}) async => const ShareImageSaveResult(
  saved: false,
  message: '当前平台暂不支持导出图片',
);

Future<void> openSavedImageFolder(String filePath) async {}

String get shareImageActionLabel => '保存图片';

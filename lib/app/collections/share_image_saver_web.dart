import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'package:arknights_story_player/story_player/data/asset_package.dart';

import 'share_image_saver.dart';

String get shareImageActionLabel => '下载 PNG';

Future<ShareImageSaveResult> saveOrSharePngImage({
  required Uint8List pngBytes,
  required String suggestedName,
}) async {
  final safeBase = sanitizeFileName(
    suggestedName.endsWith('.png')
        ? suggestedName.substring(0, suggestedName.length - 4)
        : suggestedName,
  );
  final fileName = '${safeBase.isEmpty ? '剧情分享图' : safeBase}.png';
  final blob = web.Blob(
    <JSAny>[pngBytes.toJS].toJS,
    web.BlobPropertyBag(type: 'image/png'),
  );
  final url = web.URL.createObjectURL(blob);
  try {
    final anchor = web.document.createElement('a') as web.HTMLAnchorElement
      ..href = url
      ..download = fileName
      ..style.display = 'none';
    web.document.body?.append(anchor);
    anchor.click();
    anchor.remove();
  } finally {
    web.URL.revokeObjectURL(url);
  }
  return ShareImageSaveResult(
    saved: true,
    message: '已开始下载 $fileName',
    canOpenFolder: false,
  );
}

Future<void> openSavedImageFolder(String filePath) async {}

import 'dart:typed_data';

import 'share_image_saver_stub.dart'
    if (dart.library.io) 'share_image_saver_io.dart'
    if (dart.library.js_interop) 'share_image_saver_web.dart'
    as impl;

/// 分享图导出结果。
class ShareImageSaveResult {
  const ShareImageSaveResult({
    required this.saved,
    this.path,
    this.message = '',
    this.canOpenFolder = false,
  });

  /// 用户取消保存时为 false。
  final bool saved;
  final String? path;
  final String message;
  final bool canOpenFolder;
}

/// 跨平台保存或分享 PNG 分享图。
Future<ShareImageSaveResult> saveOrSharePngImage({
  required Uint8List pngBytes,
  required String suggestedName,
}) => impl.saveOrSharePngImage(
  pngBytes: pngBytes,
  suggestedName: suggestedName,
);

/// 打开已保存图片所在的本地文件夹（仅桌面端有效）。
Future<void> openSavedImageFolder(String filePath) =>
    impl.openSavedImageFolder(filePath);

/// 当前平台的导出主按钮文案。
String get shareImageActionLabel => impl.shareImageActionLabel;

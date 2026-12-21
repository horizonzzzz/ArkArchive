import 'dart:io';

import 'package:arknights_story_player/story_player/data/asset_package.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

const _shareChannel = MethodChannel('story_export/share');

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

/// 当前平台的导出主按钮文案。
String get shareImageActionLabel =>
    defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS
    ? '分享 / 保存图片'
    : '保存为 PNG';

/// 跨平台保存或分享 PNG 分享图。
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

  if (defaultTargetPlatform == TargetPlatform.android) {
    final cacheDir = await getTemporaryDirectory();
    final folder = Directory(
      '${cacheDir.path}${Platform.pathSeparator}方舟档案室导出${Platform.pathSeparator}分享图',
    );
    await folder.create(recursive: true);
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final stem = safeBase.isEmpty ? '剧情分享图' : safeBase;
    final file = File(
      '${folder.path}${Platform.pathSeparator}${stem}_$stamp.png',
    );
    await file.writeAsBytes(pngBytes, flush: true);
    await _shareChannel.invokeMethod<void>('shareImage', <String, Object?>{
      'path': file.path,
      'displayName': fileName,
    });
    return ShareImageSaveResult(
      saved: true,
      path: file.path,
      message: '已调起系统分享面板',
      canOpenFolder: false,
    );
  }

  final location = await getSaveLocation(
    suggestedName: fileName,
    acceptedTypeGroups: const [
      XTypeGroup(label: 'PNG 图片', extensions: ['png']),
    ],
  );
  if (location == null) {
    return const ShareImageSaveResult(saved: false);
  }
  final targetPath = location.path.toLowerCase().endsWith('.png')
      ? location.path
      : '${location.path}.png';
  final file = File(targetPath);
  await file.parent.create(recursive: true);
  await file.writeAsBytes(pngBytes, flush: true);
  return ShareImageSaveResult(
    saved: true,
    path: file.path,
    message: '已保存到 ${file.path}',
    canOpenFolder:
        defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.linux,
  );
}

/// 打开已保存图片所在的本地文件夹（仅桌面端有效）。
Future<void> openSavedImageFolder(String filePath) async {
  final file = File(filePath);
  final dir = file.parent.path;
  if (defaultTargetPlatform == TargetPlatform.windows) {
    await Process.run('explorer.exe', ['/select,', filePath]);
  } else if (defaultTargetPlatform == TargetPlatform.macOS) {
    await Process.run('open', ['-R', filePath]);
  } else if (defaultTargetPlatform == TargetPlatform.linux) {
    await Process.run('xdg-open', [dir]);
  }
}

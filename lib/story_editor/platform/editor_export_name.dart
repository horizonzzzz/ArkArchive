import 'package:arknights_story_player/story_player/data/asset_package.dart';

/// 导出文件名：`标题_YYYYMMDD-HHmm.ext`。
///
/// 追加本地时间戳，避免同一标题在几分钟内重复导出时互相覆盖。
String editorExportFileName(String title, String extension, DateTime now) {
  final local = now.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  final stamp =
      '${local.year}${two(local.month)}${two(local.day)}'
      '-${two(local.hour)}${two(local.minute)}';
  return '${sanitizeFileName(title)}_$stamp.$extension';
}

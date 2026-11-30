import 'dart:convert';
import 'dart:io';

import 'package:arknights_story_player/app/update/app_update.dart';

String releaseBody({
  String tag = 'v0.5.0',
  String body = '更新说明',
  List<Map<String, Object>> assets = const [],
}) => jsonEncode({
  'tag_name': tag,
  'name': tag,
  'body': body,
  'html_url': 'https://github.com/horizonzzzz/ArkArchive/releases/tag/$tag',
  'assets': assets,
});

/// 测试用文件后端：写入真实临时目录，便于验证落盘结果。
class TestUpdateStore extends UpdateFileStore {
  TestUpdateStore(this.directory);

  final Directory? directory;

  @override
  Future<String?> downloadDirectory() async => directory?.path;
}

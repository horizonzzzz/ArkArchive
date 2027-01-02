import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'verify.dart';

enum BuildMode { offline, sync, refresh }

void writeJson(File file, Object value) {
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(
    '${const JsonEncoder.withIndent("  ").convert(value)}\n',
    flush: true,
  );
}

void _copy(
  Directory source,
  Directory target,
  bool Function(String) include, {
  Json? expected,
}) {
  if (!source.existsSync()) return;
  for (final file
      in source
          .listSync(recursive: true, followLinks: false)
          .whereType<File>()) {
    final name = file.path
        .substring(source.path.length + 1)
        .replaceAll('\\', '/');
    if (!include(name)) continue;
    final dest = File('${target.path}/$name');
    dest.parent.createSync(recursive: true);
    file.copySync(dest.path);
    if (expected != null) {
      require(
        expected[name] == digest(dest.readAsBytesSync()),
        '旧快照损坏 $name，请运行 --refresh',
      );
    }
  }
}

/// --sync 只继承已下载的脚本及图片验证记录，表由各自加载器重新获取。
/// --refresh 使用空缓存，覆盖官方修改过但未更名的脚本。
void prepareInputs(
  Directory work,
  Directory current,
  BuildMode mode, {
  String legacyCache = '.cache',
  String dataDir = 'tool/data',
}) {
  if (work.existsSync()) work.deleteSync(recursive: true);
  work.createSync(recursive: true);
  _copy(
    Directory(dataDir),
    Directory('${work.path}/data'),
    (n) => n.endsWith('.txt') || n.endsWith('.json'),
  );
  if (mode == BuildMode.refresh) return;
  bool reuse(String n) =>
      n == 'artwork.json' ||
      n.startsWith('stories/') && n.endsWith('.txt') ||
      mode == BuildMode.offline &&
          !n.contains('/') &&
          n.endsWith('.json') &&
          n != 'snapshot.json';
  if (current.existsSync()) {
    final manifest = readJson('${current.path}/snapshot.json');
    final files = manifest['files'] as Json;
    require(
      manifest['snapshotId'] == digest(utf8.encode(jsonEncode(files))),
      '快照清单损坏，请运行 --refresh',
    );
    _copy(current, work, reuse, expected: files);
    for (final name in files.keys.where(reuse)) {
      require(
        File('${work.path}/$name').existsSync(),
        '快照缺失 $name，请运行 --refresh',
      );
    }
  } else {
    _copy(Directory('$legacyCache/character-archive'), work, reuse);
    if (mode == BuildMode.offline) {
      _copy(
        Directory('$legacyCache/editor-materials'),
        work,
        (name) => const {
          'character.json',
          'story_variables.json',
          'explore_images.json',
          'background.json',
        }.contains(name),
      );
    }
  }
}

/// 快照 ID 只依赖输入字节。来源说明、扫描耗时、校验时间不参与版本计算。
Json sealInputs(Directory work, Json archiveReport, Json editorReport) {
  final hashes = SplayTreeMap<String, String>();
  for (final file
      in work.listSync(recursive: true, followLinks: false).whereType<File>()) {
    final name = file.path
        .substring(work.path.length + 1)
        .replaceAll('\\', '/');
    if (name == 'snapshot.json') continue;
    hashes[name] = digest(file.readAsBytesSync());
  }
  final urls = <String, String>{};
  for (final report in [archiveReport, editorReport]) {
    for (final e in (report['sources'] as Json).entries) {
      final name = e.key == 'npc'
          ? 'npc_page_response.json'
          : hashes.containsKey('data/${e.key}')
          ? 'data/${e.key}'
          : e.key;
      require(e.value['sha256'] == hashes[name], '构建输入发生变化 $name');
      if (e.value['url'] != null) urls[name] = e.value['url'];
    }
  }
  final manifest = {
    'schema': 1,
    'storyCount': ?archiveReport['statistics']?['scannedStories'],
    'extraScriptCount':
        ?archiveReport['statistics']?['loreExtra']?['roguelikeScriptsLoaded'],
    'snapshotId': digest(utf8.encode(jsonEncode(hashes))),
    'files': hashes,
    'sources': urls,
  };
  writeJson(File('${work.path}/snapshot.json'), manifest);
  return manifest;
}

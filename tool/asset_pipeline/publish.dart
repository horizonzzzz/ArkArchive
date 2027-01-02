import 'dart:convert';
import 'dart:io';

import 'verify.dart';

/// 只接管生成器负责的路径。其余资源（包括同目录中的人工文件）不移动。
final _generated = RegExp(
  r'^(characters/(?:\.character-index-output|index\.json|manifest\.json|details/(?:op_char_\w+|npc_[a-f0-9]{64})\.json)|'
  r'lore_extra/(?:\.character-index-output|manifest\.json|search_index\.bin\.gz|roguelike/(?:index\.json|\w+\.json\.gz))|'
  r'story_index/(?:manifest\.json|meta\.json\.gz|chunks/c_\d+\.bin\.gz|postings/b_\d+\.bin\.gz)|'
  r'editor/(?:media_catalog|material_index)\.json)$',
);

Map<String, String> inventory(Directory root) {
  final hashes = <String, String>{};
  for (final folder in ['characters', 'story_index', 'lore_extra', 'editor']) {
    final dir = Directory('${root.path}/$folder');
    if (!dir.existsSync()) continue;
    require(!Link(dir.path).existsSync(), '资源目录不能是符号链接 $folder');
    for (final entry in dir.listSync(recursive: true, followLinks: false)) {
      require(entry is! Link, '资源目录不能包含符号链接 ${entry.path}');
      if (entry is! File) continue;
      final name = entry.path
          .substring(root.path.length + 1)
          .replaceAll('\\', '/');
      if (_generated.hasMatch(name)) {
        hashes[name] = digest(entry.readAsBytesSync());
      }
    }
  }
  return hashes;
}

/// 日志先于任何重命名落盘。进程被中断时，下一次写入前可重复执行恢复。
class AssetPublication {
  AssetPublication(this.assets, this.cache);
  final Directory assets;
  final Directory cache;
  File get journal => File('${cache.path}/pending.json');
  Directory get backup => Directory('${cache.path}/backup');
  Directory get current => Directory('${cache.path}/current');

  void recover() {
    if (!journal.existsSync()) return;
    final state = readJson(journal.path);
    final files = state['files'] as Json;
    for (final name in files.keys) {
      require(_generated.hasMatch(name), '恢复路径无效 $name');
      final saved = File('${backup.path}/$name');
      final target = File('${assets.path}/$name');
      if (saved.existsSync()) {
        saved.renameSync(target.path);
      } else if (files[name] == false && target.existsSync()) {
        target.deleteSync();
      }
    }
    final saved = Directory('${backup.path}/current');
    if (saved.existsSync() || state['current'] == false) {
      if (current.existsSync()) current.deleteSync(recursive: true);
      if (saved.existsSync()) saved.renameSync(current.path);
    }
    journal.deleteSync();
    _cleanup();
  }

  void _cleanup() {
    try {
      if (backup.existsSync()) backup.deleteSync(recursive: true);
    } on FileSystemException catch (error) {
      stderr.writeln('发布日志已关闭，备份清理失败 $error');
    }
  }

  void publish({
    required Directory staging,
    required Directory snapshot,
    required Map<String, String> original,
    required void Function() check,
  }) {
    require(!journal.existsSync(), '存在待恢复的发布');
    final actual = inventory(assets);
    require(
      actual.length == original.length &&
          original.keys.every((k) => actual[k] == original[k]),
      '构建期间正式资源已变化，取消替换',
    );
    final next = inventory(staging);
    final changes = <String, bool>{
      for (final name in {...original.keys, ...next.keys})
        if (original[name] != next[name]) name: original.containsKey(name),
    };
    if (backup.existsSync()) backup.deleteSync(recursive: true);
    backup.createSync(recursive: true);
    final tmp = File('${journal.path}.tmp');
    tmp.writeAsStringSync(
      jsonEncode({'files': changes, 'current': current.existsSync()}),
      flush: true,
    );
    tmp.renameSync(journal.path);
    try {
      for (final name in changes.keys) {
        final target = File('${assets.path}/$name');
        if (changes[name]!) {
          final saved = File('${backup.path}/$name');
          saved.parent.createSync(recursive: true);
          target.renameSync(saved.path);
        }
        if (next.containsKey(name)) {
          target.parent.createSync(recursive: true);
          File('${staging.path}/$name').renameSync(target.path);
        }
      }
      if (current.existsSync()) current.renameSync('${backup.path}/current');
      snapshot.renameSync(current.path);
      check();
      journal.deleteSync();
    } catch (_) {
      recover();
      rethrow;
    }
    _cleanup();
  }
}

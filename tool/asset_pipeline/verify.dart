import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arknights_story_player/app/character/character_archive_paths.dart';
import 'package:arknights_story_player/app/lore_extra/lore_extra_format.dart';
import 'package:arknights_story_player/app/story_index/story_index_format.dart';
import 'package:crypto/crypto.dart';

import '../character_index/catalog.dart' show CharacterCatalog;
import '../editor_materials/build.dart' show computeMaterialIndexVersion;

typedef Json = Map<String, dynamic>;
typedef _Key = (String, String, String, String);

String digest(List<int> bytes) => sha256.convert(bytes).toString();
Json readJson(String path) => jsonDecode(File(path).readAsStringSync()) as Json;

void require(bool ok, String message) {
  if (!ok) throw FormatException(message);
}

void _same(Iterable<String> expected, Iterable<String> actual, String label) {
  final left = expected.toSet();
  final right = actual.toSet();
  if (left.length != expected.length ||
      right.length != actual.length ||
      left.length != right.length ||
      !left.containsAll(right)) {
    throw FormatException(
      '$label 有重复或不一致，缺少 ${left.difference(right).take(5)}，多出 ${right.difference(left).take(5)}',
    );
  }
}

class AssetSummary {
  final counts = <String, int>{};
  final people = <String>{};
  final scripts = <String, String>{};
  final warnings = <String>[];
  final unmappedArt = <String>{};
  final unknownSpeakers = <String>{};
  final mappings = <String, String>{};
  final versions = <String, String>{};

  Json toJson() => {
    'versions': versions,
    'counts': counts,
    'warnings': warnings,
  };

  Json changes(AssetSummary before) => {
    'before': before.toJson(),
    'after': toJson(),
    'addedPeople': people.difference(before.people).toList(),
    'removedPeople': before.people.difference(people).toList(),
    'addedStories': scripts.keys
        .where((k) => !before.scripts.containsKey(k))
        .toList(),
    'removedStories': before.scripts.keys
        .where((k) => !scripts.containsKey(k))
        .toList(),
    'changedStories': scripts.keys
        .where(
          (k) =>
              before.scripts.containsKey(k) && scripts[k] != before.scripts[k],
        )
        .toList(),
    'changedMappings': {
      for (final e in mappings.entries)
        if (before.mappings.containsKey(e.key) &&
            before.mappings[e.key] != e.value)
          e.key: {'before': before.mappings[e.key], 'after': e.value},
    },
    'newUnassignedSpeakers': unknownSpeakers
        .difference(before.unknownSpeakers)
        .toList(),
    'newUnmappedArt': unmappedArt.difference(before.unmappedArt).toList(),
    'decreases': [
      for (final k in counts.keys)
        if (counts[k]! < (before.counts[k] ?? 0)) k,
    ],
  };
}

/// 只读随包文件。校验引用时同时从详情反推索引键，避免“少一条也能校验通过”。
AssetSummary verifyAssets(Directory root, {Directory? inputs}) {
  final base = root.path;
  final result = AssetSummary();
  final counts = result.counts;
  final cm = readJson('$base/characters/manifest.json');
  final lm = readJson('$base/lore_extra/manifest.json');
  final sm = readJson('$base/story_index/manifest.json');
  final editor = readJson('$base/editor/material_index.json');
  final version = cm['version'] as String;
  require(
    version.isNotEmpty &&
        cm['schema'] == 1 &&
        lm['schema'] == 1 &&
        sm['formatVersion'] == storyIndexFormatVersion &&
        editor['schema'] == 1,
    '版本或 schema 不受支持',
  );
  for (final e in {
    'lore_extra': lm,
    'story_index': sm,
    'editor': editor,
  }.entries) {
    require(
      e.value['characterArchiveVersion'] == version,
      '${e.key} 人物版本 ${e.value["characterArchiveVersion"]} 与 $version 不一致',
    );
  }
  result.versions.addAll({
    'characters': version,
    'lore': lm['version'],
    'editor': editor['version'],
  });
  final indexBytes = File('$base/characters/index.json').readAsBytesSync();
  require(digest(indexBytes) == cm['indexSha256'], '人物索引哈希错误');
  final index = jsonDecode(utf8.decode(indexBytes)) as Json;
  final coverage = index['coverage'];
  final stories = index['stories'] as Json;
  require(
    index['schema'] == 1 &&
        index['version'] == version &&
        coverage['complete'] == true &&
        coverage['sample'] == false &&
        coverage['failedStories'] == 0 &&
        stories.isNotEmpty &&
        coverage['expectedStories'] == stories.length &&
        coverage['scannedStories'] == stories.length &&
        index['quality']['operatorPortraitCoverage'] != null,
    '人物索引非全量或缺少立绘验收',
  );
  final stable = Json.of(index)
    ..remove('version')
    ..remove('generatedAt');
  require(
    digest(utf8.encode(jsonEncode([stable, cm['details']]))).substring(0, 16) ==
        version,
    '人物内容版本错误',
  );
  final linesByAppearance = <(String, String), int>{};
  final meta = _stories(base, sm, stories, result, linesByAppearance);
  final expected = <_Key, Set<String>>{};
  final formLabels = <String, String>{};
  final voiceSource = inputs == null
      ? null
      : readJson('${inputs.path}/charword_table.json')['voiceLangDict'] as Json;
  final artChecks = inputs == null
      ? null
      : readJson('${inputs.path}/artwork.json');
  final details = cm['details'] as Json;
  final people = (index['people'] as List).cast<Json>();
  require(
    people.isNotEmpty &&
        people.length == details.length &&
        people.length == index['counts']['people'],
    '人物数量不一致',
  );
  for (final p in people) {
    final id = p['id'] as String;
    final name = characterDetailFilename(id);
    require(
      result.people.add(id) && p['detailFile'] == name,
      '重复人物或详情文件错误 $id',
    );
    final bytes = File('$base/characters/details/$name').readAsBytesSync();
    require(digest(bytes) == details[name], '人物详情哈希不一致 $name');
    final d = jsonDecode(utf8.decode(bytes)) as Json;
    require(d['id'] == id, '人物详情 ID 不一致 $id');
    // 只有明确的 404 才会被图片构建器缓存为 false。缺记录时可能是限流、
    // 超时或离线缓存不全，不能把已有图片静默降级为不可用。
    final verifiedUrls = <String>{};
    for (final art in d['artCandidates']) {
      final url = art['url'] as String;
      require(url.isNotEmpty && art['verified'] is bool, '$id 图片记录无效');
      if (artChecks != null) {
        require(
          artChecks[url] == art['verified'],
          '$id 缺少有效的图片校验记录 $url，请联网重试',
        );
      }
      if (art['verified'] == true) {
        verifiedUrls.add(url);
        if (art['thumbnailUrl'] != null) verifiedUrls.add(art['thumbnailUrl']);
      }
    }
    for (final key in ['portraitUrl', 'thumbnailUrl']) {
      final url = p[key] as String? ?? '';
      require(url.isEmpty || verifiedUrls.contains(url), '$id 的 $key 指向未验证图片');
    }
    final appearances = (d['appearances'] as List).cast<Json>();
    final byPerson = meta.personStories[id] ?? const <int>[];
    _same(
      appearances.map((a) => a['story'] as String),
      byPerson.map((i) => meta.stories[i].path),
      '人物 $id 出场',
    );
    for (final appearance in appearances) {
      final path = appearance['story'] as String;
      require(
        linesByAppearance.remove((id, path)) == appearance['lineCount'],
        '人物 $id 在 $path 的台词数与剧情分片不一致',
      );
    }
    require(
      appearances.length == p['storyCount'] &&
          appearances.fold<int>(0, (n, a) => n + (a['lineCount'] as int)) ==
              p['lineCount'],
      '出场计数错误 $id',
    );
    final forms = <String>{};
    for (final f in p['forms']) {
      final fid = f['id'] as String;
      require(fid.isNotEmpty && !formLabels.containsKey(fid), '形态重复 $fid');
      forms.add(fid);
      result.mappings['form/$fid'] = id;
      formLabels[fid] = f['label'];
    }
    final langs = (d['voiceLangs'] as Json?) ?? {};
    _same(forms, langs.keys, '$id 语音形态');
    for (final e in langs.entries) {
      final codes = <String>{};
      for (final l in e.value) {
        require(
          codes.add(l['lang']) &&
              (l['wordKey'] as String).isNotEmpty &&
              (l['lang'] != 'LINKAGE' ||
                  (l['audioDir'] as String? ?? '').isNotEmpty),
          '${e.key} 语音配置错误',
        );
      }
      require(codes.isNotEmpty, '${e.key} 缺少语种');
      if (voiceSource != null) {
        final source = voiceSource[e.key]['dict'] as Json;
        final emitted = {for (final l in e.value) l['lang']: l};
        _same(
          source.entries.map(
            (item) => (item.value['voiceLangType'] ?? item.key) as String,
          ),
          codes,
          '语种 ${e.key}',
        );
        for (final item in source.entries) {
          final info = item.value;
          final lang = info['voiceLangType'] ?? item.key;
          final actual = emitted[lang];
          final dir = CharacterCatalog.parseVoiceAudioDir(info['voicePath']);
          require(
            actual['wordKey'] == (info['wordkey'] ?? e.key) &&
                (actual['audioDir'] ?? '') == dir,
            '语音目录或 wordKey 与上游不同 ${e.key} $lang',
          );
        }
      }
    }
    for (final kind in ['module', 'voice', 'skin']) {
      final field = kind == 'skin' ? 'artCandidates' : '${kind}s';
      for (final a in d[field] ?? const []) {
        if (kind == 'skin' && a['kind'] != 'skin') continue;
        final fid = a['formId'] as String;
        final entry = a[kind == 'skin' ? 'skinId' : 'id'] as String;
        final key = (kind, id, fid, entry);
        require(
          forms.contains(fid) && entry.isNotEmpty && !expected.containsKey(key),
          '人物扩展条目无效 $key',
        );
        if (kind == 'skin') require(a['verified'] == true, '时装未通过图片校验 $key');
        expected[key] = {id};
        counts[kind] = (counts[kind] ?? 0) + 1;
      }
    }
  }
  counts['people'] = people.length;
  counts['peopleWithStories'] = people.where((p) => p['storyCount'] > 0).length;
  counts['forms'] = formLabels.length;
  require(
    linesByAppearance.isEmpty,
    '剧情存在未收录的出场 ${linesByAppearance.keys.take(3)}',
  );
  for (final pid in {
    ...meta.personStories.keys,
    ...meta.speakers.map((s) => s.personId).whereType<String>(),
  }) {
    require(result.people.contains(pid), '剧情引用未知人物 $pid');
  }
  _lore(base, lm, expected, formLabels, result);
  for (final kind in ['module', 'voice', 'skin', 'relic', 'squad', 'ending']) {
    require((counts[kind] ?? 0) > 0, '扩展资源整类缺失 $kind');
  }
  _editor(base, editor, result);
  return result;
}

StoryIndexMeta _stories(
  String base,
  Json manifest,
  Json stories,
  AssetSummary result,
  Map<(String, String), int> linesByAppearance,
) {
  final files = Json.of(manifest['files']);
  List<int> unpack(String name) {
    final info = files.remove(name);
    final bytes = File('$base/story_index/$name').readAsBytesSync();
    require(
      info != null &&
          info['sha256'] == digest(bytes) &&
          info['size'] == bytes.length,
      '剧情索引校验失败 $name',
    );
    final raw = gzip.decode(bytes);
    require(raw.length == info['rawSize'], '解压大小错误 $name');
    return raw;
  }

  final meta = StoryIndexMeta.fromJson(
    jsonDecode(utf8.decode(unpack('meta.json.gz'))),
  );
  final n = meta.stories.length;
  final coverage = manifest['coverage'];
  require(
    n == stories.length &&
        coverage['catalogStories'] == n &&
        coverage['indexedStories'] == n &&
        coverage['failedScripts'] == 0 &&
        coverage['missingScripts'] == 0 &&
        meta.bucketCount > 0 &&
        meta.storiesPerChunk > 0,
    '剧情索引不完整',
  );
  for (final (i, s) in meta.stories.indexed) {
    require(
      i == s.storyId &&
          s.chunkId == i ~/ meta.storiesPerChunk &&
          !result.scripts.containsKey(s.path) &&
          stories[s.path]?['scriptHash'] == s.scriptHash,
      '剧情路径或脚本哈希不一致 ${s.path}',
    );
    result.scripts[s.path] = s.scriptHash;
  }
  for (final s in meta.speakers) {
    result.mappings['speaker/${s.rawName}'] = s.personId ?? '';
    if (s.personId == null) result.unknownSpeakers.add(s.rawName);
  }
  String pad(int i) => i.toString().padLeft(2, '0');
  for (var i = 0; i * meta.storiesPerChunk < n; i++) {
    final blocks = decodeStoryChunk(
      Uint8List.fromList(unpack('chunks/c_${pad(i)}.bin.gz')),
    );
    for (final s
        in meta.stories
            .skip(i * meta.storiesPerChunk)
            .take(meta.storiesPerChunk)) {
      final block = blocks.remove(s.storyId);
      require(
        block != null &&
            block.lines.length == s.lineCount &&
            block.lines.every((l) => l.speakerId < meta.speakers.length),
        '剧情分片错误 ${s.path}',
      );
      for (final line in block!.lines) {
        if (line.speakerId < 0) continue;
        final pid = meta.speakers[line.speakerId].personId;
        if (pid != null) {
          final key = (pid, s.path);
          linesByAppearance[key] = (linesByAppearance[key] ?? 0) + 1;
        }
      }
    }
    require(blocks.isEmpty, '剧情分片 $i 存在多余篇目');
  }
  for (var i = 0; i < meta.bucketCount; i++) {
    final bucket = decodePostingBucket(
      Uint8List.fromList(unpack('postings/b_${pad(i)}.bin.gz')),
    );
    for (final e in bucket.entries) {
      require(
        postingBucketOf(e.key, meta.bucketCount) == i &&
            e.value.isNotEmpty &&
            e.value.last < n,
        '剧情倒排引用无效 ${e.key}',
      );
    }
  }
  require(files.isEmpty, '剧情清单存在额外文件 ${files.keys}');
  result.counts['stories'] = n;
  result.counts['unassignedSpeakers'] = result.unknownSpeakers.length;
  return meta;
}

void _lore(
  String base,
  Json manifest,
  Map<_Key, Set<String>> expected,
  Map<String, String> formLabels,
  AssetSummary result,
) {
  final hashes = manifest['files'] as Json;
  require(
    digest(utf8.encode(jsonEncode(hashes))).substring(0, 16) ==
        manifest['version'],
    '扩展索引版本错误',
  );
  final remaining = Json.of(hashes);
  Uint8List checked(String name) {
    final bytes = File('$base/lore_extra/$name').readAsBytesSync();
    require(remaining.remove(name) == digest(bytes), '扩展资源哈希不一致 $name');
    return bytes;
  }

  final index = jsonDecode(utf8.decode(checked('roguelike/index.json')));
  require(index['schema'] == 1 && index['topics'].isNotEmpty, '集成战略主题索引无效');
  for (final topic in index['topics']) {
    final id = topic['id'] as String;
    require(
      RegExp(r'^[a-zA-Z0-9_]+$').hasMatch(id) && topic['file'] == '$id.json.gz',
      '无效主题 $id',
    );
    final detail = jsonDecode(
      utf8.decode(gzip.decode(checked('roguelike/$id.json.gz'))),
    );
    require(detail['id'] == id, '主题 ID 不一致 $id');
    for (final kind in ['relic', 'squad', 'ending']) {
      final entries = detail['${kind}s'] as List;
      require(entries.length == topic['${kind}Count'], '主题数量错误 $id $kind');
      result.counts[kind] = (result.counts[kind] ?? 0) + entries.length;
      for (final a in entries) {
        final key = ('roguelike', id, kind, a['id'] as String);
        require(!expected.containsKey(key), '重复条目 $key');
        final pids = <String>{
          for (final m in a['members'] ?? const []) m['personId'] as String,
        };
        require(result.people.containsAll(pids), '未知小队成员 $key');
        if (kind == 'relic') {
          require(
            a['verified'] == true && (a['iconUrl'] as String? ?? '').isNotEmpty,
            '藏品图标未验证 $key',
          );
        }
        for (final chat in a['chats'] ?? const []) {
          require(
            chat['storyId'] == null ||
                (chat['lines'] as List?)?.isNotEmpty == true,
            '小队脚本为空 $key',
          );
        }
        for (final entry in a['entries'] ?? const []) {
          require(
            (entry['text'] as String? ?? '').trim().isNotEmpty,
            '结局正文为空 $key',
          );
        }
        expected[key] = pids;
      }
    }
  }
  final extra = LoreExtraSearchIndex.decodeCompressed(
    checked('search_index.bin.gz'),
  );
  require(
    remaining.isEmpty &&
        extra.docs.isNotEmpty &&
        extra.version == loreExtraIndexFormatVersion,
    '扩展清单或索引格式错误',
  );
  final rebuilt = LoreExtraSearchIndex.build(extra.docs);
  void checkPostings(
    Map<String, List<int>> want,
    Map<String, List<int>> got,
    String label,
  ) {
    require(want.length == got.length, '$label 倒排键数量错误');
    for (final e in want.entries) {
      final ids = got[e.key];
      require(
        ids != null &&
            ids.length == e.value.length &&
            ids.indexed.every((pair) => e.value[pair.$1] == pair.$2),
        '$label 倒排内容错误 ${e.key}',
      );
    }
  }

  checkPostings(rebuilt.postings, extra.postings, '扩展分词');
  checkPostings(rebuilt.personDocs, extra.personDocs, '扩展人物');
  for (final doc in extra.docs) {
    final key = doc.source == LoreExtraSourceType.roguelike
        ? ('roguelike', doc.topicId, doc.subType, doc.entryId)
        : (doc.source.code, doc.personId, doc.formId, doc.entryId);
    final owners = expected.remove(key);
    if (owners == null) throw FormatException('扩展索引引用不存在或重复 $key');
    _same(owners, doc.effectivePersonIds, '$key 人物关联');
    if (doc.formId.isNotEmpty) {
      require(
        (doc.formName.isEmpty ? doc.personName : doc.formName) ==
            formLabels[doc.formId],
        '形态名不一致 $key',
      );
    }
  }
  require(expected.isEmpty, '缺少扩展索引条目 ${expected.keys.take(5)}');
  result.counts['docs'] = extra.docs.length;
}

void _editor(String base, Json editor, AssetSummary result) {
  require(
    editor['version'] == computeMaterialIndexVersion(editor),
    '素材索引内容版本错误',
  );
  final media = readJson('$base/editor/media_catalog.json');
  final art = editor['characterArt'] as Json;
  _same(
    art.keys,
    (media['characters'] as Json).keys.map((k) => k.toLowerCase()),
    '编辑器立绘表',
  );
  for (final e in art.entries) {
    final pids = [
      if (e.value['personId'] != null) e.value['personId'],
      ...?e.value['sharedPersonIds'] as List?,
    ];
    require(result.people.containsAll(pids), '${e.key} 立绘引用未知人物');
    result.mappings['art/${e.key}'] = pids.join(',');
    if (pids.isEmpty) result.unmappedArt.add(e.key);
  }
  final vars = {
    for (final e in (media['variables'] as Json).entries)
      e.key.toLowerCase(): e.value,
  };
  for (final k in (editor['audio'] as Json).keys) {
    if (!k.startsWith(r'$')) continue;
    final path = vars[k.substring(1)] as String?;
    if (path == null) {
      // 官方脚本引用了这三个旧键，当前上游变量表没有对应记录。新增缺口必须复核。
      const legacy = {
        r'$p_atk_smg_n',
        r'$sys_friend_intro',
        r'$sys_friend_loop',
      };
      require(legacy.contains(k), '新增缺失音频变量 $k');
      result.warnings.add('缺少音频变量 $k');
    } else {
      require(
        path.toLowerCase().startsWith('sound_beta_2/') ||
            path.startsWith('@') ||
            path.startsWith('https://') ||
            path.startsWith('http://'),
        '素材音频路径无效 $k',
      );
    }
  }
  for (final k in (media['backgroundPpu'] as Json).keys) {
    require(editor['backgrounds'].containsKey(k.toLowerCase()), '背景未索引 $k');
  }
  result.counts['unmappedArt'] = result.unmappedArt.length;
  for (final k in ['characterArt', 'audio', 'cgs', 'backgrounds']) {
    result.counts[k] = (editor[k] as Json).length;
  }
}

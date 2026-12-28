import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'character_mapper.dart';
import 'exporter.dart';
import 'script_scanner.dart';

const _help = '''剧情编辑器素材语义索引与离线目录构建工具（纯 Dart CLI）
dart run tool/editor_materials/build.dart [选项]
  --cache DIR           上游资源表缓存目录，默认 .cache/editor-materials
  --stories-cache DIR   官方剧情脚本缓存目录，默认 .cache/character-archive/stories
  --story-review FILE   指定本地 story_review_table.json 路径
  --characters-dir DIR  随包人物档案目录，默认 assets/characters
  --data-dir DIR        人工复核表目录，默认 tool/data
  --out DIR             随包资产输出目录，默认 assets/editor
  --report-dir DIR      构建报告与候选 CSV 输出目录，默认 build/editor_materials
  --concurrency N       脚本缺失补拉并发 1–16，默认 8
  --offline             完全离线复现，缺失缓存直接失败
  --refresh             强制刷新上游资源表，不与 --offline 同用
  --export-candidates   同步导出 scene_candidates.csv / bgm_stories.csv / expression_candidates.csv
  --help                显示帮助
''';

const defaultMaterialThresholds = <String, int>{
  'commonCharacterMinScripts': 30,
  'commonCharacterTopN': 40,
  'commonBackgroundMinScripts': 20,
  'commonCgMinScripts': 3,
};

class EditorMaterialsBuildOptions {
  EditorMaterialsBuildOptions(List<String> args) {
    for (var i = 0; i < args.length; i++) {
      final key = args[i];
      if (const [
        '--help',
        '--offline',
        '--refresh',
        '--export-candidates',
      ].contains(key)) {
        flags.add(key);
      } else if (const [
        '--cache',
        '--stories-cache',
        '--story-review',
        '--characters-dir',
        '--data-dir',
        '--out',
        '--report-dir',
        '--concurrency',
      ].contains(key)) {
        if (++i >= args.length || args[i].startsWith('--')) {
          throw FormatException('$key 缺少参数');
        }
        values[key] = args[i];
      } else {
        throw FormatException('未知选项：$key');
      }
    }
    if (offline && refresh) {
      throw const FormatException('--offline 与 --refresh 不能同用');
    }
    if (values.containsKey('--concurrency')) {
      final parsed = int.tryParse(values['--concurrency']!);
      if (parsed == null || parsed < 1 || parsed > 16) {
        throw const FormatException('--concurrency 必须是 1–16 的整数');
      }
    }
  }

  final Map<String, String> values = {};
  final Set<String> flags = {};

  String get cache => values['--cache'] ?? '.cache/editor-materials';
  String get storiesCache =>
      values['--stories-cache'] ?? '.cache/character-archive/stories';
  String? get storyReview => values['--story-review'];
  String get charactersDir => values['--characters-dir'] ?? 'assets/characters';
  String get dataDir => values['--data-dir'] ?? 'tool/data';
  String get outDir => values['--out'] ?? 'assets/editor';
  String get reportDir => values['--report-dir'] ?? 'build/editor_materials';
  int get concurrency => int.parse(values['--concurrency'] ?? '8');
  bool get offline => flags.contains('--offline');
  bool get refresh => flags.contains('--refresh');
  bool get exportCandidatesFlag => flags.contains('--export-candidates');
  bool get help => flags.contains('--help');
}

/// 单条人工复核场景（背景或 CG）元数据。
class CuratedSceneEntry {
  const CuratedSceneEntry({
    required this.label,
    required this.category,
    required this.aliases,
    this.summary = '',
    this.tags = const [],
  });

  final String label;
  final String category;
  final List<String> aliases;
  final String summary;
  final List<String> tags;
}

/// 角色立绘表情差分语义表 `tool/data/editor_expressions.json`。
///
/// 结构为 `baseKey（小写） -> 差分后缀（如 #1、#2$2） -> 简短中文表情标签`。
class CuratedExpressions {
  const CuratedExpressions({required this.entries});

  final Map<String, Map<String, String>> entries;

  static const CuratedExpressions empty = CuratedExpressions(entries: {});
}

/// 校验并解析 `editor_expressions.json`，确保所有基础键均存在于已知立绘集合中。
CuratedExpressions parseCuratedExpressions(
  Object? raw, {
  required Set<String> knownCharacterArt,
}) {
  if (raw is! Map<String, dynamic>) {
    throw const FormatException('editor_expressions.json 必须是 JSON 对象');
  }
  final known = {
    for (final key in knownCharacterArt) key.trim().toLowerCase(),
  };
  final suffixPattern = RegExp(r'^#\d+(?:\$\d+)?$');
  final result = SplayTreeMap<String, Map<String, String>>();
  for (final entry in raw.entries) {
    final baseKey = entry.key.trim().toLowerCase();
    if (baseKey.isEmpty) {
      throw const FormatException('editor_expressions.json 包含空基础键');
    }
    if (result.containsKey(baseKey)) {
      throw FormatException('editor_expressions.json 存在大小写重复键：${entry.key}');
    }
    if (!known.contains(baseKey)) {
      throw FormatException('editor_expressions.json 包含不存在的立绘键：${entry.key}');
    }
    final spec = entry.value;
    if (spec is! Map<String, dynamic>) {
      throw FormatException('editor_expressions.json.${entry.key} 必须是对象');
    }
    final variants = SplayTreeMap<String, String>();
    for (final variant in spec.entries) {
      final suffix = variant.key.trim();
      if (!suffixPattern.hasMatch(suffix)) {
        throw FormatException(
          'editor_expressions.json.${entry.key} 包含非法差分键：${variant.key}',
        );
      }
      final label = variant.value is String
          ? (variant.value as String).trim()
          : '';
      if (label.isEmpty) {
        throw FormatException(
          'editor_expressions.json.${entry.key}.$suffix 必须是非空字符串',
        );
      }
      variants[suffix] = label;
    }
    if (variants.isNotEmpty) {
      result[baseKey] = Map.unmodifiable(variants);
    }
  }
  return CuratedExpressions(entries: result);
}

/// 人工复核音频语义表 `tool/data/editor_audio.json`（与场景表同构）。
class CuratedAudio {
  const CuratedAudio({required this.entries});

  final Map<String, CuratedSceneEntry> entries;

  static const CuratedAudio empty = CuratedAudio(entries: {});
}

/// 校验并解析 `editor_audio.json`，确保所有键均存在于已知音频集合中。
///
/// 音频键沿用索引中的形式（`$` 前缀与 `sound_beta_2/...` 路径前缀都保留），
/// 因此这里不做剥离，只做去空格与小写归一。
CuratedAudio parseCuratedAudio(
  Object? raw, {
  required Set<String> knownAudio,
}) {
  if (raw is! Map<String, dynamic>) {
    throw const FormatException('editor_audio.json 必须是 JSON 对象');
  }
  final known = {
    for (final key in knownAudio) key.trim().toLowerCase(),
  };
  final result = SplayTreeMap<String, CuratedSceneEntry>();
  for (final entry in raw.entries) {
    final normalized = entry.key.trim().toLowerCase();
    if (normalized.isEmpty) {
      throw const FormatException('editor_audio.json 包含空键');
    }
    if (result.containsKey(normalized)) {
      throw FormatException('editor_audio.json 存在大小写重复键：${entry.key}');
    }
    if (!known.contains(normalized)) {
      throw FormatException('editor_audio.json 包含不存在的音频键：${entry.key}');
    }
    final spec = entry.value;
    if (spec is! Map<String, dynamic>) {
      throw FormatException('editor_audio.json.${entry.key} 必须是对象');
    }
    final label = (spec['label'] as String? ?? '').trim();
    final category = (spec['category'] as String? ?? '').trim();
    final rawAliases = spec['aliases'];
    final aliases = <String>[];
    if (rawAliases != null) {
      if (rawAliases is! List) {
        throw FormatException(
          'editor_audio.json.${entry.key}.aliases 必须是数组',
        );
      }
      for (final item in rawAliases) {
        if (item is! String || item.trim().isEmpty) {
          throw FormatException(
            'editor_audio.json.${entry.key}.aliases 必须是非空字符串',
          );
        }
        aliases.add(item.trim());
      }
    }
    if (label.isEmpty && category.isEmpty && aliases.isEmpty) {
      throw FormatException(
        'editor_audio.json.${entry.key} 至少需要 label、category 或 aliases',
      );
    }
    result[normalized] = CuratedSceneEntry(
      label: label,
      category: category,
      aliases: List.unmodifiable(aliases),
    );
  }
  return CuratedAudio(entries: result);
}
/// 人工复核场景表 `tool/data/editor_scenes.json`。
class CuratedScenes {
  const CuratedScenes({required this.backgrounds, required this.cgs});

  final Map<String, CuratedSceneEntry> backgrounds;
  final Map<String, CuratedSceneEntry> cgs;
}

/// 校验并解析 `editor_scenes.json`，确保所有键均存在于已知背景/CG 集合中。
CuratedScenes parseCuratedScenes(
  Object? raw, {
  required Set<String> knownBackgrounds,
  required Set<String> knownCgs,
}) {
  if (raw is! Map<String, dynamic>) {
    throw const FormatException('editor_scenes.json 必须是 JSON 对象');
  }
  for (final key in raw.keys) {
    if (key != 'backgrounds' && key != 'cgs') {
      throw FormatException('editor_scenes.json 包含未知顶级字段：$key');
    }
  }

  Map<String, CuratedSceneEntry> parseBucket(
    String section,
    Object? value,
    Set<String> knownKeys,
  ) {
    final result = SplayTreeMap<String, CuratedSceneEntry>();
    if (value == null) return result;
    if (value is! Map<String, dynamic>) {
      throw FormatException('editor_scenes.json 的 $section 必须是 JSON 对象');
    }
    for (final entry in value.entries) {
      final normalized = entry.key.trim().toLowerCase();
      if (normalized.isEmpty) {
        throw FormatException('editor_scenes.json 的 $section 包含空键');
      }
      if (result.containsKey(normalized)) {
        throw FormatException(
          'editor_scenes.json 的 $section 存在大小写重复键：${entry.key}',
        );
      }
      if (!knownKeys.contains(normalized)) {
        throw FormatException(
          'editor_scenes.json 的 $section 包含不存在的资源键：${entry.key}',
        );
      }
      final spec = entry.value;
      if (spec is! Map<String, dynamic>) {
        throw FormatException(
          'editor_scenes.json 的 $section.${entry.key} 必须是对象',
        );
      }
      final label = (spec['label'] as String? ?? '').trim();
      final category = (spec['category'] as String? ?? '').trim();
      final summary = (spec['summary'] as String? ?? '').trim();
      if (spec['summary'] != null && spec['summary'] is! String) {
        throw FormatException(
          'editor_scenes.json 的 $section.${entry.key}.summary 必须是字符串',
        );
      }
      final rawAliases = spec['aliases'];
      final aliases = <String>[];
      if (rawAliases != null) {
        if (rawAliases is! List) {
          throw FormatException(
            'editor_scenes.json 的 $section.${entry.key}.aliases 必须是数组',
          );
        }
        for (final item in rawAliases) {
          if (item is! String || item.trim().isEmpty) {
            throw FormatException(
              'editor_scenes.json 的 $section.${entry.key}.aliases 必须是非空字符串',
            );
          }
          final trimmed = item.trim();
          if (!aliases.contains(trimmed)) aliases.add(trimmed);
        }
      }
      final rawTags = spec['tags'];
      final tags = <String>[];
      if (rawTags != null) {
        if (rawTags is! List) {
          throw FormatException(
            'editor_scenes.json 的 $section.${entry.key}.tags 必须是数组',
          );
        }
        for (final item in rawTags) {
          if (item is! String || item.trim().isEmpty) {
            throw FormatException(
              'editor_scenes.json 的 $section.${entry.key}.tags 必须是非空字符串',
            );
          }
          final trimmed = item.trim();
          if (!tags.contains(trimmed)) tags.add(trimmed);
        }
      }
      if (label.isEmpty &&
          category.isEmpty &&
          aliases.isEmpty &&
          summary.isEmpty &&
          tags.isEmpty) {
        throw FormatException(
          'editor_scenes.json 的 $section.${entry.key} 至少需要 label、category、aliases、summary 或 tags',
        );
      }
      result[normalized] = CuratedSceneEntry(
        label: label,
        category: category,
        aliases: List.unmodifiable(aliases),
        summary: summary,
        tags: List.unmodifiable(tags),
      );
    }
    return result;
  }

  return CuratedScenes(
    backgrounds: parseBucket(
      'backgrounds',
      raw['backgrounds'],
      knownBackgrounds,
    ),
    cgs: parseBucket('cgs', raw['cgs'], knownCgs),
  );
}

/// 构造离线可由 `MediaCatalog` 直接读取的三张原表紧凑对象。
///
/// 去除 `MediaCatalog` 未使用的 `bodies` 冗余字段，严格保留原始大小写、
/// `alias` / `name` / `index` / `body` / `group` / `groups` 坐标与全部路径。
Map<String, dynamic> buildCompactMediaCatalog({
  required Map<String, dynamic> characters,
  required Map<String, dynamic> variables,
  required Map<String, dynamic> backgroundPpu,
}) {
  final compactCharacters = SplayTreeMap<String, dynamic>();
  for (final key in characters.keys.toList()..sort()) {
    final value = characters[key];
    if (value is! Map<String, dynamic>) continue;
    final entry = <String, dynamic>{};
    if (value.containsKey('size')) entry['size'] = value['size'];
    if (value.containsKey('pos')) entry['pos'] = value['pos'];
    if (value.containsKey('groups')) entry['groups'] = value['groups'];
    if (value.containsKey('array')) entry['array'] = value['array'];
    compactCharacters[key] = entry;
  }

  final sortedVariables = SplayTreeMap<String, dynamic>();
  for (final key in variables.keys.toList()..sort()) {
    sortedVariables[key] = variables[key];
  }

  final sortedBackgrounds = SplayTreeMap<String, dynamic>();
  for (final key in backgroundPpu.keys.toList()..sort()) {
    sortedBackgrounds[key] = backgroundPpu[key];
  }

  return <String, dynamic>{
    'characters': compactCharacters,
    'variables': sortedVariables,
    'backgroundPpu': sortedBackgrounds,
  };
}

/// 规范化构造 `assets/editor/material_index.json` 并计算确定性 SHA-256 版本号。
Map<String, dynamic> buildMaterialIndex({
  required String characterArchiveVersion,
  required CharacterMappingResult mapping,
  required ScriptMaterialScanner scanner,
  required Map<String, dynamic> backgroundPpu,
  required Set<String> exploreCgKeys,
  required CuratedScenes scenes,
  CuratedAudio audioData = CuratedAudio.empty,
  CuratedExpressions expressionsData = CuratedExpressions.empty,
  Map<String, int> thresholds = defaultMaterialThresholds,
}) {
  final characterArt = SplayTreeMap<String, dynamic>();
  for (final entry in mapping.attributions.entries) {
    final baseKey = entry.key;
    final attr = entry.value;
    final usage = scanner.characterArt[baseKey];
    final stories = usage?.topStories() ?? const <String>[];
    final expressions = expressionsData.entries[baseKey];
    characterArt[baseKey] = <String, dynamic>{
      if (attr.personId != null) 'personId': attr.personId,
      if (attr.sharedPersonIds.isNotEmpty)
        'sharedPersonIds': attr.sharedPersonIds,
      'kind': attr.kind,
      if (usage != null && usage.scriptCount > 0)
        'scriptCount': usage.scriptCount,
      if (stories.isNotEmpty) 'stories': stories,
      if (expressions != null && expressions.isNotEmpty)
        'expressions': expressions,
    };
  }

  final allBackgroundKeys = SplayTreeSet<String>()
    ..addAll(backgroundPpu.keys.map((k) => k.trim().toLowerCase()))
    ..addAll(scanner.backgrounds.keys)
    ..addAll(scenes.backgrounds.keys);

  final backgrounds = SplayTreeMap<String, dynamic>();
  for (final key in allBackgroundKeys) {
    if (key.isEmpty) continue;
    final usage = scanner.backgrounds[key];
    final stories = usage?.topStories() ?? const <String>[];
    final scene = scenes.backgrounds[key];
    backgrounds[key] = <String, dynamic>{
      if (usage != null && usage.scriptCount > 0)
        'scriptCount': usage.scriptCount,
      if (stories.isNotEmpty) 'stories': stories,
      if (scene != null && scene.label.isNotEmpty) 'label': scene.label,
      if (scene != null && scene.category.isNotEmpty)
        'category': scene.category,
      if (scene != null && scene.aliases.isNotEmpty) 'aliases': scene.aliases,
      if (scene != null && scene.summary.isNotEmpty) 'summary': scene.summary,
      if (scene != null && scene.tags.isNotEmpty) 'tags': scene.tags,
    };
  }

  final allCgKeys = SplayTreeSet<String>()
    ..addAll(exploreCgKeys.map((k) => k.trim().toLowerCase()))
    ..addAll(scanner.cgs.keys)
    ..addAll(scenes.cgs.keys);

  final cgs = SplayTreeMap<String, dynamic>();
  for (final key in allCgKeys) {
    if (key.isEmpty) continue;
    final usage = scanner.cgs[key];
    final stories = usage?.topStories() ?? const <String>[];
    final scene = scenes.cgs[key];
    cgs[key] = <String, dynamic>{
      if (usage != null && usage.scriptCount > 0)
        'scriptCount': usage.scriptCount,
      if (stories.isNotEmpty) 'stories': stories,
      if (scene != null && scene.label.isNotEmpty) 'label': scene.label,
      if (scene != null && scene.category.isNotEmpty)
        'category': scene.category,
      if (scene != null && scene.aliases.isNotEmpty) 'aliases': scene.aliases,
      if (scene != null && scene.summary.isNotEmpty) 'summary': scene.summary,
      if (scene != null && scene.tags.isNotEmpty) 'tags': scene.tags,
    };
  }
  final allAudioKeys = SplayTreeSet<String>()
    ..addAll(scanner.audio.keys)
    ..addAll(audioData.entries.keys);

  final audio = SplayTreeMap<String, dynamic>();
  for (final key in allAudioKeys) {
    final usage = scanner.audio[key];
    if (usage != null && usage.scriptCount <= 0) continue;
    final stories = usage?.topStories() ?? const <String>[];
    final curated = audioData.entries[key];
    audio[key] = <String, dynamic>{
      if (usage != null && usage.scriptCount > 0)
        'scriptCount': usage.scriptCount,
      if (stories.isNotEmpty) 'stories': stories,
      if (curated != null && curated.label.isNotEmpty) 'label': curated.label,
      if (curated != null && curated.category.isNotEmpty)
        'category': curated.category,
      if (curated != null && curated.aliases.isNotEmpty)
        'aliases': curated.aliases,
    };
  }
  final sortedThresholds = SplayTreeMap<String, int>.from(thresholds);
  final payloadForHash = <String, dynamic>{
    'schema': 1,
    'characterArchiveVersion': characterArchiveVersion,
    'thresholds': sortedThresholds,
    'characterArt': characterArt,
    'backgrounds': backgrounds,
    'cgs': cgs,
    'audio': audio,
  };
  final version = computeMaterialIndexVersion(payloadForHash);

  return <String, dynamic>{
    'schema': 1,
    'version': version,
    'characterArchiveVersion': characterArchiveVersion,
    'thresholds': sortedThresholds,
    'characterArt': characterArt,
    'backgrounds': backgrounds,
    'cgs': cgs,
    'audio': audio,
  };
}

/// 对规范化内容计算 SHA-256 前 16 位十六进制版本号（忽略 `version` 字段本身）。
String computeMaterialIndexVersion(Map<String, dynamic> index) {
  final canonical = _canonicalize({
    for (final entry in index.entries)
      if (entry.key != 'version') entry.key: entry.value,
  });
  final digest = sha256.convert(utf8.encode(jsonEncode(canonical))).toString();
  return digest.substring(0, 16);
}

Object? _canonicalize(Object? value) {
  if (value is Map) {
    final sorted = SplayTreeMap<String, Object?>();
    for (final entry in value.entries) {
      sorted[entry.key.toString()] = _canonicalize(entry.value);
    }
    return sorted;
  }
  if (value is List) {
    return [for (final item in value) _canonicalize(item)];
  }
  return value;
}

/// 诊断检查同一人物下不同基础键的立绘签名集合（仅用于报告核对，不合并立绘）。
List<Map<String, dynamic>> findIdenticalSignaturePairs({
  required Map<String, dynamic> charactersTable,
  required CharacterMappingResult mapping,
}) {
  final byPerson = <String, List<String>>{};
  for (final attr in mapping.attributions.values) {
    final pid = attr.personId;
    if (pid == null) continue;
    byPerson.putIfAbsent(pid, () => []).add(attr.baseKey);
  }

  String? signatureForBase(String rawKey) {
    final data = charactersTable[rawKey];
    if (data is! Map<String, dynamic>) return null;
    final items = (data['array'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .toList();
    if (items.isEmpty) return null;
    final groups = data['groups'] as List? ?? const [];
    final sigs = SplayTreeSet<String>();
    for (final item in items) {
      final group = (item['group'] as num?)?.toInt() ?? -1;
      if (group < 0) {
        final image =
            item['image']?.toString() ?? item['name']?.toString() ?? '';
        sigs.add('single:$image');
      } else if (group < groups.length && groups[group] is Map) {
        final cfg = groups[group] as Map;
        final rect = cfg['faceRect'] as Map? ?? const {};
        sigs.add(
          'overlay:${cfg['base']}|${item['face']}|'
          '${rect['x']},${rect['y']},${rect['w']},${rect['h']}',
        );
      }
    }
    return sigs.join(';');
  }

  final duplicates = <Map<String, dynamic>>[];
  for (final entry in byPerson.entries) {
    if (entry.value.length < 2) continue;
    final bySig = <String, List<String>>{};
    for (final baseKey in entry.value..sort()) {
      final rawKey = mapping.attributions[baseKey]!.rawKey;
      final sig = signatureForBase(rawKey);
      if (sig == null || sig.isEmpty) continue;
      bySig.putIfAbsent(sig, () => []).add(baseKey);
    }
    for (final keys in bySig.values) {
      if (keys.length > 1) {
        duplicates.add({'personId': entry.key, 'baseKeys': keys});
      }
    }
  }
  duplicates.sort(
    (a, b) => (a['personId'] as String).compareTo(b['personId'] as String),
  );
  return duplicates;
}

/// 诊断扫描尚未归属到干员、但在单人站台时说话人高比例命中干员的 `avg_npc_*` 键。
///
/// 仅输出候选清单供人工复核，不自动写入归属表。
List<Map<String, dynamic>> findUnboundOperatorAvgCandidates({
  required CharacterMappingResult mapping,
  required CharacterArchiveSnapshot archive,
  required ScriptMaterialScanner scanner,
  double minRatio = 0.6,
  int minMatchedLines = 5,
}) {
  final operatorByName = <String, String>{};
  final operatorAmbiguous = <String>{};
  for (final person in archive.people) {
    if (person.kind != 'operator') continue;
    for (final rawName in [person.name, ...person.aliases]) {
      final key = rawName.trim().toLowerCase();
      if (key.isEmpty) continue;
      final existing = operatorByName[key];
      if (existing != null && existing != person.id) {
        operatorAmbiguous.add(key);
      } else {
        operatorByName[key] = person.id;
      }
    }
  }
  for (final key in operatorAmbiguous) {
    operatorByName.remove(key);
  }

  final candidates = <Map<String, dynamic>>[];
  for (final entry in scanner.npcArtSpeakerCounts.entries) {
    final baseKey = entry.key;
    final attr = mapping.attributions[baseKey];
    if (attr == null || attr.personId != null) continue;
    final counts = entry.value;
    var totalLines = 0;
    final matchedByOp = <String, int>{};
    for (final speakerEntry in counts.entries) {
      totalLines += speakerEntry.value;
      final opId = operatorByName[speakerEntry.key.trim().toLowerCase()];
      if (opId != null) {
        matchedByOp.update(opId, (v) => v + speakerEntry.value, ifAbsent: () => speakerEntry.value);
      }
    }
    if (totalLines <= 0 || matchedByOp.isEmpty) continue;
    final ranked = matchedByOp.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        return byCount != 0 ? byCount : a.key.compareTo(b.key);
      });
    final best = ranked.first;
    final ratio = best.value / totalLines;
    if (best.value >= minMatchedLines && ratio >= minRatio) {
      final person = archive.peopleById[best.key];
      candidates.add({
        'baseKey': baseKey,
        'candidatePersonId': best.key,
        'candidateName': person?.name ?? best.key,
        'matchedLines': best.value,
        'totalLines': totalLines,
        'ratio': double.parse(ratio.toStringAsFixed(4)),
      });
    }
  }
  candidates.sort((a, b) => (a['baseKey'] as String).compareTo(b['baseKey'] as String));
  return candidates;
}

/// 上游资源表、explore CG 列表、剧情目录与脚本缓存读取器。
class EditorMaterialSourceLoader {
  EditorMaterialSourceLoader(this.options, this.client);

  final EditorMaterialsBuildOptions options;
  final http.Client client;
  final Map<String, dynamic> sources = SplayTreeMap();

  static final Uri storyVariablesUri = Uri.parse(
    'https://torappu.prts.wiki/gamedata/latest/story/story_variables.json',
  );
  static final Uri characterTableUri = Uri.parse(
    'https://torappu.prts.wiki/assets/avg/character.json',
  );
  static final Uri backgroundTableUri = Uri.parse(
    'https://torappu.prts.wiki/assets/avg/background.json',
  );
  static final Uri storyReviewTableUri = Uri.parse(
    'https://torappu.prts.wiki/gamedata/latest/excel/story_review_table.json',
  );
  static final Uri exploreEndpoint = Uri.https(
    'torappu.prts.wiki',
    '/api/v1/story-resources/explore',
  );
  static final List<Uri> storyBases = [
    Uri.parse('https://torappu.prts.wiki/gamedata/latest/story/'),
    Uri.parse(
      'https://cdn.jsdelivr.net/gh/yuanyan3060/ArknightsGameResource@main/gamedata/story/',
    ),
    Uri.parse(
      'https://raw.githubusercontent.com/yuanyan3060/ArknightsGameResource/main/gamedata/story/',
    ),
  ];

  void _validate(List<int> bytes, String path) {
    final text = utf8.decode(bytes).replaceFirst('\uFEFF', '').trim();
    if (text.isEmpty || text.startsWith('<')) {
      throw FormatException('缓存或数据源返回空内容或 HTML：$path');
    }
    if (path.endsWith('.json')) jsonDecode(text);
  }

  Future<List<int>> _loadBytes(File file, List<Uri> candidates) async {
    if (!options.refresh && await file.exists()) {
      final bytes = await file.readAsBytes();
      _validate(bytes, file.path);
      return bytes;
    }
    if (options.offline) {
      throw FileSystemException('离线缓存缺失', file.path);
    }
    Object? failure;
    for (final uri in candidates) {
      for (var attempt = 0; attempt < 3; attempt++) {
        try {
          final response = await client
              .get(
                uri,
                headers: {'User-Agent': 'ArkArchive-EditorMaterials/1.0'},
              )
              .timeout(const Duration(seconds: 30));
          if (response.statusCode == 404) {
            failure = HttpException('HTTP 404', uri: uri);
            break;
          }
          if (response.statusCode != 200) {
            throw HttpException('HTTP ${response.statusCode}', uri: uri);
          }
          _validate(response.bodyBytes, file.path);
          await _writeBytesAtomically(file, response.bodyBytes);
          return response.bodyBytes;
        } on Exception catch (error) {
          failure = error;
          if (attempt < 2) {
            await Future<void>.delayed(
              Duration(milliseconds: 300 * (attempt + 1)),
            );
          }
        }
      }
    }
    throw StateError('获取失败：${candidates.first}；$failure');
  }

  Future<Map<String, dynamic>> loadJsonTable(String filename, Uri uri) async {
    final file = File('${options.cache}/$filename');
    final bytes = await _loadBytes(file, [uri]);
    sources[filename] = {
      'url': uri.toString(),
      'sha256': sha256.convert(bytes).toString(),
    };
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) {
      throw FormatException('$filename 必须是 JSON 对象');
    }
    return decoded;
  }

  Future<Map<String, dynamic>> loadStoryReviewTable() async {
    final explicit = options.storyReview;
    if (explicit != null) {
      final file = File(explicit);
      if (!await file.exists()) {
        throw FileSystemException('指定的 story_review_table 不存在', explicit);
      }
      final bytes = await file.readAsBytes();
      _validate(bytes, file.path);
      sources['story_review_table.json'] = {
        'path': explicit,
        'sha256': sha256.convert(bytes).toString(),
      };
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('story_review_table.json 必须是 JSON 对象');
      }
      return decoded;
    }

    final localCache = File('${options.cache}/story_review_table.json');
    final archiveCache = File(
      '.cache/character-archive/story_review_table.json',
    );
    if (!options.refresh &&
        !await localCache.exists() &&
        await archiveCache.exists()) {
      final bytes = await archiveCache.readAsBytes();
      _validate(bytes, archiveCache.path);
      await _writeBytesAtomically(localCache, bytes);
    }
    return loadJsonTable('story_review_table.json', storyReviewTableUri);
  }

  Future<Set<String>> loadExploreCgKeys() async {
    final cacheFile = File('${options.cache}/explore_images.json');
    if (!options.refresh && await cacheFile.exists()) {
      final bytes = await cacheFile.readAsBytes();
      _validate(bytes, cacheFile.path);
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic> || decoded['keys'] is! List) {
        throw const FormatException('explore_images.json 缓存格式无效');
      }
      sources['explore_images.json'] = {
        'url': exploreEndpoint.toString(),
        'sha256': sha256.convert(bytes).toString(),
        'count': (decoded['keys'] as List).length,
      };
      return {
        for (final item in decoded['keys'] as List)
          if (item is String && item.trim().isNotEmpty)
            item.trim().toLowerCase(),
      };
    }

    if (options.offline) {
      throw FileSystemException(
        '离线模式下 explore_images.json 缓存缺失',
        cacheFile.path,
      );
    }

    const pageSize = 500;
    Future<Map<String, dynamic>> fetchPage(int page) async {
      final uri = exploreEndpoint.replace(
        queryParameters: {
          'type': 'image',
          'page': '$page',
          'pageSize': '$pageSize',
        },
      );
      Object? failure;
      for (var attempt = 0; attempt < 3; attempt++) {
        try {
          final response = await client
              .get(
                uri,
                headers: {'User-Agent': 'ArkArchive-EditorMaterials/1.0'},
              )
              .timeout(const Duration(seconds: 30));
          if (response.statusCode != 200) {
            throw HttpException('HTTP ${response.statusCode}', uri: uri);
          }
          final decoded = jsonDecode(utf8.decode(response.bodyBytes));
          if (decoded is! Map<String, dynamic>) {
            throw const FormatException('explore API 返回非对象');
          }
          return decoded;
        } on Exception catch (error) {
          failure = error;
          if (attempt < 2) {
            await Future<void>.delayed(
              Duration(milliseconds: 300 * (attempt + 1)),
            );
          }
        }
      }
      throw StateError('explore API 拉取失败（第 $page 页）：$failure');
    }

    final first = await fetchPage(1);
    final pageCount = first['pageCount'];
    if (pageCount is! int || pageCount < 1 || pageCount > 100) {
      throw const FormatException('PRTS CG explore 索引页数无效');
    }

    final keys = SplayTreeSet<String>();
    void collect(Map<String, dynamic> pageData) {
      final entries = pageData['entries'];
      if (entries is! List) {
        throw const FormatException('PRTS CG explore 索引缺少 entries');
      }
      for (final entry in entries) {
        if (entry is! Map || entry['resource'] is! Map) continue;
        final resource = entry['resource'] as Map;
        final id = resource['id'];
        if (resource['type'] == 'image' &&
            id is String &&
            RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(id)) {
          keys.add(id.toLowerCase());
        }
      }
    }

    collect(first);
    for (var page = 2; page <= pageCount; page++) {
      collect(await fetchPage(page));
    }

    final snapshot = <String, dynamic>{
      'pageCount': pageCount,
      'total': keys.length,
      'keys': keys.toList(growable: false),
    };
    final bytes = utf8.encode(jsonEncode(snapshot));
    await _writeBytesAtomically(cacheFile, bytes);
    sources['explore_images.json'] = {
      'url': exploreEndpoint.toString(),
      'sha256': sha256.convert(bytes).toString(),
      'count': keys.length,
    };
    return keys;
  }

  Future<List<int>> loadStory(String storyPath) => _loadBytes(
    File('${options.storiesCache}/$storyPath.txt'),
    storyBases.map((base) => base.resolve('$storyPath.txt')).toList(),
  );
}

var _tempCounter = 0;

Future<void> _writeBytesAtomically(File target, List<int> bytes) async {
  await target.parent.create(recursive: true);
  final tmp = File('${target.path}.tmp.$pid.${_tempCounter++}');
  try {
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(target.path);
  } on Object {
    if (await tmp.exists()) {
      try {
        await tmp.delete();
      } catch (_) {}
    }
    rethrow;
  }
}

/// 原子替换输出目录下的 `material_index.json` 与 `media_catalog.json`；
/// 任一步骤失败时保留既有资产文件不被破坏。
Future<void> writeEditorAssetsAtomically(
  Directory outDir, {
  required List<int> materialIndexBytes,
  required List<int> mediaCatalogBytes,
}) async {
  await outDir.create(recursive: true);
  final stage = await outDir.parent.createTemp('.editor-materials-stage-');
  Directory? backup;
  var keepBackup = false;
  const filenames = ['material_index.json', 'media_catalog.json'];

  try {
    await File('${stage.path}/material_index.json')
        .writeAsBytes(materialIndexBytes, flush: true);
    await File('${stage.path}/media_catalog.json')
        .writeAsBytes(mediaCatalogBytes, flush: true);

    backup = await outDir.parent.createTemp('.editor-materials-backup-');
    final backedUp = <String>[];
    for (final name in filenames) {
      final existing = File('${outDir.path}/$name');
      if (await existing.exists()) {
        await existing.copy('${backup.path}/$name');
        backedUp.add(name);
      }
    }

    try {
      for (final name in filenames) {
        final target = File('${outDir.path}/$name');
        await File('${stage.path}/$name').rename(target.path);
      }
    } on Object catch (error, stack) {
      try {
        for (final name in filenames) {
          final target = File('${outDir.path}/$name');
          final saved = File('${backup.path}/$name');
          if (await target.exists()) await target.delete();
          if (backedUp.contains(name) && await saved.exists()) {
            await saved.copy(target.path);
          }
        }
      } on Object catch (restoreError) {
        keepBackup = true;
        throw FileSystemException(
          '恢复旧资产失败：$restoreError；旧资产保留在备份目录',
          backup.path,
        );
      }
      Error.throwWithStackTrace(error, stack);
    }
  } finally {
    if (await stage.exists()) await stage.delete(recursive: true);
    if (backup != null && !keepBackup && await backup.exists()) {
      await backup.delete(recursive: true);
    }
  }
}

Future<void> _parallelFor<T>(
  List<T> items,
  int concurrency,
  Future<void> Function(T) action,
) async {
  var next = 0;
  await Future.wait([
    for (var worker = 0; worker < concurrency; worker++)
      () async {
        while (next < items.length) {
          final item = items[next++];
          await action(item);
        }
      }(),
  ]);
}

/// 全量构建结果对象（便于测试直接断言）。
class EditorMaterialsBuildResult {
  const EditorMaterialsBuildResult({
    required this.index,
    required this.catalog,
    required this.report,
    required this.exitCode,
  });

  final Map<String, dynamic> index;
  final Map<String, dynamic> catalog;
  final Map<String, dynamic> report;
  final int exitCode;
}

/// 执行编辑器素材语义索引与离线目录的全量构建。
Future<EditorMaterialsBuildResult> buildEditorMaterials(
  EditorMaterialsBuildOptions options,
  http.Client client, {
  bool verbose = true,
}) async {
  final loader = EditorMaterialSourceLoader(options, client);
  if (verbose) stdout.writeln('加载人物档案与上游资源映射表…');

  final archive = await loadCharacterArchive(Directory(options.charactersDir));

  final overridesFile = File('${options.dataDir}/editor_art_overrides.json');
  final sharedArtFile = File('${options.dataDir}/editor_art_shared.json');
  final scenesFile = File('${options.dataDir}/editor_scenes.json');
  final audioFile = File('${options.dataDir}/editor_audio.json');
  final expressionsFile = File('${options.dataDir}/editor_expressions.json');
  if (!await overridesFile.exists()) {
    throw FileSystemException('缺少立绘例外归属表', overridesFile.path);
  }
  if (!await scenesFile.exists()) {
    throw FileSystemException('缺少人工场景表', scenesFile.path);
  }
  if (!await audioFile.exists()) {
    throw FileSystemException('缺少人工音频语义表', audioFile.path);
  }
  final overridesBytes = await overridesFile.readAsBytes();
  final sharedArtBytes = await sharedArtFile.exists()
      ? await sharedArtFile.readAsBytes()
      : null;
  final scenesBytes = await scenesFile.readAsBytes();
  final audioBytes = await audioFile.readAsBytes();
  final expressionsBytes = await expressionsFile.exists()
      ? await expressionsFile.readAsBytes()
      : null;
  loader.sources['editor_art_overrides.json'] = {
    'sha256': sha256.convert(overridesBytes).toString(),
  };
  if (sharedArtBytes != null) {
    loader.sources['editor_art_shared.json'] = {
      'sha256': sha256.convert(sharedArtBytes).toString(),
    };
  }
  loader.sources['editor_scenes.json'] = {
    'sha256': sha256.convert(scenesBytes).toString(),
  };
  loader.sources['editor_audio.json'] = {
    'sha256': sha256.convert(audioBytes).toString(),
  };
  if (expressionsBytes != null) {
    loader.sources['editor_expressions.json'] = {
      'sha256': sha256.convert(expressionsBytes).toString(),
    };
  }

  final overrides = parseArtOverrides(
    jsonDecode(utf8.decode(overridesBytes)),
    archive.peopleById.keys.toSet(),
  );
  final sharedOverrides = sharedArtBytes == null
      ? const <String, List<String>>{}
      : parseSharedArtMap(
          jsonDecode(utf8.decode(sharedArtBytes)),
          archive.peopleById.keys.toSet(),
        );

  final variablesTable = await loader.loadJsonTable(
    'story_variables.json',
    EditorMaterialSourceLoader.storyVariablesUri,
  );
  final charactersTable = await loader.loadJsonTable(
    'character.json',
    EditorMaterialSourceLoader.characterTableUri,
  );
  final backgroundTable = await loader.loadJsonTable(
    'background.json',
    EditorMaterialSourceLoader.backgroundTableUri,
  );
  final exploreCgKeys = await loader.loadExploreCgKeys();
  final storyReviewTable = await loader.loadStoryReviewTable();

  final mapping = mapCharacterArt(
    charactersTable: charactersTable,
    archive: archive,
    overrides: overrides,
    sharedOverrides: sharedOverrides,
  );

  final stories = parseStoryReviewTable(storyReviewTable);
  final scanner = ScriptMaterialScanner(charactersTable: charactersTable);
  final failures = SplayTreeMap<String, String>();
  final buffers = <String, List<int>>{};
  var done = 0;

  if (verbose) stdout.writeln('扫描 ${stories.length} 篇官方剧情脚本…');
  for (var start = 0; start < stories.length; start += options.concurrency) {
    final batch = stories.skip(start).take(options.concurrency).toList();
    await _parallelFor(batch, options.concurrency, (entry) async {
      try {
        buffers[entry.path] = await loader.loadStory(entry.path);
      } on Object catch (error) {
        failures[entry.path] = error.toString();
      }
    });
    for (final entry in batch) {
      final bytes = buffers.remove(entry.path);
      if (bytes != null) {
        try {
          scanner.scanStory(
            storyPath: entry.path,
            chapterTitle: entry.chapter,
            source: utf8.decode(bytes),
          );
        } on Object catch (error) {
          failures[entry.path] = error.toString();
        }
      }
      done++;
    }
    if (verbose && (done % 400 == 0 || done == stories.length)) {
      stdout.writeln('扫描 $done/${stories.length}；失败 ${failures.length}');
    }
  }

  if (failures.isNotEmpty) {
    throw StateError(
      '剧情脚本扫描存在 ${failures.length} 篇失败：${failures.keys.take(5).join(', ')}',
    );
  }

  final knownBackgrounds = <String>{
    ...backgroundTable.keys.map((k) => k.trim().toLowerCase()),
    ...scanner.backgrounds.keys,
  };
  final knownCgs = <String>{...exploreCgKeys, ...scanner.cgs.keys};
  final scenes = parseCuratedScenes(
    jsonDecode(utf8.decode(scenesBytes)),
    knownBackgrounds: knownBackgrounds,
    knownCgs: knownCgs,
  );
  final audioData = parseCuratedAudio(
    jsonDecode(utf8.decode(audioBytes)),
    knownAudio: scanner.audio.keys.toSet(),
  );
  final expressionsData = expressionsBytes == null
      ? CuratedExpressions.empty
      : parseCuratedExpressions(
          jsonDecode(utf8.decode(expressionsBytes)),
          knownCharacterArt: mapping.attributions.keys.toSet(),
        );

  final index = buildMaterialIndex(
    characterArchiveVersion: archive.version,
    mapping: mapping,
    scanner: scanner,
    backgroundPpu: backgroundTable,
    exploreCgKeys: exploreCgKeys,
    scenes: scenes,
    audioData: audioData,
    expressionsData: expressionsData,
  );
  final catalog = buildCompactMediaCatalog(
    characters: charactersTable,
    variables: variablesTable,
    backgroundPpu: backgroundTable,
  );

  final materialIndexBytes = utf8.encode(jsonEncode(index));
  final mediaCatalogBytes = utf8.encode(jsonEncode(catalog));

  final knownCharBaseKeys = mapping.attributions.keys.toSet();
  final knownBgTableKeys = backgroundTable.keys
      .map((k) => k.trim().toLowerCase())
      .toSet();
  final scriptOnlyCharacters =
      scanner.characterArt.keys
          .where((k) => !knownCharBaseKeys.contains(k))
          .toList()
        ..sort();
  final scriptOnlyBackgrounds =
      scanner.backgrounds.keys
          .where((k) => !knownBgTableKeys.contains(k))
          .toList()
        ..sort();
  final identicalSignaturePairs = findIdenticalSignaturePairs(
    charactersTable: charactersTable,
    mapping: mapping,
  );
  final unboundOperatorAvgCandidates = findUnboundOperatorAvgCandidates(
    mapping: mapping,
    archive: archive,
    scanner: scanner,
  );

  final characterArtMap = index['characterArt'] as Map<String, dynamic>;
  final backgroundsMap = index['backgrounds'] as Map<String, dynamic>;
  final cgsMap = index['cgs'] as Map<String, dynamic>;
  final audioMap = index['audio'] as Map<String, dynamic>;

  final report = <String, dynamic>{
    'schema': 1,
    'materialIndexVersion': index['version'],
    'characterArchiveVersion': archive.version,
    'stories': {
      'expected': stories.length,
      'scanned': scanner.scannedStoryCount,
      'failed': failures.length,
      'failures': failures,
    },
    'counts': {
      'characterArt': characterArtMap.length,
      'characterArtMatched': mapping.attributions.values
          .where((a) => a.personId != null)
          .length,
      'characterArtWithUsage': scanner.characterArt.keys
          .where(knownCharBaseKeys.contains)
          .length,
      'backgrounds': backgroundsMap.length,
      'backgroundsFromTable': backgroundTable.length,
      'backgroundsWithUsage': scanner.backgrounds.length,
      'cgs': cgsMap.length,
      'cgsFromExplore': exploreCgKeys.length,
      'cgsWithUsage': scanner.cgs.length,
      'audio': audioMap.length,
      'variables': variablesTable.length,
    },
    'artifactBytes': {
      'materialIndex': materialIndexBytes.length,
      'mediaCatalog': mediaCatalogBytes.length,
    },
    'characterCoverage': mapping.coverage,
    'ambiguousArtKeys': mapping.ambiguousArtKeys,
    'unusedArtOverrides': mapping.unusedOverrides,
    'unmatchedAvgKeys': mapping.unmatchedAvgKeys,
    'unmatchedCharKeys': mapping.unmatchedCharKeys,
    'unmatchedOtherKeys': mapping.unmatchedOtherKeys,
    'scriptOnlyCharacters': scriptOnlyCharacters,
    'scriptOnlyBackgrounds': scriptOnlyBackgrounds,
    'identicalSignaturePairs': identicalSignaturePairs,
    'unboundOperatorAvgCandidates': unboundOperatorAvgCandidates,
    'sources': loader.sources,
  };

  final reportDir = Directory(options.reportDir);
  await reportDir.create(recursive: true);
  final reportBytes = utf8.encode(
    '${const JsonEncoder.withIndent('  ').convert(report)}\n',
  );
  await _writeBytesAtomically(
    File('${reportDir.path}/report.json'),
    reportBytes,
  );

  if (options.exportCandidatesFlag) {
    await exportCandidates(
      index: index,
      catalog: catalog,
      output: Directory(options.reportDir),
    );
  }

  await writeEditorAssetsAtomically(
    Directory(options.outDir),
    materialIndexBytes: materialIndexBytes,
    mediaCatalogBytes: mediaCatalogBytes,
  );

  if (verbose) {
    stdout.writeln(
      jsonEncode({
        'version': index['version'],
        'characterArchiveVersion': archive.version,
        'stories': report['stories'],
        'counts': report['counts'],
        'artifactBytes': report['artifactBytes'],
        'characterCoverage': mapping.coverage,
      }),
    );
  }

  return EditorMaterialsBuildResult(
    index: index,
    catalog: catalog,
    report: report,
    exitCode: 0,
  );
}

Future<void> main(List<String> args) async {
  http.Client? client;
  try {
    final options = EditorMaterialsBuildOptions(args);
    if (options.help) {
      stdout.write(_help);
      return;
    }
    client = http.Client();
    final result = await buildEditorMaterials(options, client);
    exitCode = result.exitCode;
  } on Object catch (error) {
    stderr.writeln('编辑器素材索引构建失败：$error');
    exitCode = 1;
  } finally {
    client?.close();
  }
}

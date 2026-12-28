import 'dart:collection';
import 'dart:convert';
import 'dart:io';

/// 人物档案中与立绘归属相关的精简人物记录（纯 Dart，不依赖 Flutter）。
class ArchivePersonRecord {
  const ArchivePersonRecord({
    required this.id,
    required this.kind,
    required this.name,
    this.aliases = const [],
    required this.formIds,
    required this.artCandidateUrls,
  });

  final String id;
  final String kind;
  final String name;
  final List<String> aliases;
  final List<String> formIds;
  final List<String> artCandidateUrls;
}

/// 随包人物档案快照（来自 `assets/characters/index.json` 与 `details/*.json`）。
class CharacterArchiveSnapshot {
  CharacterArchiveSnapshot({
    required this.version,
    required List<ArchivePersonRecord> people,
  }) : people = List.unmodifiable(people),
       peopleById = Map.unmodifiable({
         for (final person in people) person.id: person,
       });

  final String version;
  final List<ArchivePersonRecord> people;
  final Map<String, ArchivePersonRecord> peopleById;
}

/// 单条立绘基础键的归属结果。
class CharacterArtAttribution {
  const CharacterArtAttribution({
    required this.baseKey,
    required this.rawKey,
    required this.kind,
    required this.source,
    this.personId,
    this.sharedPersonIds = const [],
  });

  final String baseKey;
  final String rawKey;
  final String kind;
  final String source;
  final String? personId;
  final List<String> sharedPersonIds;
}

/// 全量立绘归属结果与诊断统计。
class CharacterMappingResult {
  const CharacterMappingResult({
    required this.attributions,
    required this.ambiguousArtKeys,
    required this.unusedOverrides,
    required this.unmatchedAvgKeys,
    required this.unmatchedCharKeys,
    required this.unmatchedOtherKeys,
    required this.coverage,
  });

  final Map<String, CharacterArtAttribution> attributions;
  final Map<String, List<String>> ambiguousArtKeys;
  final List<String> unusedOverrides;
  final List<String> unmatchedAvgKeys;
  final List<String> unmatchedCharKeys;
  final List<String> unmatchedOtherKeys;
  final Map<String, dynamic> coverage;
}

/// 读取已打包的人物档案索引与详情中的 `artCandidates`。
Future<CharacterArchiveSnapshot> loadCharacterArchive(
  Directory charactersDir,
) async {
  final indexFile = File('${charactersDir.path}/index.json');
  if (!await indexFile.exists()) {
    throw FileSystemException('人物档案索引不存在', indexFile.path);
  }
  final decoded = jsonDecode(await indexFile.readAsString());
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('人物档案 index.json 必须是 JSON 对象');
  }
  var version = decoded['version'] as String? ?? '';
  if (version.isEmpty) {
    final manifestFile = File('${charactersDir.path}/manifest.json');
    if (await manifestFile.exists()) {
      final manifest = jsonDecode(await manifestFile.readAsString());
      if (manifest is Map<String, dynamic>) {
        version = manifest['version'] as String? ?? '';
      }
    }
  }
  if (version.isEmpty) {
    throw const FormatException('人物档案缺少 version 字段');
  }

  final rawPeople = decoded['people'];
  if (rawPeople is! List) {
    throw const FormatException('人物档案 index.json 缺少 people 数组');
  }

  final detailsDir = Directory('${charactersDir.path}/details');
  final people = <ArchivePersonRecord>[];
  for (final raw in rawPeople) {
    if (raw is! Map<String, dynamic>) {
      throw const FormatException('人物档案 people 条目必须是对象');
    }
    final id = raw['id'] as String? ?? '';
    final kind = raw['kind'] as String? ?? '';
    final name = raw['name'] as String? ?? '';
    final detailFile = raw['detailFile'] as String? ?? '';
    if (id.isEmpty || kind.isEmpty) {
      throw FormatException('人物档案条目缺少 id 或 kind：$raw');
    }
    final formIds = <String>[];
    final rawForms = raw['forms'];
    if (rawForms is List) {
      for (final form in rawForms) {
        if (form is Map && form['id'] is String) {
          final formId = (form['id'] as String).trim();
          if (formId.isNotEmpty) formIds.add(formId);
        }
      }
    }

    final artUrls = <String>[];
    if (detailFile.isNotEmpty) {
      final file = File('${detailsDir.path}/$detailFile');
      if (!await file.exists()) {
        throw FileSystemException('人物档案详情缺失', file.path);
      }
      final detail = jsonDecode(await file.readAsString());
      if (detail is! Map<String, dynamic>) {
        throw FormatException('人物详情不是 JSON 对象：$detailFile');
      }
      final rawCandidates = detail['artCandidates'];
      if (rawCandidates is List) {
        for (final candidate in rawCandidates) {
          if (candidate is! Map) continue;
          if (candidate['kind'] != 'avg') continue;
          final url = candidate['url'];
          if (url is String && url.isNotEmpty) {
            artUrls.add(url);
          }
        }
      }
    }

    final rawAliases = raw['aliases'];
    final aliases = rawAliases is List
        ? List<String>.unmodifiable(
            rawAliases.whereType<String>().map((s) => s.trim()).where((s) => s.isNotEmpty),
          )
        : const <String>[];
    people.add(
      ArchivePersonRecord(
        id: id,
        kind: kind,
        name: name,
        aliases: aliases,
        formIds: List.unmodifiable(formIds),
        artCandidateUrls: List.unmodifiable(artUrls),
      ),
    );
  }

  return CharacterArchiveSnapshot(version: version, people: people);
}

/// 校验并规范化手工立绘例外归属表 `tool/data/editor_art_overrides.json`。
///
/// 所有非空目标 `personId` 必须在人物档案中存在，否则抛 [FormatException]。
Map<String, String?> parseArtOverrides(
  Object? raw,
  Set<String> validPersonIds,
) {
  if (raw is! Map<String, dynamic>) {
    throw const FormatException('editor_art_overrides.json 必须是 JSON 对象');
  }
  final result = SplayTreeMap<String, String?>();
  for (final entry in raw.entries) {
    final normalizedKey = entry.key.trim().toLowerCase();
    if (normalizedKey.isEmpty) {
      throw const FormatException('editor_art_overrides.json 包含空键');
    }
    if (result.containsKey(normalizedKey)) {
      throw FormatException(
        'editor_art_overrides.json 存在大小写重复键：${entry.key}',
      );
    }
    final value = entry.value;
    if (value == null) {
      result[normalizedKey] = null;
      continue;
    }
    if (value is! String || value.trim().isEmpty) {
      throw FormatException(
        'editor_art_overrides.json 的值必须是有效 personId 或 null：${entry.key}',
      );
    }
    final personId = value.trim();
    if (!validPersonIds.contains(personId)) {
      throw FormatException(
        'editor_art_overrides.json 指向不存在的人物：${entry.key} -> $personId',
      );
    }
    result[normalizedKey] = personId;
  }
  return result;
}

/// 校验并规范化多人共用立绘关联表 `tool/data/editor_art_shared.json`。
///
/// 仅补充检索关联人物 ID，不改变 `personId` 主归属与卡片标题。
Map<String, List<String>> parseSharedArtMap(
  Object? raw,
  Set<String> validPersonIds,
) {
  if (raw is! Map<String, dynamic>) {
    throw const FormatException('editor_art_shared.json 必须是 JSON 对象');
  }
  final result = SplayTreeMap<String, List<String>>();
  for (final entry in raw.entries) {
    final normalizedKey = entry.key.trim().toLowerCase();
    if (normalizedKey.isEmpty) {
      throw const FormatException('editor_art_shared.json 包含空键');
    }
    if (result.containsKey(normalizedKey)) {
      throw FormatException(
        'editor_art_shared.json 存在大小写重复键：${entry.key}',
      );
    }
    final value = entry.value;
    if (value is! List) {
      throw FormatException(
        'editor_art_shared.json 的值必须是 personId 数组：${entry.key}',
      );
    }
    final ids = SplayTreeSet<String>();
    for (final item in value) {
      if (item is! String || item.trim().isEmpty) {
        throw FormatException(
          'editor_art_shared.json 包含无效 personId：${entry.key}',
        );
      }
      final personId = item.trim();
      if (!validPersonIds.contains(personId)) {
        throw FormatException(
          'editor_art_shared.json 指向不存在的人物：${entry.key} -> $personId',
        );
      }
      ids.add(personId);
    }
    if (ids.isNotEmpty) {
      result[normalizedKey] = List.unmodifiable(ids);
    }
  }
  return result;
}

/// 从 PRTS `Avg_*.png` URL 中提取基础立绘键（小写、去除差分后缀）。
String? extractAvgBaseKeyFromUrl(String url) {
  final uri = Uri.tryParse(url);
  final rawSegment = uri != null && uri.pathSegments.isNotEmpty
      ? uri.pathSegments.last
      : url.split('/').last;
  String filename;
  try {
    filename = Uri.decodeComponent(rawSegment);
  } catch (_) {
    filename = rawSegment;
  }
  final match = RegExp(r'^Avg_(.+)\.png$').firstMatch(filename);
  if (match == null) return null;
  final stem = match[1]!.toLowerCase();
  final base = stem.replaceFirst(RegExp(r'[-#$@].*$'), '').trim();
  return base.isEmpty ? null : base;
}

/// 按设计方案第 4.4 节严格优先级归属 `avg/character.json` 的全部基础键：
/// 1. 手工覆盖表（含显式 `null` 不归属）
/// 2. `details/*.json` 中 `artCandidates` 唯一反查（冲突记录到 `ambiguousArtKeys`，不自动绑定）
/// 3. 干员主 ID 与 `forms[].id` 变换最长前缀匹配
/// 4. 未命中保留 `personId == null`，按前缀标记 `npc` / `other`
///
/// 每个基础键保持独立条目，绝不合并不同形象（如凯尔希 `avg_003_kalts_1` 与 `char_003_kalts_1`）。
CharacterMappingResult mapCharacterArt({
  required Map<String, dynamic> charactersTable,
  required CharacterArchiveSnapshot archive,
  required Map<String, String?> overrides,
  Map<String, List<String>> sharedOverrides = const {},
}) {
  final rawKeyByBase = SplayTreeMap<String, String>();
  for (final rawKey in charactersTable.keys) {
    final baseKey = rawKey.trim().toLowerCase();
    if (baseKey.isEmpty) continue;
    rawKeyByBase.putIfAbsent(baseKey, () => rawKey);
  }
  final knownBaseKeys = rawKeyByBase.keys.toSet();

  // 优先级 2：`artCandidates` 反查表（baseKey -> Set<personId>）。
  final artToPeople = <String, SplayTreeSet<String>>{};
  for (final person in archive.people) {
    for (final url in person.artCandidateUrls) {
      final extracted = extractAvgBaseKeyFromUrl(url);
      if (extracted == null) continue;
      final matchedKey = _resolveKnownBaseKey(extracted, knownBaseKeys);
      if (matchedKey == null) continue;
      artToPeople.putIfAbsent(matchedKey, SplayTreeSet.new).add(person.id);
    }
  }

  // 优先级 3：干员主 ID 与 `forms[].id` 映射（按长度降序，避免短前缀误吃长 ID）。
  final opIdToPerson = <String, String>{};
  for (final person in archive.people) {
    if (person.kind != 'operator') continue;
    final mainId = person.id.toLowerCase().replaceFirst(RegExp(r'^op:'), '');
    if (mainId.isNotEmpty) {
      opIdToPerson[mainId] = person.id;
    }
    for (final formId in person.formIds) {
      final normalized = formId.toLowerCase().replaceFirst(RegExp(r'^op:'), '');
      if (normalized.isNotEmpty) {
        opIdToPerson[normalized] = person.id;
      }
    }
  }
  final sortedOpIds = opIdToPerson.keys.toList()
    ..sort((a, b) {
      final byLen = b.length.compareTo(a.length);
      return byLen != 0 ? byLen : a.compareTo(b);
    });

  final attributions = SplayTreeMap<String, CharacterArtAttribution>();
  final ambiguousArtKeys = SplayTreeMap<String, List<String>>();
  final unmatchedAvgKeys = <String>[];
  final unmatchedCharKeys = <String>[];
  final unmatchedOtherKeys = <String>[];

  var avgOpTotal = 0, avgOpMatched = 0;
  var avgNpcTotal = 0, avgNpcMatched = 0;
  var charTotal = 0, charMatched = 0;
  var otherTotal = 0, otherMatched = 0;

  for (final entry in rawKeyByBase.entries) {
    final baseKey = entry.key;
    final rawKey = entry.value;

    String? personId;
    var source = 'unmatched';

    if (overrides.containsKey(baseKey)) {
      personId = overrides[baseKey];
      source = personId == null ? 'override_unattributed' : 'override';
    } else {
      final candidates = artToPeople[baseKey];
      if (candidates != null && candidates.length > 1) {
        ambiguousArtKeys[baseKey] = candidates.toList(growable: false);
      } else if (candidates != null && candidates.length == 1) {
        personId = candidates.single;
        source = 'art_candidates';
      } else if (!baseKey.startsWith('avg_npc_') &&
          !baseKey.startsWith('avgnew_npc_')) {
        final normalized = _normalizeForOperatorMatch(baseKey);
        for (final opId in sortedOpIds) {
          if (normalized == opId || normalized.startsWith('${opId}_')) {
            personId = opIdToPerson[opId];
            source = 'operator_id';
            break;
          }
        }
      }
    }

    final kind = personId != null
        ? archive.peopleById[personId]!.kind
        : _fallbackKind(baseKey);

    // 汇总多角色共用关联 ID（不影响 personId 主归属与卡片标题）：
    // 1. 冲突的 artCandidates（ambiguousArtKeys）
    // 2. 显式设为 null 的通用剪影键下仍出现的 artCandidates
    // 3. 人工补充的 sharedOverrides（如同一立绘键被剧本中多角色共用）
    final shared = SplayTreeSet<String>();
    final artCandidates = artToPeople[baseKey];
    if (ambiguousArtKeys.containsKey(baseKey) && artCandidates != null) {
      shared.addAll(artCandidates);
    } else if (source == 'override_unattributed' && artCandidates != null) {
      shared.addAll(artCandidates);
    }
    final extraShared = sharedOverrides[baseKey];
    if (extraShared != null) shared.addAll(extraShared);
    if (personId != null) shared.remove(personId);

    attributions[baseKey] = CharacterArtAttribution(
      baseKey: baseKey,
      rawKey: rawKey,
      kind: kind,
      source: source,
      personId: personId,
      sharedPersonIds: shared.isEmpty ? const [] : List.unmodifiable(shared),
    );

    final matched = personId != null;
    if (baseKey.startsWith('avg_npc_')) {
      avgNpcTotal++;
      if (matched) avgNpcMatched++;
    } else if (baseKey.startsWith('avg_')) {
      avgOpTotal++;
      if (matched) {
        avgOpMatched++;
      } else {
        unmatchedAvgKeys.add(baseKey);
      }
    } else if (baseKey.startsWith('char_')) {
      charTotal++;
      if (matched) {
        charMatched++;
      } else {
        unmatchedCharKeys.add(baseKey);
      }
    } else {
      otherTotal++;
      if (matched) {
        otherMatched++;
      } else {
        unmatchedOtherKeys.add(baseKey);
      }
    }
  }

  final unusedOverrides =
      overrides.keys.where((key) => !knownBaseKeys.contains(key)).toList()
        ..sort();

  final totalKeys = attributions.length;
  final totalMatched = avgOpMatched + avgNpcMatched + charMatched + otherMatched;

  Map<String, dynamic> bucket(int matched, int total) => {
    'matched': matched,
    'total': total,
    'rate': total == 0 ? 0.0 : double.parse((matched / total).toStringAsFixed(4)),
  };

  return CharacterMappingResult(
    attributions: attributions,
    ambiguousArtKeys: ambiguousArtKeys,
    unusedOverrides: unusedOverrides,
    unmatchedAvgKeys: unmatchedAvgKeys,
    unmatchedCharKeys: unmatchedCharKeys,
    unmatchedOtherKeys: unmatchedOtherKeys,
    coverage: {
      'avgOperator': bucket(avgOpMatched, avgOpTotal),
      'avgNpc': bucket(avgNpcMatched, avgNpcTotal),
      'char': bucket(charMatched, charTotal),
      'other': bucket(otherMatched, otherTotal),
      'total': bucket(totalMatched, totalKeys),
    },
  );
}

String? _resolveKnownBaseKey(String extracted, Set<String> knownBaseKeys) {
  if (knownBaseKeys.contains(extracted)) return extracted;
  final withDefaultSuffix = '${extracted}_1';
  if (knownBaseKeys.contains(withDefaultSuffix)) return withDefaultSuffix;
  final stripped = extracted.replaceFirst(RegExp(r'_\d+$'), '');
  if (stripped != extracted && knownBaseKeys.contains(stripped)) {
    return stripped;
  }
  return null;
}

String _normalizeForOperatorMatch(String baseKey) {
  if (baseKey.startsWith('avg_char_')) {
    return baseKey.substring(4);
  }
  if (baseKey.startsWith('avgnew_')) {
    return 'char_${baseKey.substring(7)}';
  }
  if (baseKey.startsWith('avg_')) {
    return 'char_${baseKey.substring(4)}';
  }
  return baseKey;
}

String _fallbackKind(String baseKey) {
  if (baseKey.startsWith('avg_npc_') ||
      baseKey.startsWith('avgnew_npc_') ||
      baseKey.startsWith('npc_')) {
    return 'npc';
  }
  return 'other';
}

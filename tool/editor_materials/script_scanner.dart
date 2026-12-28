import 'dart:collection';

import 'package:arknights_story_player/story_player/script.dart';

/// 单个素材键的全量官方剧情出场统计。
class MaterialUsageStats {
  int scriptCount = 0;
  final Map<String, int> chapterCounts = {};

  void record(String chapterTitle) {
    scriptCount++;
    final chapter = chapterTitle.trim();
    if (chapter.isNotEmpty) {
      chapterCounts.update(chapter, (v) => v + 1, ifAbsent: () => 1);
    }
  }

  /// 按活动/篇章出场篇目数降序（同频次按名称字典序）取前 [limit] 个。
  List<String> topStories([int limit = 3]) {
    if (chapterCounts.isEmpty) return const [];
    final entries = chapterCounts.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        return byCount != 0 ? byCount : a.key.compareTo(b.key);
      });
    return [for (final entry in entries.take(limit)) entry.key];
  }
}

/// 剧情路径与所属篇章中文名的有序映射条目。
class StoryCatalogEntry {
  const StoryCatalogEntry({
    required this.path,
    required this.chapter,
  });

  final String path;
  final String chapter;
}

/// 从 `story_review_table.json` 提取全部唯一剧情路径与所属活动/篇章中文名。
List<StoryCatalogEntry> parseStoryReviewTable(Map<String, dynamic> source) {
  final seen = <String>{};
  final result = <StoryCatalogEntry>[];
  for (final value in source.values) {
    if (value is! Map<String, dynamic>) {
      throw const FormatException('story_review_table 分组必须是 JSON 对象');
    }
    final chapter = (value['name'] as String? ?? '').trim();
    final rawStories = value['infoUnlockDatas'];
    if (rawStories is! List) {
      throw const FormatException('story_review_table 缺少 infoUnlockDatas');
    }
    for (final rawStory in rawStories) {
      if (rawStory is! Map<String, dynamic>) {
        throw const FormatException('story_review_table 剧情条目必须是 JSON 对象');
      }
      final path = (rawStory['storyTxt'] as String? ?? '').trim();
      if (path.isEmpty) continue;
      if (!RegExp(r'^[a-zA-Z0-9_/-]+$').hasMatch(path) ||
          path.split('/').any((s) => s.isEmpty || s == '..')) {
        throw FormatException('不安全的剧情路径：$path');
      }
      if (!seen.add(path)) continue;
      result.add(StoryCatalogEntry(path: path, chapter: chapter));
    }
  }
  if (result.isEmpty) {
    throw const FormatException('story_review_table 未包含任何剧情条目');
  }
  return result;
}

/// 纯 Dart 脚本素材扫描器：对齐 `StoryScript.parse` 与 `MediaCatalog.collect` 的指令规则，
/// 以单篇剧情为去重单位统计四类素材的出场篇数与高频篇章，不依赖 `dart:ui`。
class ScriptMaterialScanner {
  ScriptMaterialScanner({
    required Map<String, dynamic> charactersTable,
  }) : _characters = charactersTable,
       _characterKeys = {
         for (final key in charactersTable.keys) key.toLowerCase(): key,
       };

  final Map<String, dynamic> _characters;
  final Map<String, String> _characterKeys;

  final Map<String, MaterialUsageStats> characterArt = SplayTreeMap();
  final Map<String, MaterialUsageStats> backgrounds = SplayTreeMap();
  final Map<String, MaterialUsageStats> cgs = SplayTreeMap();
  final Map<String, MaterialUsageStats> audio = SplayTreeMap();

  /// 单人站台时 `avg_npc_*` / `avgnew_npc_*` 立绘键与说话人频次统计，
  /// 用于在构建报告中自动提示尚未绑定的干员剧情立绘候选。
  final Map<String, Map<String, int>> npcArtSpeakerCounts = SplayTreeMap();

  final Set<String> _scannedStories = {};

  int get scannedStoryCount => _scannedStories.length;

  /// 与 `MediaCatalog._characterPattern` 完全一致。
  static final RegExp _characterPattern = RegExp(
    r'^([^#@$]+)(?:#(\d+)|@([^$]+))?(?:\$(\d+))?$',
  );

  /// 提取立绘基础键（小写），与 `MediaCatalog.characterBase` 一致。
  static String? characterBase(String key) =>
      _characterPattern.firstMatch(key.trim().toLowerCase())?[1];

  /// 纯 Dart 判定立绘键能否在 `avg/character.json` 中解析出有效立绘，
  /// 用于 `interlude type=3` 与 `MediaCatalog.collect` 保持一致。
  bool resolvesCharacterArt(String key) {
    final match = _characterPattern.firstMatch(key.trim().toLowerCase());
    if (match == null) return false;
    final base = match[1]!;
    final rawKey = _characterKeys[base];
    if (rawKey == null) return false;
    final data = _characters[rawKey];
    if (data is! Map<String, dynamic>) return false;
    final rawItems = data['array'];
    if (rawItems is! List || rawItems.isEmpty) return false;
    final items = rawItems.whereType<Map<String, dynamic>>().toList();
    if (items.isEmpty) return false;

    final index = (int.tryParse(match[2] ?? '') ?? 1) - 1;
    final body = (int.tryParse(match[4] ?? '') ?? 1) - 1;
    Map<String, dynamic>? item;
    if (match[3] != null) {
      for (final candidate in items) {
        if (candidate['alias'].toString().toLowerCase() == match[3]) {
          item = candidate;
          break;
        }
      }
    } else if (match[2] == null && match[4] == null) {
      item = items.first;
    } else {
      final candidates = items.where((i) => i['body'] == body).toList();
      for (final candidate in candidates) {
        if (candidate['index'] == index) {
          item = candidate;
          break;
        }
      }
      if (item == null && !items.first.containsKey('body')) {
        final legacy = match[4] == null
            ? items
            : items
                  .where((i) => i['name'].toString().endsWith('\$${body + 1}'))
                  .toList();
        if (index >= 0 && index < legacy.length) item = legacy[index];
      }
    }
    if (item == null) return false;
    final group = (item['group'] as num?)?.toInt() ?? -1;
    if (group < 0) {
      return item['image'] is String || item['name'] is String;
    }
    final groups = data['groups'];
    if (groups is! List || group >= groups.length) return false;
    final config = groups[group];
    return config is Map &&
        config['mode'] == 'face_overlay' &&
        config['base'] is String &&
        item['face'] is String &&
        config['faceRect'] is Map;
  }

  /// 扫描单篇官方剧情，以本篇为去重单位累加各资源 `scriptCount` 与篇章频次。
  void scanStory({
    required String storyPath,
    required String chapterTitle,
    required String source,
  }) {
    if (!_scannedStories.add(storyPath)) {
      throw FormatException('重复扫描剧情：$storyPath');
    }
    final script = StoryScript.parse(source);

    final seenCharacters = <String>{};
    final seenBackgrounds = <String>{};
    final seenCgs = <String>{};
    final seenAudio = <String>{};
    String? singleStageNpcKey;

    void addCharacter(String rawName) {
      final trimmed = rawName.trim();
      if (trimmed.isEmpty || trimmed.toLowerCase() == 'char_empty') return;
      final base = characterBase(trimmed);
      if (base == null || base.isEmpty || base == 'char_empty') return;
      seenCharacters.add(base);
    }

    void addBackground(String rawKey) {
      final normalized = rawKey.trim().toLowerCase();
      if (normalized.isNotEmpty) seenBackgrounds.add(normalized);
    }

    void addCg(String rawKey) {
      final normalized = rawKey.trim().toLowerCase();
      if (normalized.isNotEmpty) seenCgs.add(normalized);
    }

    void addAudio(String rawKey) {
      final normalized = rawKey.trim().toLowerCase();
      if (normalized.isNotEmpty) seenAudio.add(normalized);
    }

    for (final c in script.commands) {
      final tag = c.tag;
      if (tag == 'background') {
        addBackground(c.value('image'));
      } else if (tag == 'image') {
        addCg(c.value('image'));
      } else if (tag == 'gridbg' ||
          tag == 'verticalbg' ||
          tag == 'largebg' ||
          tag == 'largeimg') {
        final imageGroup = c.value('imagegroup');
        final cgGroup = c.value('cggroup');
        final group = imageGroup.isNotEmpty ? imageGroup : cgGroup;
        final isBackground = imageGroup.isNotEmpty;
        for (final part in group.split('/')) {
          if (part.trim().isEmpty) continue;
          if (isBackground) {
            addBackground(part);
          } else {
            addCg(part);
          }
        }
      } else if (tag == 'charslot' ||
          tag == 'character' ||
          tag == 'charactercutin') {
        final name = c.value('name');
        final name2 = c.value('name2');
        addCharacter(name);
        addCharacter(name2);
        if (tag == 'character' || tag == 'charslot') {
          singleStageNpcKey = _resolveSingleStageNpcKey(
            tag: tag,
            name: name,
            name2: name2,
            focus: c.value('focus'),
          );
        }
      } else if (tag == 'dialogue') {
        final speaker = c.value('name').trim();
        final npcKey = singleStageNpcKey;
        if (npcKey != null && speaker.isNotEmpty) {
          final counts = npcArtSpeakerCounts.putIfAbsent(
            npcKey,
            SplayTreeMap.new,
          );
          counts.update(speaker, (v) => v + 1, ifAbsent: () => 1);
        }
      } else if (tag == 'interlude') {
        final type = c.number('type').toInt();
        final name = c.value('name');
        if (name.isNotEmpty) {
          if (type == 3) {
            if (resolvesCharacterArt(name)) {
              addCharacter(name);
            }
          } else if (type == 2) {
            addBackground(name);
          }
        }
      } else if (tag == 'avgdisplay') {
        final name = c.value('name');
        final style = c.value('style').trim().toLowerCase();
        if (name.isNotEmpty && (style == 'bg' || style == '5')) {
          addBackground(name);
        }
      } else if (tag == 'playmusic' || tag == 'playsound') {
        addAudio(c.value('key'));
        addAudio(c.value('intro'));
      }
    }

    for (final key in seenCharacters) {
      characterArt.putIfAbsent(key, MaterialUsageStats.new).record(chapterTitle);
    }
    for (final key in seenBackgrounds) {
      backgrounds.putIfAbsent(key, MaterialUsageStats.new).record(chapterTitle);
    }
    for (final key in seenCgs) {
      cgs.putIfAbsent(key, MaterialUsageStats.new).record(chapterTitle);
    }
    for (final key in seenAudio) {
      audio.putIfAbsent(key, MaterialUsageStats.new).record(chapterTitle);
    }
  }

  static String? _resolveSingleStageNpcKey({
    required String tag,
    required String name,
    required String name2,
    required String focus,
  }) {
    String? baseOf(String raw) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty || trimmed.toLowerCase() == 'char_empty') return null;
      final base = characterBase(trimmed);
      if (base == null || base.isEmpty || base == 'char_empty') return null;
      return base;
    }

    final first = baseOf(name);
    final second = baseOf(name2);
    String? active;
    if (tag == 'charslot') {
      if (first != null && second == null) active = first;
    } else if (first != null && second == null) {
      active = first;
    } else if (first == null && second != null) {
      active = second;
    } else if (first != null && second != null) {
      final f = focus.trim();
      if (f == '1') {
        active = first;
      } else if (f == '2') {
        active = second;
      }
    }
    if (active == null) return null;
    if (!active.startsWith('avg_npc_') && !active.startsWith('avgnew_npc_')) {
      return null;
    }
    return active;
  }
}

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:arknights_story_player/story_player/data/story_repository.dart';

/// 收藏章节条目。
class FavoriteChapter {
  const FavoriteChapter({
    required this.groupId,
    required this.groupName,
    required this.entryType,
    required this.addedAt,
  });

  /// 章节稳定主键：优先取 `StoryGroup.id`，缺失时回退 `${entryType}:${groupName}`。
  final String groupId;
  final String groupName;
  final String entryType;
  final DateTime addedAt;

  static String stableKeyOf(StoryGroup group) {
    final trimmed = group.id.trim();
    if (trimmed.isNotEmpty) return trimmed;
    return '${group.entryType}:${group.name}';
  }

  Map<String, Object> toJson() => {
    'groupId': groupId,
    'groupName': groupName,
    'entryType': entryType,
    'addedAt': addedAt.toUtc().toIso8601String(),
  };

  static FavoriteChapter? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['groupId'];
    final name = raw['groupName'];
    final type = raw['entryType'];
    final addedRaw = raw['addedAt'];
    if (id is! String || id.isEmpty || name is! String) return null;
    final addedAt = addedRaw is String
        ? (DateTime.tryParse(addedRaw)?.toUtc() ??
              DateTime.fromMillisecondsSinceEpoch(0, isUtc: true))
        : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    return FavoriteChapter(
      groupId: id,
      groupName: name,
      entryType: type is String && type.isNotEmpty ? type : 'NONE',
      addedAt: addedAt,
    );
  }
}

/// 收藏人物条目；冗余存储姓名与别名快照，以便 NPC 更名后按名称/别名兜底恢复。
class FavoriteCharacter {
  const FavoriteCharacter({
    required this.characterId,
    required this.name,
    this.appellation = '',
    this.faction = '',
    this.isOperator = false,
    this.aliases = const [],
    required this.addedAt,
  });

  final String characterId;
  final String name;
  final String appellation;
  final String faction;
  final bool isOperator;
  final List<String> aliases;
  final DateTime addedAt;

  Map<String, Object> toJson() => {
    'characterId': characterId,
    'name': name,
    'appellation': appellation,
    'faction': faction,
    'isOperator': isOperator,
    if (aliases.isNotEmpty) 'aliases': aliases,
    'addedAt': addedAt.toUtc().toIso8601String(),
  };

  static FavoriteCharacter? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['characterId'];
    final name = raw['name'];
    if (id is! String || id.isEmpty || name is! String || name.isEmpty) {
      return null;
    }
    final rawAliases = raw['aliases'];
    final aliases = rawAliases is List
        ? rawAliases.whereType<String>().where((s) => s.isNotEmpty).toList()
        : const <String>[];
    final addedRaw = raw['addedAt'];
    final addedAt = addedRaw is String
        ? (DateTime.tryParse(addedRaw)?.toUtc() ??
              DateTime.fromMillisecondsSinceEpoch(0, isUtc: true))
        : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    return FavoriteCharacter(
      characterId: id,
      name: name,
      appellation: raw['appellation'] is String
          ? raw['appellation'] as String
          : '',
      faction: raw['faction'] is String ? raw['faction'] as String : '',
      isOperator: raw['isOperator'] == true,
      aliases: List.unmodifiable(aliases),
      addedAt: addedAt,
    );
  }
}

/// 单条被摘录的台词/旁白/选项/字幕行。
class QuoteLine {
  const QuoteLine({
    this.commandIndex,
    this.line,
    this.type = 'dialogue',
    this.speaker = '',
    required this.text,
  });

  /// 0 基指令索引；便于回放定位。
  final int? commandIndex;

  /// 1 基原始脚本行号。
  final int? line;

  /// 文本类型标识：`dialogue` / `narration` / `decision` / `subtitle`。
  final String type;
  final String speaker;
  final String text;

  Map<String, Object> toJson() => {
    'commandIndex': ?commandIndex,
    'line': ?line,
    'type': type,
    'speaker': speaker,
    'text': text,
  };

  static QuoteLine? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final text = raw['text'];
    if (text is! String || text.trim().isEmpty) return null;
    return QuoteLine(
      commandIndex: raw['commandIndex'] is int
          ? raw['commandIndex'] as int
          : null,
      line: raw['line'] is int ? raw['line'] as int : null,
      type: raw['type'] is String && (raw['type'] as String).isNotEmpty
          ? raw['type'] as String
          : 'dialogue',
      speaker: raw['speaker'] is String ? raw['speaker'] as String : '',
      text: text,
    );
  }
}

/// 台词摘录条目（支持单句或连续段落、个人批注与自定义标签）。
class QuoteBookmark {
  const QuoteBookmark({
    required this.id,
    required this.storyPath,
    required this.chapterName,
    required this.storyTitle,
    this.scriptHash,
    required this.lines,
    this.note = '',
    this.tags = const [],
    required this.createdAt,
    required this.updatedAt,
  });

  static const maxLinesPerQuote = 12;

  final String id;
  final String storyPath;
  final String chapterName;
  final String storyTitle;
  final String? scriptHash;
  final List<QuoteLine> lines;
  final String note;
  final List<String> tags;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// 首句信息，作为默认回放定位锚点。
  QuoteLine get anchor => lines.first;

  String get sourceLabel =>
      chapterName.isEmpty ? storyTitle : '$chapterName · $storyTitle';

  QuoteBookmark copyWith({
    String? chapterName,
    String? storyTitle,
    String? scriptHash,
    List<QuoteLine>? lines,
    String? note,
    List<String>? tags,
    DateTime? updatedAt,
  }) => QuoteBookmark(
    id: id,
    storyPath: storyPath,
    chapterName: chapterName ?? this.chapterName,
    storyTitle: storyTitle ?? this.storyTitle,
    scriptHash: scriptHash ?? this.scriptHash,
    lines: lines != null ? List.unmodifiable(lines) : this.lines,
    note: note ?? this.note,
    tags: tags != null ? List.unmodifiable(tags) : this.tags,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  Map<String, Object> toJson() => {
    'id': id,
    'storyPath': storyPath,
    'chapterName': chapterName,
    'storyTitle': storyTitle,
    'scriptHash': ?scriptHash,
    'lines': [for (final item in lines) item.toJson()],
    'note': note,
    'tags': tags,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };

  static QuoteBookmark? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final storyPath = raw['storyPath'];
    final storyTitle = raw['storyTitle'];
    final rawLines = raw['lines'];
    if (id is! String ||
        id.isEmpty ||
        storyPath is! String ||
        storyPath.isEmpty ||
        storyTitle is! String ||
        rawLines is! List) {
      return null;
    }
    final lines = <QuoteLine>[];
    for (final item in rawLines) {
      final parsed = QuoteLine.fromJson(item);
      if (parsed != null) lines.add(parsed);
    }
    if (lines.isEmpty) return null;
    final rawTags = raw['tags'];
    final tags = rawTags is List
        ? rawTags
              .whereType<String>()
              .map((t) => t.trim())
              .where((t) => t.isNotEmpty)
              .toSet()
              .toList()
        : const <String>[];
    final createdRaw = raw['createdAt'];
    final createdAt = createdRaw is String
        ? (DateTime.tryParse(createdRaw)?.toUtc() ??
              DateTime.fromMillisecondsSinceEpoch(0, isUtc: true))
        : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final updatedRaw = raw['updatedAt'];
    final updatedAt = updatedRaw is String
        ? (DateTime.tryParse(updatedRaw)?.toUtc() ?? createdAt)
        : createdAt;
    return QuoteBookmark(
      id: id,
      storyPath: storyPath,
      chapterName: raw['chapterName'] is String
          ? raw['chapterName'] as String
          : '',
      storyTitle: storyTitle,
      scriptHash: raw['scriptHash'] is String &&
              (raw['scriptHash'] as String).isNotEmpty
          ? raw['scriptHash'] as String
          : null,
      lines: List.unmodifiable(lines),
      note: raw['note'] is String ? raw['note'] as String : '',
      tags: List.unmodifiable(tags),
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }
}

/// 生成 32 位小写十六进制摘录唯一 ID。
String newQuoteBookmarkId([math.Random? random]) {
  final rng = random ?? math.Random.secure();
  final buffer = StringBuffer();
  for (var i = 0; i < 32; i++) {
    buffer.write(rng.nextInt(16).toRadixString(16));
  }
  return buffer.toString();
}

/// 个人收藏与台词摘录的完整不可变快照。
class UserCollections {
  const UserCollections({
    this.chapters = const [],
    this.characters = const [],
    this.quotes = const [],
  });

  static const empty = UserCollections();

  final List<FavoriteChapter> chapters;
  final List<FavoriteCharacter> characters;
  final List<QuoteBookmark> quotes;

  bool get isEmpty => chapters.isEmpty && characters.isEmpty && quotes.isEmpty;

  int get totalCount => chapters.length + characters.length + quotes.length;

  bool isChapterFavorited(String groupId) =>
      chapters.any((item) => item.groupId == groupId);

  bool isCharacterFavorited(String characterId) =>
      characters.any((item) => item.characterId == characterId);

  /// 生成规范化排序后的 JSON 字节，保证内容相同时 SHA-256 稳定。
  Uint8List encodeBytes() {
    final sortedChapters = [...chapters]
      ..sort((a, b) => a.groupId.compareTo(b.groupId));
    final sortedCharacters = [...characters]
      ..sort((a, b) => a.characterId.compareTo(b.characterId));
    final sortedQuotes = [...quotes]..sort((a, b) => a.id.compareTo(b.id));
    final payload = {
      'version': 1,
      'chapters': [for (final c in sortedChapters) c.toJson()],
      'characters': [for (final c in sortedCharacters) c.toJson()],
      'quotes': [for (final q in sortedQuotes) q.toJson()],
    };
    return Uint8List.fromList(utf8.encode(jsonEncode(payload)));
  }

  factory UserCollections.decodeBytes(Uint8List bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('个人收藏数据格式无效');
    }
    final chapters = <String, FavoriteChapter>{};
    if (decoded['chapters'] is List) {
      for (final item in decoded['chapters'] as List) {
        final parsed = FavoriteChapter.fromJson(item);
        if (parsed != null) chapters[parsed.groupId] = parsed;
      }
    }
    final characters = <String, FavoriteCharacter>{};
    if (decoded['characters'] is List) {
      for (final item in decoded['characters'] as List) {
        final parsed = FavoriteCharacter.fromJson(item);
        if (parsed != null) characters[parsed.characterId] = parsed;
      }
    }
    final quotes = <String, QuoteBookmark>{};
    if (decoded['quotes'] is List) {
      for (final item in decoded['quotes'] as List) {
        final parsed = QuoteBookmark.fromJson(item);
        if (parsed != null) quotes[parsed.id] = parsed;
      }
    }
    final chapterList = chapters.values.toList()
      ..sort((a, b) => b.addedAt.compareTo(a.addedAt));
    final characterList = characters.values.toList()
      ..sort((a, b) => b.addedAt.compareTo(a.addedAt));
    final quoteList = quotes.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return UserCollections(
      chapters: List.unmodifiable(chapterList),
      characters: List.unmodifiable(characterList),
      quotes: List.unmodifiable(quoteList),
    );
  }
}

/// 合并本地与远端收藏快照。
UserCollections mergeUserCollections({
  required UserCollections local,
  required UserCollections remote,
  required bool overwrite,
}) {
  if (overwrite) return remote;

  // 1. 章节收藏按 groupId 取并集，保留更早的收藏时间与非空元数据。
  final chapters = <String, FavoriteChapter>{
    for (final item in local.chapters) item.groupId: item,
  };
  for (final item in remote.chapters) {
    final existing = chapters[item.groupId];
    if (existing == null) {
      chapters[item.groupId] = item;
    } else {
      chapters[item.groupId] = FavoriteChapter(
        groupId: item.groupId,
        groupName: item.groupName.isNotEmpty
            ? item.groupName
            : existing.groupName,
        entryType: item.entryType != 'NONE'
            ? item.entryType
            : existing.entryType,
        addedAt: existing.addedAt.isBefore(item.addedAt)
            ? existing.addedAt
            : item.addedAt,
      );
    }
  }

  // 2. 人物收藏按 characterId 取并集。
  final characters = <String, FavoriteCharacter>{
    for (final item in local.characters) item.characterId: item,
  };
  for (final item in remote.characters) {
    final existing = characters[item.characterId];
    if (existing == null) {
      characters[item.characterId] = item;
    } else {
      final mergedAliases = <String>{...existing.aliases, ...item.aliases}
          .toList();
      characters[item.characterId] = FavoriteCharacter(
        characterId: item.characterId,
        name: item.name.isNotEmpty ? item.name : existing.name,
        appellation: item.appellation.isNotEmpty
            ? item.appellation
            : existing.appellation,
        faction: item.faction.isNotEmpty ? item.faction : existing.faction,
        isOperator: existing.isOperator || item.isOperator,
        aliases: List.unmodifiable(mergedAliases),
        addedAt: existing.addedAt.isBefore(item.addedAt)
            ? existing.addedAt
            : item.addedAt,
      );
    }
  }

  // 3. 台词摘录：同 id 按 updatedAt 取较新；不同 id 但内容、批注和标签完全一致时去重。
  final quotesById = <String, QuoteBookmark>{
    for (final item in local.quotes) item.id: item,
  };
  String contentSignature(QuoteBookmark q) {
    final linesKey = q.lines
        .map((l) => '${l.commandIndex ?? -1}|${l.speaker}|${l.text}')
        .join('\u0001');
    final tagsKey = ([...q.tags]..sort()).join('\u0002');
    return '${q.storyPath}\u0000$linesKey\u0000${q.note.trim()}\u0000$tagsKey';
  }

  final existingSignatures = <String>{
    for (final item in local.quotes) contentSignature(item),
  };
  for (final item in remote.quotes) {
    final existing = quotesById[item.id];
    if (existing != null) {
      if (item.updatedAt.isAfter(existing.updatedAt)) {
        quotesById[item.id] = item;
      }
      continue;
    }
    final sig = contentSignature(item);
    if (existingSignatures.contains(sig)) continue;
    quotesById[item.id] = item;
    existingSignatures.add(sig);
  }

  final chapterList = chapters.values.toList()
    ..sort((a, b) => b.addedAt.compareTo(a.addedAt));
  final characterList = characters.values.toList()
    ..sort((a, b) => b.addedAt.compareTo(a.addedAt));
  final quoteList = quotesById.values.toList()
    ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  return UserCollections(
    chapters: List.unmodifiable(chapterList),
    characters: List.unmodifiable(characterList),
    quotes: List.unmodifiable(quoteList),
  );
}

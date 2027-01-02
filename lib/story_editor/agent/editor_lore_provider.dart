/// 剧情编辑器内置 Agent 使用的只读剧情与人物档案检索契约。
///
/// 本文件只描述请求、响应和异常，不依赖具体索引实现，便于测试注入与模块解耦。
library;

import 'dart:convert';
import 'dart:typed_data';

/// 可取消的同步令牌，语义与对话模型的取消令牌一致。
class LoreCancelToken {
  final Set<void Function()> _listeners = <void Function()>{};
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  /// 注册取消回调；若已取消则立即回调。
  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final snapshot = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final listener in snapshot) {
      try {
        listener();
      } catch (_) {
        // 单个监听者异常不得阻断其他取消回调。
      }
    }
  }
}

/// 档案检索提供者返回的结构化错误。
class LoreProviderException implements Exception {
  const LoreProviderException(
    this.code,
    this.message, {
    this.details = const <String, Object?>{},
  });

  final String code;
  final String message;

  /// 可选结构化纠错元数据（如 `allowedFields`、`unsupportedFields`、`example`）。
  final Map<String, Object?> details;

  @override
  String toString() => 'LoreProviderException($code): $message';
}

/// 档案检索与读取工具统一使用的结构化错误码常量。
///
/// 保留既有细分错误码（如 `STORY_NOT_FOUND`、`CHARACTER_NOT_FOUND`、
/// `ROGUELIKE_NOT_FOUND`、`ROGUELIKE_ENTRY_NOT_FOUND`、`MUSIC_NOT_FOUND`、
/// `COMIC_NOT_FOUND`、`COMIC_EPISODE_NOT_FOUND`）以维持向后兼容，
/// 新增错误码覆盖形态归属、条目歧义与未命中场景。
abstract final class LoreErrorCode {
  static const String invalidOperation = 'INVALID_OPERATION';
  static const String cancelled = 'CANCELLED';
  static const String loreIndexUnavailable = 'LORE_INDEX_UNAVAILABLE';
  static const String storyNotFound = 'STORY_NOT_FOUND';
  static const String characterNotFound = 'CHARACTER_NOT_FOUND';
  static const String formMismatch = 'FORM_MISMATCH';
  static const String ambiguousEntry = 'AMBIGUOUS_ENTRY';
  static const String resourceNotFound = 'RESOURCE_NOT_FOUND';
  static const String roguelikeNotFound = 'ROGUELIKE_NOT_FOUND';
  static const String roguelikeEntryNotFound = 'ROGUELIKE_ENTRY_NOT_FOUND';
  static const String mediaLoreUnavailable = 'MEDIA_LORE_UNAVAILABLE';
  static const String mediaFetchFailed = 'MEDIA_FETCH_FAILED';
  static const String musicNotFound = 'MUSIC_NOT_FOUND';
  static const String comicNotFound = 'COMIC_NOT_FOUND';
  static const String comicEpisodeNotFound = 'COMIC_EPISODE_NOT_FOUND';
  static const String resultTooLarge = 'RESULT_TOO_LARGE';
}

/// `lore_read` 定位参数的统一生成与校验入口。
///
/// 由 `AppLoreProvider`（生成 `readArgs` 与校验请求对象）和
/// `StoryEditorToolExecutor`（校验原始工具参数）共享，确保生成端与读取端规则一致。
abstract final class LoreReadLocator {
  static const Map<String, Set<String>> _allowedKeysByTarget =
      <String, Set<String>>{
        'story': <String>{
          'storyPath',
          'view',
          'anchorCommandIndex',
          'anchorLineIndex',
          'before',
          'after',
          'startIndex',
          'startCommandIndex',
        },
        'character': <String>{
          'personId',
          'formId',
          'entryId',
          'section',
          'cursor',
        },
        'roguelike': <String>{'topicId', 'entryId', 'section', 'cursor'},
        'music': <String>{'albumCid', 'songCid', 'cursor'},
        'comic': <String>{
          'comicCid',
          'episodeCid',
          'startPage',
          'pageCount',
          'pageNumbers',
          'includeImages',
          'detailMode',
          'cursor',
        },
      };

  static const Set<LoreCharacterSection> characterEntrySections =
      <LoreCharacterSection>{
        LoreCharacterSection.modules,
        LoreCharacterSection.voices,
        LoreCharacterSection.skins,
      };

  static LoreStoryReadView? parseStoryView(String? raw) =>
      switch (raw?.trim()) {
        null || '' => null,
        'text' => LoreStoryReadView.text,
        'raw' => LoreStoryReadView.raw,
        _ => null,
      };

  static LoreCharacterSection? parseCharacterSection(String? raw) =>
      switch (raw?.trim()) {
        null || '' => null,
        'all' => LoreCharacterSection.all,
        'profile' => LoreCharacterSection.profile,
        'appearances' => LoreCharacterSection.appearances,
        'modules' => LoreCharacterSection.modules,
        'voices' => LoreCharacterSection.voices,
        'skins' => LoreCharacterSection.skins,
        _ => null,
      };

  static LoreRoguelikeSection? parseRoguelikeSection(String? raw) =>
      switch (raw?.trim()) {
        null || '' => null,
        'summary' => LoreRoguelikeSection.summary,
        'relics' || 'relic' => LoreRoguelikeSection.relics,
        'squads' || 'squad' => LoreRoguelikeSection.squads,
        'endings' || 'ending' => LoreRoguelikeSection.endings,
        _ => null,
      };

  static LoreComicDetailMode? parseComicDetailMode(String? raw) =>
      switch (raw?.trim()) {
        null || '' => null,
        'sheet' => LoreComicDetailMode.sheet,
        'single' => LoreComicDetailMode.single,
        _ => null,
      };

  /// 生成并校验 `target=character` 定位参数。
  static Map<String, Object?> character({
    required String personId,
    LoreCharacterSection? section,
    String? formId,
    String? entryId,
  }) {
    final trimmedPersonId = personId.trim();
    final trimmedFormId = formId?.trim() ?? '';
    final trimmedEntryId = entryId?.trim() ?? '';
    final args = <String, Object?>{
      'target': 'character',
      if (trimmedPersonId.isNotEmpty) 'personId': trimmedPersonId,
      if (section != null) 'section': section.name,
      if (trimmedFormId.isNotEmpty) 'formId': trimmedFormId,
      if (trimmedEntryId.isNotEmpty) 'entryId': trimmedEntryId,
    };
    validateRawReadArgs(args);
    return args;
  }

  /// 生成并校验 `target=roguelike` 定位参数。
  static Map<String, Object?> roguelike({
    String? topicId,
    LoreRoguelikeSection? section,
    String? entryId,
  }) {
    final trimmedTopicId = topicId?.trim() ?? '';
    final trimmedEntryId = entryId?.trim() ?? '';
    final args = <String, Object?>{
      'target': 'roguelike',
      if (trimmedTopicId.isNotEmpty) 'topicId': trimmedTopicId,
      if (section != null) 'section': section.name,
      if (trimmedEntryId.isNotEmpty) 'entryId': trimmedEntryId,
    };
    validateRawReadArgs(args);
    return args;
  }

  /// 生成并校验 `target=music` 定位参数。
  static Map<String, Object?> music({String? albumCid, String? songCid}) {
    final trimmedAlbum = albumCid?.trim() ?? '';
    final trimmedSong = songCid?.trim() ?? '';
    final args = <String, Object?>{
      'target': 'music',
      if (trimmedAlbum.isNotEmpty) 'albumCid': trimmedAlbum,
      if (trimmedSong.isNotEmpty) 'songCid': trimmedSong,
    };
    validateRawReadArgs(args);
    return args;
  }

  /// 生成并校验 `target=comic` 定位参数。
  static Map<String, Object?> comic({String? comicCid, String? episodeCid}) {
    final trimmedComic = comicCid?.trim() ?? '';
    final trimmedEpisode = episodeCid?.trim() ?? '';
    final args = <String, Object?>{
      'target': 'comic',
      if (trimmedComic.isNotEmpty) 'comicCid': trimmedComic,
      if (trimmedEpisode.isNotEmpty) 'episodeCid': trimmedEpisode,
    };
    validateRawReadArgs(args);
    return args;
  }

  static Never _invalid(
    String message, {
    Map<String, Object?> details = const <String, Object?>{},
  }) => throw LoreProviderException(
    LoreErrorCode.invalidOperation,
    message,
    details: details,
  );

  /// 返回指定 `target` 允许传入的全部参数键（含 `target` 与通用分页 `limit`）。
  static List<String> allowedFieldsForTarget(String target) {
    final allowed = _allowedKeysByTarget[target];
    if (allowed == null) return const <String>['target'];
    return <String>['target', ...allowed, 'limit'];
  }

  /// 返回指定 `target` 的最小有效调用示例，用于参数校验失败时辅助纠错。
  static Map<String, Object?>? readExample(String target) => switch (target) {
    'story' => const <String, Object?>{
      'target': 'story',
      'storyPath': 'obt/main/level_main_00-01_beg',
    },
    'character' => const <String, Object?>{
      'target': 'character',
      'personId': 'op:char_002_amiya',
    },
    'roguelike' => const <String, Object?>{'target': 'roguelike'},
    'music' => const <String, Object?>{'target': 'music'},
    'comic' => const <String, Object?>{'target': 'comic'},
    _ => null,
  };

  /// 归一化工具原始入参：移除 `null`、空/纯空白字符串与空数组，按“未提供”处理。
  static Map<String, Object?> normalizeRawReadArgs(Map<String, Object?> args) {
    final normalized = <String, Object?>{};
    for (final entry in args.entries) {
      final value = entry.value;
      if (value == null) continue;
      if (value is String && value.trim().isEmpty) continue;
      if (value is List && value.isEmpty) continue;
      normalized[entry.key] = value;
    }
    return normalized;
  }

  /// 工具入参与搜索结果使用同一组规则。直接调用 Provider 也需要校验定位参数。
  static void validateRawReadArgs(Map<String, Object?> rawArgs) {
    final args = normalizeRawReadArgs(rawArgs);
    final target = _str(args['target']);
    final allowed = _allowedKeysByTarget[target];
    if (allowed == null) {
      _invalid(
        'target 必填，可选值为 ${_allowedKeysByTarget.keys.join(" / ")}。',
        details: <String, Object?>{
          'allowedTargets': _allowedKeysByTarget.keys.toList(growable: false),
        },
      );
    }
    final errors = <String>[];
    final unsupportedKeys = <String>[];
    for (final key in args.keys) {
      if (key == 'target' || key == 'limit') continue;
      if (!allowed.contains(key)) {
        unsupportedKeys.add(key);
        continue;
      }
      if ((key.endsWith('Id') || key.endsWith('Cid')) &&
          _str(args[key]) == null) {
        errors.add('$key 必须是非空字符串。');
      }
    }
    if (unsupportedKeys.isNotEmpty) {
      unsupportedKeys.sort();
      errors.insert(
        0,
        'target=$target 不支持参数 ${unsupportedKeys.join("、")}。',
      );
    }
    final exact = _str(args['entryId']) != null;
    if (exact && (_int(args['cursor']) ?? 0) > 0) {
      errors.add('entryId 精准读取仅返回单条记录，不能与 cursor > 0 同用。');
    }
    switch (target) {
      case 'story':
        if (_str(args['storyPath']) == null) {
          errors.add('target=story 时 storyPath 必填。');
        }
        final view = args['view'] == null
            ? LoreStoryReadView.text
            : parseStoryView(_str(args['view']));
        if (view == null) {
          errors.add('view 仅支持 text / raw。');
        } else {
          if (view == LoreStoryReadView.text &&
              (args['anchorCommandIndex'] != null ||
                  args['startCommandIndex'] != null)) {
            errors.add('指令定位需要 view="raw"，文本定位请使用 anchorLineIndex 或 startIndex。');
          }
          if (view == LoreStoryReadView.raw && args['startIndex'] != null) {
            errors.add('view="raw" 请使用 startCommandIndex。');
          }
        }
      case 'character':
        if (_str(args['personId']) == null) {
          errors.add('target=character 时 personId 必填。');
        }
        final section = args['section'] == null
            ? LoreCharacterSection.all
            : parseCharacterSection(_str(args['section']));
        if (section == null) {
          errors.add(
            '人物 section 仅支持 all / profile / appearances / modules / voices / skins。',
          );
        } else {
          if (exact && !characterEntrySections.contains(section)) {
            errors.add(
              '人物 entryId 必须配合 section="modules" / "voices" / "skins" 使用。',
            );
          }
          if (args['formId'] != null &&
              section == LoreCharacterSection.appearances) {
            errors.add('人物出场记录不支持按 formId 过滤。');
          }
        }
      case 'roguelike':
        final section = args['section'] == null
            ? LoreRoguelikeSection.summary
            : parseRoguelikeSection(_str(args['section']));
        if (section == null) {
          errors.add('集成战略 section 仅支持 summary / relics / squads / endings。');
        } else if (_str(args['topicId']) == null &&
            (section != LoreRoguelikeSection.summary || exact)) {
          errors.add('指定非 summary 分区或 entryId 时必须提供 topicId。');
        }
      case 'comic':
        final episode = _str(args['episodeCid']);
        if (episode != null && _str(args['comicCid']) == null) {
          errors.add('传入 episodeCid 必须同时提供 comicCid。');
        }
        final episodeOnlyKeys = <String>[
          for (final key in const [
            'startPage',
            'pageCount',
            'pageNumbers',
            'detailMode',
            'includeImages',
          ])
            if (episode == null && args[key] != null) key,
        ];
        if (episodeOnlyKeys.isNotEmpty) {
          errors.add('${episodeOnlyKeys.join("、")} 需要指定 episodeCid。');
        }
        final pages = args['pageNumbers'];
        if (pages != null &&
            (pages is! List || pages.any((item) => (_int(item) ?? 0) < 1))) {
          errors.add('pageNumbers 必须是正整数数组。');
        }
        for (final key in const ['startPage', 'pageCount']) {
          if (args[key] != null && (_int(args[key]) ?? 0) < 1) {
            errors.add('$key 必须为正整数。');
          }
        }
        if (args['detailMode'] != null &&
            parseComicDetailMode(_str(args['detailMode'])) == null) {
          errors.add('detailMode 仅支持 sheet / single。');
        }
        if (args['includeImages'] != null && args['includeImages'] is! bool) {
          errors.add('includeImages 必须为布尔值。');
        }
    }
    if (errors.isNotEmpty) {
      final allowedFields = allowedFieldsForTarget(target!);
      final example = readExample(target);
      _invalid(
        '${errors.join(" ")} target=$target 支持的参数：${allowedFields.join("、")}（未使用的可选参数请直接省略）。',
        details: <String, Object?>{
          'target': target,
          if (unsupportedKeys.isNotEmpty) 'unsupportedFields': unsupportedKeys,
          'allowedFields': allowedFields,
          'example': ?example,
        },
      );
    }
  }

  static void validateStoryRequest(LoreStoryReadRequest request) =>
      validateRawReadArgs({
        'target': 'story',
        'storyPath': request.storyPath,
        'view': request.view.name,
        'anchorCommandIndex': ?request.anchorCommandIndex,
        if (request.startCommandIndex != 0)
          'startCommandIndex': request.startCommandIndex,
        if (request.startIndex != 0) 'startIndex': request.startIndex,
      });

  static void validateCharacterRequest(LoreCharacterReadRequest request) =>
      validateRawReadArgs({
        'target': 'character',
        'personId': request.personId,
        'section': request.section.name,
        'formId': ?request.formId,
        'entryId': ?request.entryId,
        'cursor': request.cursor,
      });

  static void validateRoguelikeRequest(LoreRoguelikeReadRequest request) =>
      validateRawReadArgs({
        'target': 'roguelike',
        'topicId': ?request.topicId,
        'section': request.section.name,
        'entryId': ?request.entryId,
        'cursor': request.cursor,
      });

  static void validateComicRequest(LoreComicReadRequest request) =>
      validateRawReadArgs({
        'target': 'comic',
        'comicCid': ?request.comicCid,
        'episodeCid': ?request.episodeCid,
        if (request.pageNumbers.isNotEmpty) 'pageNumbers': request.pageNumbers,
        if (request.startPage != 1) 'startPage': request.startPage,
        if (request.pageCount != 4) 'pageCount': request.pageCount,
        if (request.includeImages) 'includeImages': true,
        if (request.detailMode != LoreComicDetailMode.sheet)
          'detailMode': request.detailMode.name,
      });

  static String? _str(Object? value) =>
      value is String && value.trim().isNotEmpty ? value.trim() : null;

  static int? _int(Object? value) =>
      value is num && value.isFinite && value == value.truncate()
      ? value.toInt()
      : null;
}

enum LoreSearchScope { all, dialogue, story, character }

enum LoreStoryReadView { text, raw }

enum LoreCharacterSection { all, profile, appearances, modules, voices, skins }

enum LoreRoguelikeSection { summary, relics, squads, endings }

enum LoreComicDetailMode { sheet, single }

enum LoreRawAnchorStatus { exact, relocated, approximate }

enum LoreRawScriptSource { memory, storyCache, sharedCache, downloaded }

class LoreSearchRequest {
  const LoreSearchRequest({
    this.scope = LoreSearchScope.all,
    this.query = '',
    this.chapter,
    this.groupType,
    this.speaker,
    this.personId,
    this.formId,
    this.lineTypes = const <String>[],
    this.sourceTypes = const <String>[],
    this.sort = 'relevance',
    this.limit = 8,
    this.maxHitsPerStory = 3,
  });

  final LoreSearchScope scope;
  final String query;
  final String? chapter;
  final String? groupType;
  final String? speaker;
  final String? personId;
  final String? formId;
  final List<String> lineTypes;
  final List<String> sourceTypes;
  final String sort;
  final int limit;
  final int maxHitsPerStory;
}

class LoreStoryReadRequest {
  const LoreStoryReadRequest({
    required this.storyPath,
    this.view = LoreStoryReadView.text,
    this.anchorCommandIndex,
    this.anchorLineIndex,
    this.before = 20,
    this.after = 40,
    this.startIndex = 0,
    this.startCommandIndex = 0,
    this.limit = 40,
  });

  final String storyPath;
  final LoreStoryReadView view;
  final int? anchorCommandIndex;
  final int? anchorLineIndex;
  final int before;
  final int after;
  final int startIndex;
  final int startCommandIndex;
  final int limit;
}

class LoreCharacterReadRequest {
  const LoreCharacterReadRequest({
    required this.personId,
    this.section = LoreCharacterSection.all,
    this.formId,
    this.entryId,
    this.cursor = 0,
    this.limit = 20,
    this.maxCharsBudget,
  });

  final String personId;
  final LoreCharacterSection section;
  final String? formId;
  final String? entryId;
  final int cursor;
  final int limit;
  final int? maxCharsBudget;
}

class LoreRoguelikeReadRequest {
  const LoreRoguelikeReadRequest({
    this.topicId,
    this.section = LoreRoguelikeSection.summary,
    this.entryId,
    this.cursor = 0,
    this.limit = 20,
    this.maxCharsBudget,
  });

  final String? topicId;
  final LoreRoguelikeSection section;
  final String? entryId;
  final int cursor;
  final int limit;
  final int? maxCharsBudget;
}

class LoreMusicReadRequest {
  const LoreMusicReadRequest({
    this.albumCid,
    this.songCid,
    this.cursor = 0,
    this.limit = 20,
    this.maxCharsBudget,
  });

  final String? albumCid;
  final String? songCid;
  final int cursor;
  final int limit;
  final int? maxCharsBudget;
}

class LoreComicReadRequest {
  const LoreComicReadRequest({
    this.comicCid,
    this.episodeCid,
    this.startPage = 1,
    this.pageCount = 4,
    this.pageNumbers = const <int>[],
    this.includeImages = false,
    this.detailMode = LoreComicDetailMode.sheet,
    this.cursor = 0,
    this.limit = 20,
    this.maxCharsBudget,
  });

  final String? comicCid;
  final String? episodeCid;
  final int startPage;
  final int pageCount;
  final List<int> pageNumbers;
  final bool includeImages;
  final LoreComicDetailMode detailMode;
  final int cursor;
  final int limit;
  final int? maxCharsBudget;
}

class LoreSnapshotMeta {
  const LoreSnapshotMeta({
    required this.storyCount,
    required this.characterCount,
    this.characterArchiveVersion,
    this.characterArchiveGeneratedAt,
  });

  final int storyCount;
  final int characterCount;
  final String? characterArchiveVersion;
  final String? characterArchiveGeneratedAt;

  Map<String, Object?> toJson() => <String, Object?>{
    'storyCount': storyCount,
    'characterCount': characterCount,
    if (characterArchiveVersion != null)
      'characterArchiveVersion': characterArchiveVersion,
    if (characterArchiveGeneratedAt != null)
      'characterArchiveGeneratedAt': characterArchiveGeneratedAt,
  };
}

class LoreCharacterHit {
  const LoreCharacterHit({
    required this.personId,
    required this.name,
    required this.kind,
    required this.appellation,
    required this.aliases,
    required this.faction,
    required this.profession,
    required this.rarity,
    required this.forms,
    required this.storyCount,
    required this.lineCount,
  });

  final String personId;
  final String name;
  final String kind;
  final String appellation;
  final List<String> aliases;
  final String faction;
  final String profession;
  final int rarity;
  final List<Map<String, Object?>> forms;
  final int storyCount;
  final int lineCount;

  Map<String, Object?> toJson() => <String, Object?>{
    'personId': personId,
    'name': name,
    'kind': kind,
    'appellation': appellation,
    'aliases': List<String>.of(aliases),
    'faction': faction,
    'profession': profession,
    'rarity': rarity,
    'forms': [for (final form in forms) Map<String, Object?>.of(form)],
    'storyCount': storyCount,
    'lineCount': lineCount,
  };
}

class LoreStoryHit {
  const LoreStoryHit({
    required this.storyPath,
    required this.chapter,
    required this.code,
    required this.name,
    required this.tag,
    required this.groupType,
    required this.lineCount,
  });

  final String storyPath;
  final String chapter;
  final String code;
  final String name;
  final String tag;
  final String groupType;
  final int lineCount;

  Map<String, Object?> toJson() => <String, Object?>{
    'storyPath': storyPath,
    'chapter': chapter,
    'code': code,
    'name': name,
    'tag': tag,
    'groupType': groupType,
    'lineCount': lineCount,
  };
}

class LoreDialogueHitItem {
  const LoreDialogueHitItem({
    required this.lineIndex,
    required this.commandIndex,
    required this.line,
    required this.type,
    required this.speaker,
    this.personId,
    required this.text,
    this.contextBefore = const <String>[],
    this.contextAfter = const <String>[],
  });

  final int lineIndex;
  final int commandIndex;
  final int line;
  final String type;
  final String speaker;
  final String? personId;
  final String text;
  final List<String> contextBefore;
  final List<String> contextAfter;

  Map<String, Object?> toJson() => <String, Object?>{
    'lineIndex': lineIndex,
    'commandIndex': commandIndex,
    'line': line,
    'type': type,
    'speaker': speaker,
    if (personId != null) 'personId': personId,
    'text': text,
    if (contextBefore.isNotEmpty)
      'contextBefore': List<String>.of(contextBefore),
    if (contextAfter.isNotEmpty) 'contextAfter': List<String>.of(contextAfter),
  };
}

class LoreDialogueStoryGroup {
  const LoreDialogueStoryGroup({
    required this.storyPath,
    required this.chapter,
    required this.title,
    required this.totalHitsInStory,
    required this.hits,
  });

  final String storyPath;
  final String chapter;
  final String title;
  final int totalHitsInStory;
  final List<LoreDialogueHitItem> hits;

  Map<String, Object?> toJson() => <String, Object?>{
    'storyPath': storyPath,
    'chapter': chapter,
    'title': title,
    'totalHitsInStory': totalHitsInStory,
    'hits': [for (final hit in hits) hit.toJson()],
  };
}

class LoreExtraHitItem {
  const LoreExtraHitItem({
    required this.sourceType,
    required this.entryId,
    required this.title,
    required this.excerpt,
    this.subtitle = '',
    this.subType = '',
    this.personId = '',
    this.personName = '',
    this.personIds = const <String>[],
    this.formId = '',
    this.formName = '',
    this.topicId = '',
    this.topicName = '',
    this.readArgs,
  });

  final String sourceType;
  final String entryId;
  final String title;
  final String excerpt;
  final String subtitle;
  final String subType;
  final String personId;
  final String personName;
  final List<String> personIds;
  final String formId;
  final String formName;
  final String topicId;
  final String topicName;
  final Map<String, Object?>? readArgs;

  Map<String, Object?> toJson() => <String, Object?>{
    'sourceType': sourceType,
    'entryId': entryId,
    'title': title,
    if (subtitle.isNotEmpty) 'subtitle': subtitle,
    if (subType.isNotEmpty) 'subType': subType,
    if (personId.isNotEmpty) 'personId': personId,
    if (personName.isNotEmpty) 'personName': personName,
    if (personIds.length > 1) 'personIds': List<String>.of(personIds),
    if (formId.isNotEmpty) 'formId': formId,
    if (formName.isNotEmpty) 'formName': formName,
    if (topicId.isNotEmpty) 'topicId': topicId,
    if (topicName.isNotEmpty) 'topicName': topicName,
    'excerpt': excerpt,
    if (readArgs != null && readArgs!.isNotEmpty)
      'readArgs': Map<String, Object?>.of(readArgs!),
  };
}

class LoreSearchResult {
  const LoreSearchResult({
    required this.scope,
    this.source = 'local_bundle',
    required this.snapshot,
    this.searchedSources = const <String>[],
    this.skippedSources = const <String>[],
    this.characters = const <LoreCharacterHit>[],
    this.stories = const <LoreStoryHit>[],
    this.dialogues = const <LoreDialogueStoryGroup>[],
    this.extraHits = const <LoreExtraHitItem>[],
    this.truncated = false,
    this.notices = const <String>[],
  });

  final LoreSearchScope scope;
  final String source;
  final LoreSnapshotMeta snapshot;
  final List<String> searchedSources;
  final List<String> skippedSources;
  final List<LoreCharacterHit> characters;
  final List<LoreStoryHit> stories;
  final List<LoreDialogueStoryGroup> dialogues;
  final List<LoreExtraHitItem> extraHits;
  final bool truncated;
  final List<String> notices;

  int get totalHits =>
      characters.length + stories.length + dialogues.length + extraHits.length;

  Map<String, Object?> toJson() => <String, Object?>{
    'scope': scope.name,
    'source': source,
    'snapshot': snapshot.toJson(),
    'totalHits': totalHits,
    if (searchedSources.isNotEmpty)
      'searchedSources': List<String>.of(searchedSources),
    if (skippedSources.isNotEmpty)
      'skippedSources': List<String>.of(skippedSources),
    if (characters.isNotEmpty)
      'characters': [for (final item in characters) item.toJson()],
    if (stories.isNotEmpty)
      'stories': [for (final item in stories) item.toJson()],
    if (dialogues.isNotEmpty)
      'dialogues': [for (final item in dialogues) item.toJson()],
    if (extraHits.isNotEmpty)
      'extraHits': [for (final item in extraHits) item.toJson()],
    'truncated': truncated,
    if (notices.isNotEmpty) 'notices': List<String>.of(notices),
  };
}

class LoreStoryTextLine {
  const LoreStoryTextLine({
    required this.lineIndex,
    required this.commandIndex,
    required this.line,
    required this.type,
    required this.speaker,
    this.personId,
    required this.text,
  });

  final int lineIndex;
  final int commandIndex;
  final int line;
  final String type;
  final String speaker;
  final String? personId;
  final String text;

  Map<String, Object?> toJson() => <String, Object?>{
    'lineIndex': lineIndex,
    'commandIndex': commandIndex,
    'line': line,
    'type': type,
    'speaker': speaker,
    if (personId != null) 'personId': personId,
    'text': text,
  };
}

class LoreStoryReadResult {
  const LoreStoryReadResult({
    required this.storyPath,
    required this.chapter,
    required this.title,
    required this.view,
    required this.totalLines,
    required this.startIndex,
    this.lines = const <LoreStoryTextLine>[],
    this.nextStartIndex,
    this.rawAvailable = false,
    this.rawSource,
    this.rawError,
    this.fallbackView,
    this.anchorStatus,
    this.totalCommands,
    this.startCommandIndex,
    this.endCommandIndex,
    this.stageBeforeWindow,
    this.rawLines = const <String>[],
    this.unsupportedTagsInWindow = const <String>[],
    this.legacyTagsInWindow = const <String>[],
    this.nextCommandIndex,
    this.truncated = false,
    this.notices = const <String>[],
  });

  final String storyPath;
  final String chapter;
  final String title;
  final LoreStoryReadView view;
  final int totalLines;
  final int startIndex;
  final List<LoreStoryTextLine> lines;
  final int? nextStartIndex;
  final bool rawAvailable;
  final LoreRawScriptSource? rawSource;
  final String? rawError;
  final LoreStoryReadView? fallbackView;
  final LoreRawAnchorStatus? anchorStatus;
  final int? totalCommands;
  final int? startCommandIndex;
  final int? endCommandIndex;
  final Map<String, Object?>? stageBeforeWindow;
  final List<String> rawLines;
  final List<String> unsupportedTagsInWindow;
  final List<String> legacyTagsInWindow;
  final int? nextCommandIndex;
  final bool truncated;
  final List<String> notices;

  /// 原始脚本与索引文本分别使用指令和行号。只保留能完整放入结果的前缀，
  /// 同步调整窗口边界，避免调用方按裁剪前的游标跳过内容。
  Map<String, Object?> toToolJson(int budget) {
    final result = toJson();
    if (jsonEncode(result).length <= budget) return result;
    final raw = rawAvailable && view == LoreStoryReadView.raw;
    final key = raw ? 'rawLines' : 'lines';
    final items = result[key] as List? ?? const [];
    result['truncated'] = true;
    result['notices'] = [...notices, '本页受字符预算限制，请按返回的续读位置继续。'];
    for (var count = items.length - 1; count > 0;) {
      result[key] = items.take(count).toList();
      if (raw) {
        final next = (startCommandIndex ?? 0) + count;
        result['endCommandIndex'] = next - 1;
        result['nextCommandIndex'] = next;
      } else {
        result['nextStartIndex'] = startIndex + count;
      }
      final size = jsonEncode(result).length;
      if (size <= budget) return result;
      if (count == 1) break;
      count = (count * budget ~/ size).clamp(1, count - 1);
    }
    throw const LoreProviderException(
      LoreErrorCode.resultTooLarge,
      '当前剧情窗口无法容纳一条完整记录，请缩小范围或切换读取视图。',
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'storyPath': storyPath,
    'chapter': chapter,
    'title': title,
    'view': view.name,
    'totalLines': totalLines,
    'startIndex': startIndex,
    if (view == LoreStoryReadView.text ||
        fallbackView == LoreStoryReadView.text) ...<String, Object?>{
      if (lines.isNotEmpty) 'lines': [for (final line in lines) line.toJson()],
      if (nextStartIndex != null) 'nextStartIndex': nextStartIndex,
    },
    if (view == LoreStoryReadView.raw) ...<String, Object?>{
      'rawAvailable': rawAvailable,
      if (rawSource != null) 'rawSource': rawSource!.name,
      if (anchorStatus != null) 'anchorStatus': anchorStatus!.name,
      if (totalCommands != null) 'totalCommands': totalCommands,
      if (startCommandIndex != null) 'startCommandIndex': startCommandIndex,
      if (endCommandIndex != null) 'endCommandIndex': endCommandIndex,
      if (stageBeforeWindow != null)
        'stageBeforeWindow': Map<String, Object?>.of(stageBeforeWindow!),
      if (rawLines.isNotEmpty) 'rawLines': List<String>.of(rawLines),
      if (unsupportedTagsInWindow.isNotEmpty)
        'unsupportedTagsInWindow': List<String>.of(unsupportedTagsInWindow),
      if (legacyTagsInWindow.isNotEmpty)
        'legacyTagsInWindow': List<String>.of(legacyTagsInWindow),
      if (nextCommandIndex != null) 'nextCommandIndex': nextCommandIndex,
    },
    if (rawError != null) 'rawError': rawError,
    if (fallbackView != null) 'fallbackView': fallbackView!.name,
    'truncated': truncated,
    if (notices.isNotEmpty) 'notices': List<String>.of(notices),
  };
}

class LoreCharacterProfileEntry {
  const LoreCharacterProfileEntry({
    required this.title,
    required this.text,
    this.formId,
    this.formIds = const <String>[],
  });

  final String title;
  final String text;
  final String? formId;
  final List<String> formIds;

  Map<String, Object?> toJson() => <String, Object?>{
    'title': title,
    'text': text,
    if (formId != null) 'formId': formId,
    if (formIds.isNotEmpty) 'formIds': List<String>.of(formIds),
  };
}

class LoreCharacterAppearanceItem {
  const LoreCharacterAppearanceItem({
    required this.storyPath,
    required this.chapter,
    required this.title,
    required this.lineCount,
    this.snippets = const <Map<String, Object?>>[],
  });

  final String storyPath;
  final String chapter;
  final String title;
  final int lineCount;
  final List<Map<String, Object?>> snippets;

  Map<String, Object?> toJson() => <String, Object?>{
    'storyPath': storyPath,
    'chapter': chapter,
    'title': title,
    'lineCount': lineCount,
    if (snippets.isNotEmpty)
      'snippets': [
        for (final snippet in snippets) Map<String, Object?>.of(snippet),
      ],
  };
}

class LoreCharacterReadResult {
  const LoreCharacterReadResult({
    required this.personId,
    required this.name,
    required this.kind,
    required this.appellation,
    required this.aliases,
    required this.faction,
    required this.profession,
    required this.rarity,
    required this.forms,
    required this.storyCount,
    required this.lineCount,
    this.profile = const <LoreCharacterProfileEntry>[],
    this.appearances = const <LoreCharacterAppearanceItem>[],
    this.modules = const <Map<String, Object?>>[],
    this.voiceLangs = const <Map<String, Object?>>[],
    this.voiceLangsByForm = const <String, List<Map<String, Object?>>>{},
    this.voices = const <Map<String, Object?>>[],
    this.skins = const <Map<String, Object?>>[],
    this.extraCounts,
    this.nextCursor,
    this.truncated = false,
    this.notices = const <String>[],
  });

  final String personId;
  final String name;
  final String kind;
  final String appellation;
  final List<String> aliases;
  final String faction;
  final String profession;
  final int rarity;
  final List<Map<String, Object?>> forms;
  final int storyCount;
  final int lineCount;
  final List<LoreCharacterProfileEntry> profile;
  final List<LoreCharacterAppearanceItem> appearances;
  final List<Map<String, Object?>> modules;
  final List<Map<String, Object?>> voiceLangs;
  final Map<String, List<Map<String, Object?>>> voiceLangsByForm;
  final List<Map<String, Object?>> voices;
  final List<Map<String, Object?>> skins;
  final Map<String, int>? extraCounts;
  final int? nextCursor;
  final bool truncated;
  final List<String> notices;

  Map<String, Object?> toJson() => <String, Object?>{
    'personId': personId,
    'name': name,
    'kind': kind,
    'appellation': appellation,
    'aliases': List<String>.of(aliases),
    'faction': faction,
    'profession': profession,
    'rarity': rarity,
    'forms': [for (final form in forms) Map<String, Object?>.of(form)],
    'storyCount': storyCount,
    'lineCount': lineCount,
    if (extraCounts != null && extraCounts!.isNotEmpty)
      'extraCounts': Map<String, int>.of(extraCounts!),
    if (profile.isNotEmpty)
      'profile': [for (final entry in profile) entry.toJson()],
    if (appearances.isNotEmpty)
      'appearances': [for (final item in appearances) item.toJson()],
    if (modules.isNotEmpty)
      'modules': [for (final item in modules) Map<String, Object?>.of(item)],
    if (voiceLangs.isNotEmpty)
      'voiceLangs': [
        for (final item in voiceLangs) Map<String, Object?>.of(item),
      ],
    if (voiceLangsByForm.isNotEmpty)
      'voiceLangsByForm': <String, List<Map<String, Object?>>>{
        for (final entry in voiceLangsByForm.entries)
          entry.key: [
            for (final item in entry.value) Map<String, Object?>.of(item),
          ],
      },
    if (voices.isNotEmpty)
      'voices': [for (final item in voices) Map<String, Object?>.of(item)],
    if (skins.isNotEmpty)
      'skins': [for (final item in skins) Map<String, Object?>.of(item)],
    if (nextCursor != null) 'nextCursor': nextCursor,
    'truncated': truncated,
    if (notices.isNotEmpty) 'notices': List<String>.of(notices),
  };
}

class LoreRoguelikeReadResult {
  const LoreRoguelikeReadResult({
    this.topicId,
    this.topicName,
    this.lineText,
    required this.section,
    this.topics = const <Map<String, Object?>>[],
    this.items = const <Map<String, Object?>>[],
    this.nextCursor,
    this.truncated = false,
    this.notices = const <String>[],
  });

  final String? topicId;
  final String? topicName;
  final String? lineText;
  final LoreRoguelikeSection section;
  final List<Map<String, Object?>> topics;
  final List<Map<String, Object?>> items;
  final int? nextCursor;
  final bool truncated;
  final List<String> notices;

  Map<String, Object?> toJson() => <String, Object?>{
    if (topicId != null) 'topicId': topicId,
    if (topicName != null) 'topicName': topicName,
    if (lineText != null && lineText!.isNotEmpty) 'lineText': lineText,
    'section': section.name,
    if (topics.isNotEmpty)
      'topics': [for (final t in topics) Map<String, Object?>.of(t)],
    if (items.isNotEmpty)
      'items': [for (final item in items) Map<String, Object?>.of(item)],
    if (nextCursor != null) 'nextCursor': nextCursor,
    'truncated': truncated,
    if (notices.isNotEmpty) 'notices': List<String>.of(notices),
  };
}

class LoreMusicReadResult {
  const LoreMusicReadResult({
    this.albumCid,
    this.albumName,
    this.albumIntro,
    this.songCid,
    this.songName,
    this.artists = const <String>[],
    this.hasLyrics = false,
    this.lyrics = const <String>[],
    this.mvUrl,
    this.officialUrl,
    this.albums = const <Map<String, Object?>>[],
    this.songs = const <Map<String, Object?>>[],
    this.nextCursor,
    this.truncated = false,
    this.notices = const <String>[],
  });

  final String? albumCid;
  final String? albumName;
  final String? albumIntro;
  final String? songCid;
  final String? songName;
  final List<String> artists;
  final bool hasLyrics;
  final List<String> lyrics;
  final String? mvUrl;
  final String? officialUrl;
  final List<Map<String, Object?>> albums;
  final List<Map<String, Object?>> songs;
  final int? nextCursor;
  final bool truncated;
  final List<String> notices;

  Map<String, Object?> toJson() => <String, Object?>{
    if (albumCid != null && albumCid!.isNotEmpty) 'albumCid': albumCid,
    if (albumName != null && albumName!.isNotEmpty) 'albumName': albumName,
    if (albumIntro != null && albumIntro!.isNotEmpty) 'albumIntro': albumIntro,
    if (songCid != null && songCid!.isNotEmpty) 'songCid': songCid,
    if (songName != null && songName!.isNotEmpty) 'songName': songName,
    if (artists.isNotEmpty) 'artists': List<String>.of(artists),
    if (songCid != null && songCid!.isNotEmpty) 'hasLyrics': hasLyrics,
    if (lyrics.isNotEmpty) 'lyrics': List<String>.of(lyrics),
    if (mvUrl != null && mvUrl!.isNotEmpty) 'mvUrl': mvUrl,
    if (officialUrl != null && officialUrl!.isNotEmpty)
      'officialUrl': officialUrl,
    if (albums.isNotEmpty)
      'albums': [for (final item in albums) Map<String, Object?>.of(item)],
    if (songs.isNotEmpty)
      'songs': [for (final item in songs) Map<String, Object?>.of(item)],
    if (nextCursor != null) 'nextCursor': nextCursor,
    'truncated': truncated,
    if (notices.isNotEmpty) 'notices': List<String>.of(notices),
  };
}

/// 漫画单页原始图像字节与元信息，由工具执行器在独立 Isolate 中拼装为多模态对照拼图或高清单页。
class LoreComicRawPage {
  const LoreComicRawPage({
    required this.pageNum,
    required this.bytes,
    this.width = 0,
    this.height = 0,
    this.doublePage = false,
  });

  final int pageNum;
  final Uint8List bytes;
  final int width;
  final int height;
  final bool doublePage;
}

class LoreComicReadResult {
  const LoreComicReadResult({
    this.comicCid,
    this.comicTitle,
    this.subtitle,
    this.comicType,
    this.typeLabel,
    this.authors = const <String>[],
    this.keywords = const <String>[],
    this.introduction,
    this.direction,
    this.officialUrl,
    this.episodeCid,
    this.episodeLabel,
    this.totalPages,
    this.nextStartPage,
    this.comics = const <Map<String, Object?>>[],
    this.episodes = const <Map<String, Object?>>[],
    this.pageInfos = const <Map<String, Object?>>[],
    this.rawPages = const <LoreComicRawPage>[],
    this.failedPages = const <int>[],
    this.nextCursor,
    this.truncated = false,
    this.notices = const <String>[],
  });

  final String? comicCid;
  final String? comicTitle;
  final String? subtitle;
  final int? comicType;
  final String? typeLabel;
  final List<String> authors;
  final List<String> keywords;
  final String? introduction;
  final String? direction;
  final String? officialUrl;
  final String? episodeCid;
  final String? episodeLabel;
  final int? totalPages;
  final int? nextStartPage;
  final List<Map<String, Object?>> comics;
  final List<Map<String, Object?>> episodes;
  final List<Map<String, Object?>> pageInfos;
  final List<LoreComicRawPage> rawPages;
  final List<int> failedPages;
  final int? nextCursor;
  final bool truncated;
  final List<String> notices;

  Map<String, Object?> toJson() => <String, Object?>{
    if (comicCid != null && comicCid!.isNotEmpty) 'comicCid': comicCid,
    if (comicTitle != null && comicTitle!.isNotEmpty) 'comicTitle': comicTitle,
    if (subtitle != null && subtitle!.isNotEmpty) 'subtitle': subtitle,
    if (comicType != null) 'comicType': comicType,
    if (typeLabel != null && typeLabel!.isNotEmpty) 'typeLabel': typeLabel,
    if (authors.isNotEmpty) 'authors': List<String>.of(authors),
    if (keywords.isNotEmpty) 'keywords': List<String>.of(keywords),
    if (introduction != null && introduction!.isNotEmpty)
      'introduction': introduction,
    if (direction != null && direction!.isNotEmpty) 'direction': direction,
    if (officialUrl != null && officialUrl!.isNotEmpty)
      'officialUrl': officialUrl,
    if (episodeCid != null && episodeCid!.isNotEmpty) 'episodeCid': episodeCid,
    if (episodeLabel != null && episodeLabel!.isNotEmpty)
      'episodeLabel': episodeLabel,
    if (totalPages != null) 'totalPages': totalPages,
    if (nextStartPage != null) 'nextStartPage': nextStartPage,
    if (comics.isNotEmpty)
      'comics': [for (final item in comics) Map<String, Object?>.of(item)],
    if (episodes.isNotEmpty)
      'episodes': [for (final item in episodes) Map<String, Object?>.of(item)],
    if (pageInfos.isNotEmpty)
      'pageInfos': [
        for (final item in pageInfos) Map<String, Object?>.of(item),
      ],
    if (failedPages.isNotEmpty) 'failedPages': List<int>.of(failedPages),
    if (nextCursor != null) 'nextCursor': nextCursor,
    'truncated': truncated,
    if (notices.isNotEmpty) 'notices': List<String>.of(notices),
  };
}

/// 编辑器侧的剧情与人物档案只读检索接口。
abstract interface class EditorLoreProvider {
  Future<LoreSearchResult> search(
    LoreSearchRequest request, {
    LoreCancelToken? cancelToken,
  });

  Future<LoreStoryReadResult> readStory(
    LoreStoryReadRequest request, {
    LoreCancelToken? cancelToken,
  });

  Future<LoreCharacterReadResult> readCharacter(
    LoreCharacterReadRequest request, {
    LoreCancelToken? cancelToken,
  });

  Future<LoreRoguelikeReadResult> readRoguelike(
    LoreRoguelikeReadRequest request, {
    LoreCancelToken? cancelToken,
  });

  Future<LoreMusicReadResult> readMusic(
    LoreMusicReadRequest request, {
    LoreCancelToken? cancelToken,
  });

  Future<LoreComicReadResult> readComic(
    LoreComicReadRequest request, {
    LoreCancelToken? cancelToken,
  });
}

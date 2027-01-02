/// 剧情编辑器内置 Agent 使用的只读剧情与人物档案检索契约。
///
/// 本文件只描述请求、响应和异常，不依赖具体索引实现，便于测试注入与模块解耦。
library;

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
  const LoreProviderException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'LoreProviderException($code): $message';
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
    'forms': [
      for (final form in forms) Map<String, Object?>.of(form),
    ],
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

  Map<String, Object?> toJson() => <String, Object?>{
    'scope': scope.name,
    'source': source,
    'snapshot': snapshot.toJson(),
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

  Map<String, Object?> toJson() => <String, Object?>{
    'storyPath': storyPath,
    'chapter': chapter,
    'title': title,
    'view': view.name,
    'totalLines': totalLines,
    'startIndex': startIndex,
    if (view == LoreStoryReadView.text ||
        fallbackView == LoreStoryReadView.text) ...<String, Object?>{
      if (lines.isNotEmpty)
        'lines': [for (final line in lines) line.toJson()],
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
    'forms': [
      for (final form in forms) Map<String, Object?>.of(form),
    ],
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

/// 剧情编辑器内置 Agent 使用的只读剧情与人物档案检索契约。
///
/// 本文件只描述请求、响应和异常，不依赖具体索引实现，便于测试注入与模块解耦。
library;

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

enum LoreCharacterSection { all, profile, appearances }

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
    this.lineTypes = const <String>[],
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
  final List<String> lineTypes;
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
    this.cursor = 0,
    this.limit = 20,
  });

  final String personId;
  final LoreCharacterSection section;
  final int cursor;
  final int limit;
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

class LoreSearchResult {
  const LoreSearchResult({
    required this.scope,
    this.source = 'local_bundle',
    required this.snapshot,
    this.characters = const <LoreCharacterHit>[],
    this.stories = const <LoreStoryHit>[],
    this.dialogues = const <LoreDialogueStoryGroup>[],
    this.truncated = false,
    this.notices = const <String>[],
  });

  final LoreSearchScope scope;
  final String source;
  final LoreSnapshotMeta snapshot;
  final List<LoreCharacterHit> characters;
  final List<LoreStoryHit> stories;
  final List<LoreDialogueStoryGroup> dialogues;
  final bool truncated;
  final List<String> notices;

  Map<String, Object?> toJson() => <String, Object?>{
    'scope': scope.name,
    'source': source,
    'snapshot': snapshot.toJson(),
    if (characters.isNotEmpty)
      'characters': [for (final item in characters) item.toJson()],
    if (stories.isNotEmpty)
      'stories': [for (final item in stories) item.toJson()],
    if (dialogues.isNotEmpty)
      'dialogues': [for (final item in dialogues) item.toJson()],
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
    if (profile.isNotEmpty)
      'profile': [for (final entry in profile) entry.toJson()],
    if (appearances.isNotEmpty)
      'appearances': [for (final item in appearances) item.toJson()],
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
}

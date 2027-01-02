import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/lore_extra/lore_extra_format.dart';
import 'package:arknights_story_player/app/lore_extra/lore_extra_search.dart';
import 'package:arknights_story_player/app/lore_extra/roguelike_archive_data.dart';
import 'package:arknights_story_player/app/story_index/story_index_format.dart';
import 'package:arknights_story_player/app/story_index/story_line_replay.dart';
import 'package:arknights_story_player/app/story_index/story_search_engine.dart';
import 'package:arknights_story_player/story_editor/agent/editor_lore_provider.dart';
import 'package:arknights_story_player/story_editor/shared/command_catalog.dart';
import 'package:arknights_story_player/story_player/data/cache_control.dart';
import 'package:arknights_story_player/story_player/data/story_repository.dart';
import 'package:arknights_story_player/story_player/script.dart';

/// 应用层只读档案检索实现：对接随包剧情全文索引、人物档案索引与瞬态原始脚本。
class AppLoreProvider implements EditorLoreProvider {
  AppLoreProvider({
    required this.storyEngineLoader,
    required this.characterRepository,
    required this.storyRepository,
    this.extraSearchEngineLoader,
    RoguelikeRepository? roguelikeRepository,
    this.maxCachedRawScripts = 8,
    this.rawDownloadTimeout = const Duration(seconds: 15),
  }) : roguelikeRepository = roguelikeRepository ?? RoguelikeRepository();

  final Future<StorySearchEngine> Function() storyEngineLoader;
  final CharacterRepository characterRepository;
  final StoryRepository storyRepository;
  final Future<LoreExtraSearchEngine?> Function()? extraSearchEngineLoader;
  final RoguelikeRepository roguelikeRepository;
  final int maxCachedRawScripts;
  final Duration rawDownloadTimeout;

  StorySearchEngine? _engine;
  Future<StorySearchEngine>? _engineFuture;
  Map<String, IndexedStoryMeta> _storyMetaByPath = const {};
  CharacterIndex? _characterIndex;
  Future<CharacterIndex>? _characterFuture;
  LoreExtraSearchEngine? _extraEngine;
  Future<LoreExtraSearchEngine?>? _extraEngineFuture;

  /// 按 storyPath 缓存已解析的原始脚本文档，按最近使用顺序淘汰。
  final LinkedHashMap<String, LoadedRawScript> _rawCache =
      LinkedHashMap<String, LoadedRawScript>();

  Future<StorySearchEngine> _loadEngine() async {
    final cached = _engine;
    if (cached != null) return cached;
    final future = _engineFuture ??= _createEngine();
    try {
      return await future;
    } catch (error) {
      if (identical(_engineFuture, future)) _engineFuture = null;
      throw LoreProviderException(
        'LORE_INDEX_UNAVAILABLE',
        '随包剧情索引加载失败：$error',
      );
    }
  }

  Future<StorySearchEngine> _createEngine() async {
    final engine = await storyEngineLoader();
    _engine = engine;
    _storyMetaByPath = {
      for (final meta in engine.meta.stories) meta.path: meta,
    };
    return engine;
  }

  Future<StorySearchEngine?> _tryLoadEngine() async {
    try {
      return await _loadEngine();
    } on LoreProviderException {
      return null;
    }
  }

  Future<CharacterIndex> _loadCharacterIndex() async {
    final cached = _characterIndex;
    if (cached != null) return cached;
    final future = _characterFuture ??= _createCharacterIndex();
    try {
      return await future;
    } catch (error) {
      if (identical(_characterFuture, future)) _characterFuture = null;
      throw LoreProviderException(
        'LORE_INDEX_UNAVAILABLE',
        '人物档案索引加载失败：$error',
      );
    }
  }

  Future<CharacterIndex> _createCharacterIndex() async {
    final index = await characterRepository.loadIndex();
    _characterIndex = index;
    return index;
  }

  Future<CharacterIndex?> _tryLoadCharacterIndex() async {
    try {
      return await _loadCharacterIndex();
    } on LoreProviderException {
      return null;
    }
  }

  Future<LoreExtraSearchEngine?> _tryLoadExtraEngine() async {
    final cached = _extraEngine;
    if (cached != null) return cached;
    final future = _extraEngineFuture ??= () async {
      try {
        final loader = extraSearchEngineLoader;
        final loaded = loader != null
            ? await loader()
            : await LoreExtraSearchEngine.open();
        _extraEngine = loaded;
        return loaded;
      } catch (_) {
        return null;
      }
    }();
    final result = await future;
    if (result == null && identical(_extraEngineFuture, future)) {
      _extraEngineFuture = null;
    }
    return result;
  }

  void _throwIfCancelled(LoreCancelToken? cancelToken, String message) {
    if (cancelToken?.isCancelled ?? false) {
      throw LoreProviderException('CANCELLED', message);
    }
  }

  // ---- 检索 ----

  @override
  Future<LoreSearchResult> search(
    LoreSearchRequest request, {
    LoreCancelToken? cancelToken,
  }) async {
    _throwIfCancelled(cancelToken, '检索已取消。');
    final scope = request.scope;
    final normalizedSourceTypes = <String>{
      for (final raw in request.sourceTypes)
        if (raw.trim().isNotEmpty) raw.trim().toLowerCase(),
    };
    final requestedExtraTypes = <LoreExtraSourceType>{};
    var includeStory = normalizedSourceTypes.isEmpty;
    for (final s in normalizedSourceTypes) {
      if (s == 'story') {
        includeStory = true;
      } else {
        final parsed = LoreExtraSourceType.tryParse(s);
        if (parsed == null) {
          throw LoreProviderException(
            'INVALID_OPERATION',
            'sourceTypes 仅支持 story / module / voice / skin / roguelike：$s',
          );
        }
        requestedExtraTypes.add(parsed);
      }
    }

    final needsEngine = scope != LoreSearchScope.character && includeStory;
    final needsCharacter =
        scope == LoreSearchScope.all || scope == LoreSearchScope.character;

    final engine = needsEngine ? await _loadEngine() : await _tryLoadEngine();
    final charIndex = needsCharacter
        ? await _loadCharacterIndex()
        : await _tryLoadCharacterIndex();
    final shouldSearchExtra =
        requestedExtraTypes.isNotEmpty ||
        (normalizedSourceTypes.isEmpty &&
            (scope == LoreSearchScope.all || scope == LoreSearchScope.dialogue));
    final extraEngine = shouldSearchExtra ? await _tryLoadExtraEngine() : null;
    _throwIfCancelled(cancelToken, '检索已取消。');

    final snapshot = LoreSnapshotMeta(
      storyCount: engine?.meta.stories.length ?? 0,
      characterCount: charIndex?.people.length ?? 0,
      characterArchiveVersion: charIndex?.version,
      characterArchiveGeneratedAt: charIndex?.generatedAt
          ?.toUtc()
          .toIso8601String(),
    );

    var truncated = false;
    final notices = <String>[];

    final characters = <LoreCharacterHit>[];
    if (scope == LoreSearchScope.all || scope == LoreSearchScope.character) {
      if (charIndex != null) {
        final personId = request.personId?.trim() ?? '';
        final charQuery = request.query.trim().isNotEmpty
            ? request.query
            : (request.speaker?.trim() ?? '');
        final shouldSearchCharacters =
            scope == LoreSearchScope.character ||
            personId.isNotEmpty ||
            charQuery.isNotEmpty;
        if (shouldSearchCharacters) {
          final matched = personId.isNotEmpty
              ? charIndex.people
                    .where((person) => person.id == personId)
                    .toList()
              : charIndex.search(query: charQuery);
          final limit = math.max(0, request.limit);
          if (matched.length > limit) truncated = true;
          characters.addAll(matched.take(limit).map(_characterHit));
        }
      }
    }

    final stories = <LoreStoryHit>[];
    if (includeStory &&
        (scope == LoreSearchScope.all || scope == LoreSearchScope.story) &&
        engine != null) {
      final matched = _matchStories(engine, request);
      final limit = math.max(0, request.limit);
      if (matched.length > limit) truncated = true;
      stories.addAll(matched.take(limit).map(_storyHit));
    }

    final dialogues = <LoreDialogueStoryGroup>[];
    if (includeStory &&
        (scope == LoreSearchScope.all || scope == LoreSearchScope.dialogue) &&
        engine != null) {
      final lineTypes = _parseLineTypes(request.lineTypes);
      final searchToken = StorySearchCancelToken();
      void onCancel() => searchToken.cancel();
      cancelToken?.addListener(onCancel);
      try {
        final result = await engine.search(
          StorySearchQuery(
            rawQuery: request.query,
            groupTypes: <String>{
              if ((request.groupType ?? '').trim().isNotEmpty)
                request.groupType!.trim(),
            },
            chapter: request.chapter,
            personId: request.personId,
            speakerContains: request.speaker,
            lineTypes: lineTypes,
            sort: request.sort == 'storyOrder'
                ? StorySearchSort.storyOrder
                : StorySearchSort.relevance,
            maxStories: math.max(0, request.limit),
            maxHitsPerStory: request.maxHitsPerStory,
            contextRadius: 1,
          ),
          cancelToken: searchToken,
        );
        if (result.cancelled || (cancelToken?.isCancelled ?? false)) {
          throw const LoreProviderException('CANCELLED', '检索已取消。');
        }
        if (result.hasMore) truncated = true;
        final notice = result.diagnostics.notice;
        if (notice != null && notice.trim().isNotEmpty) {
          notices.add(notice);
        }
        for (final group in result.groups) {
          dialogues.add(_dialogueGroup(engine, group));
        }
        if ((request.personId ?? '').trim().isNotEmpty && dialogues.isEmpty) {
          notices.add('未找到该人物在指定条件下的台词；若对话使用了其他称呼，可改用 speaker 参数按原始说话人名称复查。');
        }
      } finally {
        cancelToken?.removeListener(onCancel);
      }
    }

    final extraHits = <LoreExtraHitItem>[];
    if (shouldSearchExtra && extraEngine != null) {
      final extraResult = extraEngine.search(
        LoreExtraSearchQuery(
          rawQuery: request.query,
          sourceTypes: requestedExtraTypes,
          personId: request.personId,
          limit: math.max(0, request.limit),
        ),
      );
      if (extraResult.hasMore) truncated = true;
      for (final hit in extraResult.hits) {
        extraHits.add(
          LoreExtraHitItem(
            sourceType: hit.doc.source.code,
            entryId: hit.doc.entryId,
            title: hit.doc.title,
            subtitle: hit.doc.subtitle,
            subType: hit.doc.subType,
            personId: hit.doc.personId,
            personName: hit.doc.personName,
            formId: hit.doc.formId,
            topicId: hit.doc.topicId,
            topicName: hit.doc.topicName,
            excerpt: _truncate(hit.excerpt, 240),
          ),
        );
      }
    } else if (requestedExtraTypes.isNotEmpty && extraEngine == null) {
      notices.add('扩展档案索引未就绪，暂时无法检索模组/语音/时装/集成战略文本。');
    }

    return LoreSearchResult(
      scope: scope,
      source: 'local_bundle',
      snapshot: snapshot,
      characters: characters,
      stories: stories,
      dialogues: dialogues,
      extraHits: extraHits,
      truncated: truncated,
      notices: notices,
    );
  }

  LoreCharacterHit _characterHit(CharacterSummary person) {
    return LoreCharacterHit(
      personId: person.id,
      name: person.name,
      kind: person.kind,
      appellation: person.appellation,
      aliases: person.aliases.take(6).toList(growable: false),
      faction: person.faction,
      profession: person.profession,
      rarity: person.rarity,
      forms: [
        for (final form in person.forms)
          <String, Object?>{'id': form.id, 'name': form.name},
      ],
      storyCount: person.storyCount,
      lineCount: person.lineCount,
    );
  }

  List<IndexedStoryMeta> _matchStories(
    StorySearchEngine engine,
    LoreSearchRequest request,
  ) {
    Iterable<IndexedStoryMeta> stories = engine.meta.stories;
    final groupType = (request.groupType ?? '').trim();
    if (groupType.isNotEmpty) {
      stories = stories.where((story) => story.groupType == groupType);
    }
    final chapter = normalizeForSearch(request.chapter ?? '').trim();
    if (chapter.isNotEmpty) {
      stories = stories.where(
        (story) => normalizeForSearch(story.chapter).contains(chapter),
      );
    }
    final personId = (request.personId ?? '').trim();
    if (personId.isNotEmpty) {
      final ids = engine.meta.personStories[personId]?.toSet() ?? const <int>{};
      stories = stories.where((story) => ids.contains(story.storyId));
    }
    final query = normalizeForSearch(request.query).trim();
    if (query.isNotEmpty) {
      stories = stories.where((story) {
        return normalizeForSearch(story.chapter).contains(query) ||
            normalizeForSearch(story.code).contains(query) ||
            normalizeForSearch(story.name).contains(query) ||
            normalizeForSearch(story.tag).contains(query) ||
            normalizeForSearch(story.displayTitle).contains(query);
      });
    }
    return stories.toList(growable: false);
  }

  LoreStoryHit _storyHit(IndexedStoryMeta story) {
    return LoreStoryHit(
      storyPath: story.path,
      chapter: story.chapter,
      code: story.code,
      name: story.name,
      tag: story.tag,
      groupType: story.groupType,
      lineCount: story.lineCount,
    );
  }

  Set<StoryLineType> _parseLineTypes(List<String> rawTypes) {
    final result = <StoryLineType>{};
    for (final raw in rawTypes) {
      final value = raw.trim().toLowerCase();
      final type = switch (value) {
        'dialogue' => StoryLineType.dialogue,
        'narration' => StoryLineType.narration,
        'decision' => StoryLineType.decision,
        'subtitle' => StoryLineType.subtitle,
        'sticker' => StoryLineType.sticker,
        _ => null,
      };
      if (type == null) {
        throw LoreProviderException(
          'INVALID_OPERATION',
          'lineTypes 仅支持 dialogue / narration / decision / subtitle / sticker：$raw',
        );
      }
      result.add(type);
    }
    return result;
  }

  LoreDialogueStoryGroup _dialogueGroup(
    StorySearchEngine engine,
    StorySearchGroup group,
  ) {
    return LoreDialogueStoryGroup(
      storyPath: group.story.path,
      chapter: group.story.chapter,
      title: group.story.displayTitle,
      totalHitsInStory: group.totalHitsInStory,
      hits: [
        for (final hit in group.hits)
          LoreDialogueHitItem(
            lineIndex: hit.lineIndex,
            commandIndex: hit.line.commandIndex,
            line: hit.line.line,
            type: hit.line.type.name,
            speaker: hit.rawSpeaker,
            personId: hit.personId,
            text: _truncate(hit.line.text, 240),
            contextBefore: [
              for (final line in hit.contextBefore)
                _formatContextLine(engine, line),
            ],
            contextAfter: [
              for (final line in hit.contextAfter)
                _formatContextLine(engine, line),
            ],
          ),
      ],
    );
  }

  String _formatContextLine(StorySearchEngine engine, IndexedLine line) {
    final speaker = engine.speakerNameOf(line.speakerId);
    final formatted = speaker.isEmpty ? line.text : '$speaker：${line.text}';
    return _truncate(formatted, 180);
  }

  String _truncate(String text, int maxChars) {
    if (text.length <= maxChars) return text;
    return '${text.substring(0, maxChars)}…';
  }

  // ---- 剧情读取 ----

  @override
  Future<LoreStoryReadResult> readStory(
    LoreStoryReadRequest request, {
    LoreCancelToken? cancelToken,
  }) async {
    _throwIfCancelled(cancelToken, '剧情读取已取消。');
    final engine = await _loadEngine();
    final meta = _storyMetaByPath[request.storyPath];
    if (meta == null) {
      throw LoreProviderException(
        'STORY_NOT_FOUND',
        '未在随包剧情目录中找到：${request.storyPath}',
      );
    }
    final block = await engine.loadStory(meta.storyId);
    if (block == null) {
      throw LoreProviderException(
        'STORY_NOT_FOUND',
        '未在随包剧情目录中找到：${request.storyPath}',
      );
    }
    _throwIfCancelled(cancelToken, '剧情读取已取消。');
    if (request.view == LoreStoryReadView.text) {
      return _readText(engine, meta, block, request);
    }
    return _readRaw(engine, meta, block, request, cancelToken);
  }

  LoreStoryReadResult _readText(
    StorySearchEngine engine,
    IndexedStoryMeta meta,
    IndexedStoryBlock block,
    LoreStoryReadRequest request,
  ) {
    final window = _textSlice(
      engine,
      block.lines,
      anchorLineIndex: request.anchorLineIndex,
      startIndex: request.startIndex,
      before: request.before,
      after: request.after,
      limit: request.limit,
    );
    return LoreStoryReadResult(
      storyPath: meta.path,
      chapter: meta.chapter,
      title: meta.displayTitle,
      view: LoreStoryReadView.text,
      totalLines: block.lines.length,
      startIndex: window.startIndex,
      lines: window.lines,
      nextStartIndex: window.nextStartIndex,
      truncated: window.truncated,
    );
  }

  _TextSlice _textSlice(
    StorySearchEngine engine,
    List<IndexedLine> blockLines, {
    int? anchorLineIndex,
    required int startIndex,
    required int before,
    required int after,
    required int limit,
  }) {
    final total = blockLines.length;
    final effectiveLimit = math.max(0, limit);
    int start;
    int end;
    if (anchorLineIndex != null) {
      final anchor = total == 0
          ? 0
          : anchorLineIndex.clamp(0, total - 1).toInt();
      start = math.max(0, anchor - math.max(0, before));
      final desiredEnd = math.min<int>(total, anchor + math.max<int>(0, after) + 1);
      end = effectiveLimit == 0
          ? start
          : math.min<int>(
              desiredEnd,
              math.max<int>(anchor + 1, start + effectiveLimit),
            );
    } else {
      start = startIndex.clamp(0, total).toInt();
      end = math.min(total, start + effectiveLimit);
    }
    final lines = <LoreStoryTextLine>[
      for (var i = start; i < end; i++) _mapTextLine(engine, blockLines[i], i),
    ];
    final next = end < total ? end : null;
    return _TextSlice(
      lines: lines,
      startIndex: start,
      nextStartIndex: next,
      truncated: next != null,
    );
  }

  LoreStoryTextLine _mapTextLine(
    StorySearchEngine engine,
    IndexedLine line,
    int index,
  ) {
    final speaker =
        line.speakerId >= 0 && line.speakerId < engine.meta.speakers.length
        ? engine.meta.speakers[line.speakerId]
        : null;
    return LoreStoryTextLine(
      lineIndex: index,
      commandIndex: line.commandIndex,
      line: line.line,
      type: line.type.name,
      speaker: speaker?.rawName ?? '',
      personId: speaker?.personId,
      text: line.text,
    );
  }

  Future<LoreStoryReadResult> _readRaw(
    StorySearchEngine engine,
    IndexedStoryMeta meta,
    IndexedStoryBlock block,
    LoreStoryReadRequest request,
    LoreCancelToken? cancelToken,
  ) async {
    _throwIfCancelled(cancelToken, '原始脚本读取已取消。');
    var fromMemory = false;
    LoadedRawScript? loaded = _rawCache.remove(meta.path);
    if (loaded != null) {
      _rawCache[meta.path] = loaded;
      fromMemory = true;
    } else {
      final entry = StoryEntry(
        meta.displayTitle,
        meta.path,
        code: meta.code,
        name: meta.name,
        tag: meta.tag,
      );
      final control = CacheControl();
      void onCancel() => control.cancel();
      cancelToken?.addListener(onCancel);
      try {
        loaded = await storyRepository.loadRawScriptTransient(
          entry,
          control: control,
          timeout: rawDownloadTimeout,
        );
      } on CacheCancelled {
        throw const LoreProviderException('CANCELLED', '原始脚本读取已取消。');
      } catch (error) {
        if (cancelToken?.isCancelled ?? false) {
          throw const LoreProviderException('CANCELLED', '原始脚本读取已取消。');
        }
        return _rawFallback(engine, meta, block, request, error);
      } finally {
        cancelToken?.removeListener(onCancel);
      }
      _rawCache[meta.path] = loaded;
      while (_rawCache.length > math.max(0, maxCachedRawScripts)) {
        _rawCache.remove(_rawCache.keys.first);
      }
    }
    if (cancelToken?.isCancelled ?? false) {
      throw const LoreProviderException('CANCELLED', '原始脚本读取已取消。');
    }
    return _rawSuccess(
      engine,
      meta,
      block,
      request,
      loaded,
      fromMemory: fromMemory,
    );
  }

  LoreStoryReadResult _rawFallback(
    StorySearchEngine engine,
    IndexedStoryMeta meta,
    IndexedStoryBlock block,
    LoreStoryReadRequest request,
    Object error,
  ) {
    int? fallbackAnchor = request.anchorLineIndex;
    if (fallbackAnchor == null &&
        request.anchorCommandIndex != null &&
        block.lines.isNotEmpty) {
      final targetCmd = request.anchorCommandIndex!;
      final index = block.lines.indexWhere(
        (line) => line.commandIndex >= targetCmd,
      );
      fallbackAnchor = index >= 0 ? index : block.lines.length - 1;
    }
    final window = _textSlice(
      engine,
      block.lines,
      anchorLineIndex: fallbackAnchor,
      startIndex: request.startIndex,
      before: request.before,
      after: request.after,
      limit: request.limit,
    );
    return LoreStoryReadResult(
      storyPath: meta.path,
      chapter: meta.chapter,
      title: meta.displayTitle,
      view: LoreStoryReadView.raw,
      totalLines: block.lines.length,
      startIndex: window.startIndex,
      lines: window.lines,
      nextStartIndex: window.nextStartIndex,
      rawAvailable: false,
      rawError: _describeRawError(error),
      fallbackView: LoreStoryReadView.text,
      truncated: window.truncated,
      notices: const <String>['原始脚本暂时不可用，已回退为随包索引文本。'],
    );
  }

  String _describeRawError(Object error) {
    if (error is TimeoutException) return '原始脚本读取超时。';
    if (error is FormatException) return '原始脚本格式无法解析。';
    if (error is http.ClientException) return '网络请求失败，无法读取原始脚本。';
    return '原始脚本暂时不可用。';
  }

  LoreStoryReadResult _rawSuccess(
    StorySearchEngine engine,
    IndexedStoryMeta meta,
    IndexedStoryBlock block,
    LoreStoryReadRequest request,
    LoadedRawScript loaded, {
    bool fromMemory = false,
  }) {
    final document = loaded.document;
    final commands = document.script.commands;
    final notices = <String>[];
    final hasAnchor =
        request.anchorCommandIndex != null || request.anchorLineIndex != null;

    IndexedLine? indexedLine;
    if (request.anchorCommandIndex != null) {
      for (final line in block.lines) {
        if (line.commandIndex == request.anchorCommandIndex) {
          indexedLine = line;
          break;
        }
      }
    }
    if (indexedLine == null && request.anchorLineIndex != null) {
      final index = request.anchorLineIndex!;
      if (index >= 0 && index < block.lines.length) {
        indexedLine = block.lines[index];
      }
    }

    LoreRawAnchorStatus? anchorStatus;
    var windowStart = 0;
    var windowEnd = 0;
    if (hasAnchor) {
      final baseCommand =
          request.anchorCommandIndex ?? indexedLine?.commandIndex ?? 0;
      final hashMatches = document.sourceHash == meta.scriptHash;
      if (hashMatches && baseCommand >= 0 && baseCommand < commands.length) {
        anchorStatus = LoreRawAnchorStatus.exact;
        final anchor = baseCommand;
        windowStart = math.max<int>(0, anchor - math.max<int>(0, request.before));
        windowEnd = math.min<int>(
          commands.length,
          anchor + math.max<int>(0, request.after) + 1,
        );
      } else if (indexedLine != null) {
        final rawSpeaker = engine.speakerNameOf(indexedLine.speakerId);
        final target = StoryLineReplayTarget(
          storyPath: meta.path,
          storyTitle: meta.displayTitle,
          scriptHash: meta.scriptHash,
          commandIndex: baseCommand,
          line: indexedLine.line,
          type: indexedLine.type,
          rawSpeaker: rawSpeaker,
          text: indexedLine.text,
        );
        final location = locateStoryLineReplay(document, target);
        int anchor;
        if (location.commandIndex != null) {
          anchor = location.commandIndex!;
          anchorStatus = LoreRawAnchorStatus.relocated;
        } else {
          anchor = commands.isEmpty
              ? 0
              : baseCommand.clamp(0, commands.length - 1).toInt();
          anchorStatus = LoreRawAnchorStatus.approximate;
          notices.add('脚本已变化或目标台词无法唯一定位，已按近似指令下标读取。');
        }
        windowStart = math.max<int>(0, anchor - math.max<int>(0, request.before));
        windowEnd = math.min<int>(
          commands.length,
          anchor + math.max<int>(0, request.after) + 1,
        );
      } else {
        final anchor = commands.isEmpty
            ? 0
            : baseCommand.clamp(0, commands.length - 1).toInt();
        anchorStatus = LoreRawAnchorStatus.approximate;
        windowStart = math.max<int>(0, anchor - math.max<int>(0, request.before));
        windowEnd = math.min<int>(
          commands.length,
          anchor + math.max<int>(0, request.after) + 1,
        );
        notices.add('缺少对应索引行，已按近似指令下标读取。');
      }
    } else {
      windowStart = request.startCommandIndex.clamp(0, commands.length).toInt();
      windowEnd = math.min(
        commands.length,
        windowStart + math.max(0, request.limit).toInt(),
      );
    }

    final rawLines = <String>[
      for (var i = windowStart; i < windowEnd; i++)
        '[$i|L${commands[i].line}] ${commands[i].raw}',
    ];
    final unsupported = <String>{};
    final legacy = <String>{};
    for (var i = windowStart; i < windowEnd; i++) {
      final tag = commands[i].tag;
      if (CommandCatalog.instance.command(tag) == null) {
        unsupported.add(tag);
      }
      if (tag == 'character') legacy.add(tag);
    }
    final unsupportedTags = unsupported.toList()..sort();
    final legacyTags = legacy.toList()..sort();
    if (unsupportedTags.isNotEmpty || legacyTags.isNotEmpty) {
      final parts = <String>[
        if (unsupportedTags.isNotEmpty) '目录未收录指令 ${unsupportedTags.join('、')}',
        if (legacyTags.isNotEmpty) '旧版指令 ${legacyTags.join('、')}',
      ];
      notices.add(
        '窗口内包含${parts.join('；')}，原始脚本仅供演出参考，写入时请按 command_catalog 规范转写。',
      );
    }

    final nextCommandIndex = windowEnd < commands.length ? windowEnd : null;
    return LoreStoryReadResult(
      storyPath: meta.path,
      chapter: meta.chapter,
      title: meta.displayTitle,
      view: LoreStoryReadView.raw,
      totalLines: block.lines.length,
      startIndex: 0,
      rawAvailable: true,
      rawSource: fromMemory
          ? LoreRawScriptSource.memory
          : _mapRawSource(loaded.source),
      anchorStatus: anchorStatus,
      totalCommands: commands.length,
      startCommandIndex: windowStart,
      endCommandIndex: windowEnd > windowStart ? windowEnd - 1 : windowStart,
      stageBeforeWindow: _stageBeforeWindow(commands, windowStart),
      rawLines: rawLines,
      unsupportedTagsInWindow: unsupportedTags,
      legacyTagsInWindow: legacyTags,
      nextCommandIndex: nextCommandIndex,
      truncated: nextCommandIndex != null,
      notices: notices,
    );
  }

  LoreRawScriptSource _mapRawSource(RawScriptSource source) {
    return switch (source) {
      RawScriptSource.storyCache => LoreRawScriptSource.storyCache,
      RawScriptSource.sharedCache => LoreRawScriptSource.sharedCache,
      RawScriptSource.downloaded => LoreRawScriptSource.downloaded,
    };
  }

  Map<String, Object?>? _stageBeforeWindow(
    List<StoryCommand> commands,
    int windowStart,
  ) {
    String? background;
    String? image;
    String? music;
    final characters = <String, Map<String, Object?>>{};
    Map<String, Object?>? blocker;
    Map<String, Object?>? cameraEffect;

    for (var i = 0; i < windowStart && i < commands.length; i++) {
      final command = commands[i];
      switch (command.tag) {
        case 'background':
          final value = command.value('image').trim();
          background = value.isEmpty ? null : value;
          break;
        case 'image':
          final value = command.value('image').trim();
          image = value.isEmpty ? null : value;
          break;
        case 'playmusic':
          final key = command.value('key').trim();
          if (key.isNotEmpty) music = key;
          break;
        case 'stopmusic':
          music = null;
          break;
        case 'charslot':
          final rawSlot = command.value('slot').trim();
          if (rawSlot.isEmpty) {
            characters.clear();
            break;
          }
          final slot = _slotName(rawSlot);
          if (slot.isEmpty) break;
          final focusSlots = _focusSlots(command.value('focus', 'all'));
          for (final entry in characters.values) {
            entry['focus'] = focusSlots.contains(entry['_slot']);
          }
          final name = command.value('name');
          if (name == 'char_empty') {
            characters.remove(slot);
          } else if (name.isNotEmpty) {
            characters[slot] = <String, Object?>{
              'name': name,
              'focus': focusSlots.contains(slot),
              '_slot': slot,
            };
          } else {
            final existing = characters[slot];
            if (existing != null) {
              existing['focus'] = focusSlots.contains(slot);
            }
          }
          break;
        case 'character':
          final first = command.value('name');
          final second = command.value('name2');
          if (first.isEmpty && second.isEmpty) {
            characters.clear();
            break;
          }
          final focus = command.number('focus').toInt();
          if (second.isEmpty) {
            characters.removeWhere((slot, _) => slot != 'm');
            if (first.isNotEmpty) {
              characters['m'] = <String, Object?>{
                'name': first,
                'focus': focus <= 1,
                '_slot': 'm',
              };
            }
          } else {
            characters.remove('m');
            characters.removeWhere((slot, _) => slot == 'l' || slot == 'r');
            if (first.isNotEmpty) {
              characters['l'] = <String, Object?>{
                'name': first,
                'focus': focus <= 1,
                '_slot': 'l',
              };
            }
            characters['r'] = <String, Object?>{
              'name': second,
              'focus': focus == 0 || focus == 2,
              '_slot': 'r',
            };
          }
          break;
        case 'blocker':
          final alpha = command.args.containsKey('a')
              ? (double.tryParse(command.value('a')) ?? 1).clamp(0.0, 1.0)
              : 1.0;
          if (alpha > 0) {
            final r = _colorPart(command, 'r', 0);
            final g = _colorPart(command, 'g', 0);
            final b = _colorPart(command, 'b', 0);
            blocker = <String, Object?>{
              'alpha': alpha,
              'color': '#${_hexByte(r)}${_hexByte(g)}${_hexByte(b)}',
            };
          } else {
            blocker = null;
          }
          break;
        case 'cameraeffect':
          final effect = command.value('effect').trim();
          final keep = command.flag('keep');
          if (effect == 'Grayscale') {
            final amount = command.number('amount', 1);
            cameraEffect = keep && amount > 0
                ? <String, Object?>{'effect': 'Grayscale', 'amount': amount}
                : null;
          } else if (effect == 'Colorinverse') {
            cameraEffect = keep
                ? <String, Object?>{'effect': 'Colorinverse'}
                : null;
          }
          break;
      }
    }

    final stage = <String, Object?>{};
    if (background != null) stage['background'] = background;
    if (image != null) stage['image'] = image;
    if (music != null) stage['music'] = music;
    if (characters.isNotEmpty) {
      stage['characters'] = {
        for (final entry in characters.entries)
          entry.key: <String, Object?>{
            'name': entry.value['name'],
            'focus': entry.value['focus'],
          },
      };
    }
    if (blocker != null) stage['blocker'] = blocker;
    if (cameraEffect != null) stage['cameraEffect'] = cameraEffect;
    return stage.isEmpty ? null : stage;
  }

  double _colorPart(StoryCommand command, String key, double fallback) {
    final raw = command.args[key];
    if (raw == null) return fallback;
    return (double.tryParse(raw) ?? fallback).clamp(0.0, 1.0).toDouble();
  }

  String _hexByte(double value) {
    return (value * 255)
        .round()
        .clamp(0, 255)
        .toRadixString(16)
        .padLeft(2, '0');
  }

  String _slotName(String value) => switch (value.trim().toLowerCase()) {
    'left' || 'l' || 'char_left' => 'l',
    'right' || 'r' || 'char_right' => 'r',
    'm' || 'middle' || 'center' || 'c' || 'char_middle' => 'm',
    _ => '',
  };

  Set<String> _focusSlots(String value) {
    final raw = value.trim().toLowerCase();
    if (raw.isEmpty || raw == 'all') return {'l', 'm', 'r'};
    return raw
        .split(',')
        .map(_slotName)
        .where((slot) => slot.isNotEmpty)
        .toSet();
  }

  // ---- 人物档案读取 ----

  @override
  Future<LoreCharacterReadResult> readCharacter(
    LoreCharacterReadRequest request, {
    LoreCancelToken? cancelToken,
  }) async {
    _throwIfCancelled(cancelToken, '人物档案读取已取消。');
    final index = await _loadCharacterIndex();
    _throwIfCancelled(cancelToken, '人物档案读取已取消。');
    final matches = index.people
        .where((item) => item.id == request.personId)
        .toList(growable: false);
    final person = matches.isEmpty ? null : matches.first;
    if (person == null) {
      throw LoreProviderException(
        'CHARACTER_NOT_FOUND',
        '未找到人物档案：${request.personId}',
      );
    }
    final detail = await characterRepository.loadDetail(person);
    _throwIfCancelled(cancelToken, '人物档案读取已取消。');

    final section = request.section;
    final formFilter = request.formId?.trim() ?? '';
    final profile = <LoreCharacterProfileEntry>[];
    if (section == LoreCharacterSection.all ||
        section == LoreCharacterSection.profile) {
      for (final entry in detail.profile) {
        if (formFilter.isNotEmpty && !entry.appliesTo(formFilter)) continue;
        profile.add(
          LoreCharacterProfileEntry(
            title: entry.title,
            text: entry.text,
            formId: entry.formId.isEmpty ? null : entry.formId,
            formIds: List<String>.of(entry.formIds),
          ),
        );
      }
    }

    final appearances = <LoreCharacterAppearanceItem>[];
    final modules = <Map<String, Object?>>[];
    final voiceLangs = <Map<String, Object?>>[];
    final voices = <Map<String, Object?>>[];
    final skins = <Map<String, Object?>>[];
    int? nextCursor;
    var truncated = false;
    final cursor = math.max(0, request.cursor);
    final limit = math.max(0, request.limit);

    if (section == LoreCharacterSection.all ||
        section == LoreCharacterSection.appearances) {
      final total = detail.appearances.length;
      final start = math.min(cursor, total);
      final end = math.min(total, start + limit);
      for (var i = start; i < end; i++) {
        final item = detail.appearances[i];
        final story = index.stories[item.story];
        appearances.add(
          LoreCharacterAppearanceItem(
            storyPath: item.story,
            chapter: story?.chapter ?? '',
            title: story?.title ?? item.story,
            lineCount: item.lineCount,
            snippets: [
              for (final snippet in item.snippets)
                <String, Object?>{
                  'commandIndex': snippet.commandIndex,
                  'line': snippet.line,
                  'speaker': snippet.speaker,
                  'text': snippet.text,
                },
            ],
          ),
        );
      }
      if (end < total) {
        nextCursor = end;
        truncated = true;
      }
    }

    if (section == LoreCharacterSection.modules) {
      final filtered = detail.modules
          .where((m) => formFilter.isEmpty || m.appliesTo(formFilter))
          .toList();
      final start = math.min(cursor, filtered.length);
      final end = math.min(filtered.length, start + limit);
      for (var i = start; i < end; i++) {
        final m = filtered[i];
        modules.add(<String, Object?>{
          'id': m.id,
          'formId': m.formId,
          'name': m.name,
          'type': m.type,
          if (m.code.isNotEmpty) 'code': m.code,
          if (m.unlock.isNotEmpty) 'unlock': m.unlock,
          if (m.missions.isNotEmpty) 'missions': List<String>.of(m.missions),
          'desc': m.desc,
        });
      }
      if (end < filtered.length) {
        nextCursor = end;
        truncated = true;
      }
    }

    if (section == LoreCharacterSection.voices) {
      final targetForm = formFilter.isNotEmpty
          ? formFilter
          : (person.forms.firstOrNull?.id ?? '');
      for (final lang in detail.langsForForm(targetForm)) {
        voiceLangs.add(<String, Object?>{
          'lang': lang.lang,
          'label': lang.displayLabel,
          if (lang.cv.isNotEmpty) 'cv': List<String>.of(lang.cv),
        });
      }
      final filtered = detail.voices
          .where((v) => formFilter.isEmpty || v.appliesTo(formFilter))
          .toList();
      final start = math.min(cursor, filtered.length);
      final end = math.min(filtered.length, start + limit);
      for (var i = start; i < end; i++) {
        final v = filtered[i];
        voices.add(<String, Object?>{
          'id': v.id,
          'formId': v.formId,
          'title': v.title,
          'category': v.category,
          if (v.unlock.isNotEmpty) 'unlock': v.unlock,
          'text': v.text,
        });
      }
      if (end < filtered.length) {
        nextCursor = end;
        truncated = true;
      }
    }

    if (section == LoreCharacterSection.skins) {
      final filtered = detail.artwork
          .where(
            (a) =>
                a.isSkin &&
                (formFilter.isEmpty ||
                    a.formId.isEmpty ||
                    a.formId == formFilter),
          )
          .toList();
      final start = math.min(cursor, filtered.length);
      final end = math.min(filtered.length, start + limit);
      for (var i = start; i < end; i++) {
        final s = filtered[i];
        skins.add(<String, Object?>{
          'skinId': s.skinId,
          'formId': s.formId,
          'title': s.title,
          if (s.brand.isNotEmpty) 'brand': s.brand,
          if (s.drawer.isNotEmpty) 'drawer': s.drawer,
          if (s.obtain.isNotEmpty) 'obtain': s.obtain,
          if (s.description.isNotEmpty) 'description': s.description,
          if (s.dialog.isNotEmpty) 'dialog': s.dialog,
          if (s.usage.isNotEmpty) 'usage': s.usage,
        });
      }
      if (end < filtered.length) {
        nextCursor = end;
        truncated = true;
      }
    }

    final skinTotal = detail.artwork.where((a) => a.isSkin).length;
    final extraCounts = <String, int>{
      if (detail.modules.isNotEmpty) 'modules': detail.modules.length,
      if (detail.voices.isNotEmpty) 'voices': detail.voices.length,
      if (skinTotal > 0) 'skins': skinTotal,
    };

    return LoreCharacterReadResult(
      personId: person.id,
      name: person.name,
      kind: person.kind,
      appellation: person.appellation,
      aliases: List<String>.of(person.aliases),
      faction: person.faction,
      profession: person.profession,
      rarity: person.rarity,
      forms: [
        for (final form in person.forms)
          <String, Object?>{'id': form.id, 'name': form.name},
      ],
      storyCount: person.storyCount,
      lineCount: person.lineCount,
      profile: profile,
      appearances: appearances,
      modules: modules,
      voiceLangs: voiceLangs,
      voices: voices,
      skins: skins,
      extraCounts: extraCounts.isEmpty ? null : extraCounts,
      nextCursor: nextCursor,
      truncated: truncated,
    );
  }

  // ---- 集成战略档案读取 ----

  @override
  Future<LoreRoguelikeReadResult> readRoguelike(
    LoreRoguelikeReadRequest request, {
    LoreCancelToken? cancelToken,
  }) async {
    _throwIfCancelled(cancelToken, '集成战略档案读取已取消。');
    RoguelikeIndex index;
    try {
      index = await roguelikeRepository.loadIndex();
    } catch (error) {
      throw LoreProviderException(
        'LORE_INDEX_UNAVAILABLE',
        '集成战略档案索引不可用：$error',
      );
    }
    _throwIfCancelled(cancelToken, '集成战略档案读取已取消。');

    final topicId = request.topicId?.trim() ?? '';
    if (topicId.isEmpty) {
      return LoreRoguelikeReadResult(
        section: LoreRoguelikeSection.summary,
        topics: [
          for (final t in index.topics)
            <String, Object?>{
              'topicId': t.id,
              'name': t.name,
              if (t.lineText.isNotEmpty) 'lineText': t.lineText,
              'relicCount': t.relicCount,
              'squadCount': t.squadCount,
              'endingCount': t.endingCount,
            },
        ],
      );
    }

    final summary = index.topics.where((t) => t.id == topicId).firstOrNull;
    if (summary == null) {
      throw LoreProviderException(
        'ROGUELIKE_NOT_FOUND',
        '未找到集成战略主题：$topicId',
      );
    }
    final detail = await roguelikeRepository.loadTopic(topicId);
    _throwIfCancelled(cancelToken, '集成战略档案读取已取消。');

    if (request.section == LoreRoguelikeSection.summary) {
      return LoreRoguelikeReadResult(
        topicId: detail.id,
        topicName: detail.name,
        lineText: detail.lineText,
        section: LoreRoguelikeSection.summary,
        topics: [
          <String, Object?>{
            'topicId': detail.id,
            'name': detail.name,
            'relicCount': detail.relics.length,
            'squadCount': detail.squads.length,
            'endingCount': detail.endings.length,
          },
        ],
      );
    }

    final entryFilter = request.entryId?.trim() ?? '';
    final cursor = math.max(0, request.cursor);
    final limit = math.max(0, request.limit);
    final allItems = <Map<String, Object?>>[];

    switch (request.section) {
      case LoreRoguelikeSection.relics:
        for (final r in detail.relics) {
          if (entryFilter.isNotEmpty && r.id != entryFilter) continue;
          allItems.add(<String, Object?>{
            'id': r.id,
            if (r.orderId.isNotEmpty) 'orderId': r.orderId,
            'name': r.name,
            if (r.rarity.isNotEmpty) 'rarity': r.rarity,
            if (r.description.isNotEmpty) 'description': r.description,
            if (r.usage.isNotEmpty) 'usage': r.usage,
          });
        }
      case LoreRoguelikeSection.squads:
        for (final s in detail.squads) {
          if (entryFilter.isNotEmpty && s.id != entryFilter) continue;
          allItems.add(<String, Object?>{
            'id': s.id,
            'name': s.name,
            if (s.dateLabel.isNotEmpty) 'date': s.dateLabel,
            if (s.description.isNotEmpty) 'description': s.description,
            if (s.members.isNotEmpty)
              'members': [
                for (final m in s.members)
                  <String, Object?>{
                    'name': m.name,
                    if (m.personId.isNotEmpty) 'personId': m.personId,
                  },
              ],
            if (s.chats.isNotEmpty)
              'chats': [
                for (final c in s.chats)
                  <String, Object?>{
                    'floor': c.floor,
                    if (c.desc.isNotEmpty) 'desc': c.desc,
                    if (c.lines.isNotEmpty)
                      'lines': [
                        for (final l in c.lines)
                          l.speaker.isEmpty ? l.text : '${l.speaker}：${l.text}',
                      ],
                  },
              ],
          });
        }
      case LoreRoguelikeSection.endings:
        for (final e in detail.endings) {
          if (entryFilter.isNotEmpty && e.id != entryFilter) continue;
          allItems.add(<String, Object?>{
            'id': e.id,
            'name': e.name,
            if (e.description.isNotEmpty) 'description': e.description,
            if (e.changeDesc.isNotEmpty) 'changeDesc': e.changeDesc,
            if (e.entries.isNotEmpty)
              'entries': [
                for (final entry in e.entries)
                  <String, Object?>{'title': entry.title, 'text': entry.text},
              ],
          });
        }
      case LoreRoguelikeSection.summary:
        break;
    }

    final start = math.min(cursor, allItems.length);
    final end = math.min(allItems.length, start + limit);
    return LoreRoguelikeReadResult(
      topicId: detail.id,
      topicName: detail.name,
      lineText: detail.lineText,
      section: request.section,
      items: allItems.sublist(start, end),
      nextCursor: end < allItems.length ? end : null,
      truncated: end < allItems.length,
    );
  }
}

class _TextSlice {
  const _TextSlice({
    required this.lines,
    required this.startIndex,
    required this.nextStartIndex,
    required this.truncated,
  });

  final List<LoreStoryTextLine> lines;
  final int startIndex;
  final int? nextStartIndex;
  final bool truncated;
}

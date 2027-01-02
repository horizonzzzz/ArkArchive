import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/comic/terra_models.dart';
import 'package:arknights_story_player/app/comic/terra_repository.dart';
import 'package:arknights_story_player/app/lore_extra/lore_extra_format.dart';
import 'package:arknights_story_player/app/lore_extra/lore_extra_search.dart';
import 'package:arknights_story_player/app/lore_extra/roguelike_archive_data.dart';
import 'package:arknights_story_player/app/music/msr_models.dart';
import 'package:arknights_story_player/app/music/msr_repository.dart';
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
    this.msrRepository,
    this.terraComicRepository,
    this.maxCachedRawScripts = 8,
    this.rawDownloadTimeout = const Duration(seconds: 15),
  }) : roguelikeRepository = roguelikeRepository ?? RoguelikeRepository();

  final Future<StorySearchEngine> Function() storyEngineLoader;
  final CharacterRepository characterRepository;
  final StoryRepository storyRepository;
  final Future<LoreExtraSearchEngine?> Function()? extraSearchEngineLoader;
  final RoguelikeRepository roguelikeRepository;
  final MsrRepository? msrRepository;
  final TerraComicRepository? terraComicRepository;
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
    final formId = request.formId?.trim() ?? '';
    final hasStorySpecificFilters =
        (request.chapter?.trim().isNotEmpty ?? false) ||
        (request.groupType?.trim().isNotEmpty ?? false) ||
        (request.speaker?.trim().isNotEmpty ?? false) ||
        request.lineTypes.isNotEmpty;
    final normalizedSourceTypes = <String>{
      for (final raw in request.sourceTypes)
        if (raw.trim().isNotEmpty) raw.trim().toLowerCase(),
    };
    const formSupportedSources = <String>{'module', 'voice', 'skin'};
    if (formId.isNotEmpty) {
      if (scope == LoreSearchScope.dialogue || scope == LoreSearchScope.story) {
        throw LoreProviderException(
          'INVALID_OPERATION',
          'formId 仅适用于干员扩展档案（module / voice / skin）或 scope="character"，不能与 scope="${scope.name}" 同用。',
        );
      }
      if (hasStorySpecificFilters) {
        throw const LoreProviderException(
          'INVALID_OPERATION',
          'formId 不能与 chapter / groupType / speaker / lineTypes 剧情过滤条件同用。',
        );
      }
      if (normalizedSourceTypes.isNotEmpty) {
        final unsupported =
            normalizedSourceTypes
                .where((s) => !formSupportedSources.contains(s))
                .toList()
              ..sort();
        if (unsupported.isNotEmpty) {
          throw LoreProviderException(
            'INVALID_OPERATION',
            'formId 仅支持配合 module / voice / skin 使用，不支持与 ${unsupported.join(" / ")} 同用。',
          );
        }
      }
    }

    final requestedExtraTypes = <LoreExtraSourceType>{};
    var includeStory = normalizedSourceTypes.isEmpty && formId.isEmpty;
    var explicitMusic = false;
    var explicitComic = false;
    for (final s in normalizedSourceTypes) {
      if (s == 'story') {
        includeStory = true;
      } else if (s == 'music') {
        explicitMusic = true;
      } else if (s == 'comic') {
        explicitComic = true;
      } else {
        final parsed = LoreExtraSourceType.tryParse(s);
        if (parsed == null) {
          throw LoreProviderException(
            'INVALID_OPERATION',
            'sourceTypes 仅支持 story / module / voice / skin / roguelike / music / comic：$s',
          );
        }
        requestedExtraTypes.add(parsed);
      }
    }
    if (formId.isNotEmpty &&
        normalizedSourceTypes.isEmpty &&
        scope == LoreSearchScope.all) {
      requestedExtraTypes.addAll(const [
        LoreExtraSourceType.module,
        LoreExtraSourceType.voice,
        LoreExtraSourceType.skin,
      ]);
    }

    final needsEngine = scope != LoreSearchScope.character && includeStory;
    final needsCharacter =
        (normalizedSourceTypes.isEmpty &&
            !hasStorySpecificFilters &&
            formId.isEmpty &&
            (scope == LoreSearchScope.all ||
                scope == LoreSearchScope.character)) ||
        scope == LoreSearchScope.character;

    final engine = needsEngine ? await _loadEngine() : await _tryLoadEngine();
    final charIndex = needsCharacter
        ? await _loadCharacterIndex()
        : await _tryLoadCharacterIndex();
    final shouldSearchExtra =
        requestedExtraTypes.isNotEmpty ||
        (normalizedSourceTypes.isEmpty &&
            scope == LoreSearchScope.all &&
            !hasStorySpecificFilters);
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
    final searchedSources = <String>[];
    final skippedSources = <String>[];
    void markSearched(String source) {
      if (!searchedSources.contains(source)) searchedSources.add(source);
    }

    void markSkipped(String source) {
      if (!skippedSources.contains(source) &&
          !searchedSources.contains(source)) {
        skippedSources.add(source);
      }
    }

    var usedLocal = false;
    var usedRemote = false;

    final characters = <LoreCharacterHit>[];
    if (needsCharacter) {
      if (charIndex != null) {
        final personId = request.personId?.trim() ?? '';
        final charQuery = request.query.trim().isNotEmpty
            ? request.query
            : (request.speaker?.trim() ?? '');
        final shouldSearchCharacters =
            scope == LoreSearchScope.character ||
            personId.isNotEmpty ||
            formId.isNotEmpty ||
            charQuery.isNotEmpty;
        if (shouldSearchCharacters) {
          markSearched('character');
          usedLocal = true;
          var matched = personId.isNotEmpty
              ? charIndex.people
                    .where((person) => person.id == personId)
                    .toList()
              : charIndex.search(query: charQuery);
          if (formId.isNotEmpty) {
            matched = matched
                .where(
                  (person) => person.forms.any((form) => form.id == formId),
                )
                .toList();
          }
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
      markSearched('story');
      usedLocal = true;
      final matched = _matchStories(engine, request);
      final limit = math.max(0, request.limit);
      if (matched.length > limit) truncated = true;
      stories.addAll(matched.take(limit).map(_storyHit));
    }

    final dialogues = <LoreDialogueStoryGroup>[];
    if (includeStory &&
        (scope == LoreSearchScope.all || scope == LoreSearchScope.dialogue) &&
        engine != null) {
      markSearched('story');
      usedLocal = true;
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
      if (requestedExtraTypes.isNotEmpty && hasStorySpecificFilters) {
        notices.add(
          '扩展档案不支持 chapter/groupType/speaker/lineTypes 剧情过滤条件，已仅按 query/personId/formId 检索扩展来源。',
        );
      }
      final activeExtraTypes = requestedExtraTypes.isNotEmpty
          ? requestedExtraTypes
          : LoreExtraSourceType.values.toSet();
      for (final t in activeExtraTypes) {
        markSearched(t.code);
      }
      usedLocal = true;
      final extraResult = extraEngine.search(
        LoreExtraSearchQuery(
          rawQuery: request.query,
          sourceTypes: requestedExtraTypes,
          personId: request.personId,
          formId: formId.isEmpty ? null : formId,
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
            personIds: hit.doc.effectivePersonIds,
            formId: hit.doc.formId,
            formName: hit.doc.formName,
            topicId: hit.doc.topicId,
            topicName: hit.doc.topicName,
            excerpt: _truncate(hit.excerpt, 240),
            readArgs: _buildExtraReadArgs(hit.doc),
          ),
        );
      }
    } else if (requestedExtraTypes.isNotEmpty && extraEngine == null) {
      for (final t in requestedExtraTypes) {
        markSkipped(t.code);
      }
      notices.add('扩展档案索引未就绪，暂时无法检索模组/语音/时装/集成战略文本。');
    }

    // 塞壬唱片检索：显式指定 sourceTypes=["music"] 时按需拉取目录，默认全局检索仅复用内存已热目录以免阻塞离线查询。
    final defaultAllowsRemote =
        normalizedSourceTypes.isEmpty &&
        scope == LoreSearchScope.all &&
        !hasStorySpecificFilters &&
        formId.isEmpty &&
        request.query.trim().isNotEmpty;
    final shouldSearchMusic =
        explicitMusic ||
        (defaultAllowsRemote && msrRepository?.cachedCatalog != null);
    if (shouldSearchMusic) {
      final repo = msrRepository;
      if (repo == null) {
        if (explicitMusic) {
          markSkipped('music');
          notices.add('塞壬唱片档案未配置，暂时无法检索音乐目录。');
        }
      } else {
        try {
          final catalog = explicitMusic
              ? await repo.loadCatalog()
              : repo.cachedCatalog!;
          _throwIfCancelled(cancelToken, '检索已取消。');
          markSearched('music');
          usedRemote = true;
          final musicHits = _searchMusicCatalog(
            catalog,
            request.query,
            limit: math.max(1, request.limit),
          );
          if (musicHits.truncated) truncated = true;
          extraHits.addAll(musicHits.items);
        } catch (error) {
          if (error is LoreProviderException) rethrow;
          markSkipped('music');
          notices.add('塞壬唱片目录暂时不可用：$error');
        }
      }
    } else if (defaultAllowsRemote && msrRepository != null) {
      markSkipped('music');
    }

    // 泰拉记事社检索：显式指定 sourceTypes=["comic"] 时按需拉取目录，默认全局检索仅复用内存已热目录。
    final shouldSearchComic =
        explicitComic ||
        (defaultAllowsRemote && terraComicRepository?.cachedComics != null);
    if (shouldSearchComic) {
      final repo = terraComicRepository;
      if (repo == null) {
        if (explicitComic) {
          markSkipped('comic');
          notices.add('泰拉记事社档案未配置，暂时无法检索漫画目录。');
        }
      } else {
        try {
          final comics = explicitComic
              ? await repo.loadComics()
              : repo.cachedComics!;
          _throwIfCancelled(cancelToken, '检索已取消。');
          markSearched('comic');
          usedRemote = true;
          final comicHits = _searchComicCatalog(
            comics,
            request.query,
            limit: math.max(1, request.limit),
          );
          if (comicHits.truncated) truncated = true;
          extraHits.addAll(comicHits.items);
        } catch (error) {
          if (error is LoreProviderException) rethrow;
          markSkipped('comic');
          notices.add('泰拉记事社目录暂时不可用：$error');
        }
      }
    } else if (defaultAllowsRemote && terraComicRepository != null) {
      markSkipped('comic');
    }

    final resultSource = (usedLocal && usedRemote)
        ? 'mixed'
        : (usedRemote ? 'remote_cache' : 'local_bundle');

    final totalHits =
        characters.length +
        stories.length +
        dialogues.length +
        extraHits.length;
    if (totalHits == 0 && searchedSources.isNotEmpty) {
      final catalogSources = <String>[
        if (searchedSources.contains('roguelike')) 'roguelike',
        if (searchedSources.contains('music')) 'music',
        if (searchedSources.contains('comic')) 'comic',
      ];
      if (catalogSources.isNotEmpty) {
        notices.add(
          '已检索 ${searchedSources.join(" / ")}，但当前条件未命中（totalHits=0）。'
          '${catalogSources.join(" / ")} 按具体主题、条目、曲名或作品名检索，不匹配泛分类词；'
          '如需浏览完整目录，可直接调用 lore_read(target="${catalogSources.first}") 并省略具体 ID。',
        );
      } else if (notices.isEmpty) {
        notices.add('已检索 ${searchedSources.join(" / ")}，但当前条件未命中（totalHits=0）。');
      }
    }

    return LoreSearchResult(
      scope: scope,
      source: resultSource,
      snapshot: snapshot,
      searchedSources: searchedSources,
      skippedSources: skippedSources,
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
    LoreReadLocator.validateStoryRequest(request);
    final engine = await _loadEngine();
    final storyPath = request.storyPath.trim();
    final meta = _storyMetaByPath[storyPath];
    if (meta == null) {
      throw LoreProviderException(
        LoreErrorCode.storyNotFound,
        '未在随包剧情目录中找到：$storyPath',
      );
    }
    final block = await engine.loadStory(meta.storyId);
    if (block == null) {
      throw LoreProviderException(
        LoreErrorCode.storyNotFound,
        '未在随包剧情目录中找到：$storyPath',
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
      final desiredEnd = math.min<int>(
        total,
        anchor + math.max<int>(0, after) + 1,
      );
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
        windowStart = math.max<int>(
          0,
          anchor - math.max<int>(0, request.before),
        );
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
        windowStart = math.max<int>(
          0,
          anchor - math.max<int>(0, request.before),
        );
        windowEnd = math.min<int>(
          commands.length,
          anchor + math.max<int>(0, request.after) + 1,
        );
      } else {
        final anchor = commands.isEmpty
            ? 0
            : baseCommand.clamp(0, commands.length - 1).toInt();
        anchorStatus = LoreRawAnchorStatus.approximate;
        windowStart = math.max<int>(
          0,
          anchor - math.max<int>(0, request.before),
        );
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
    LoreReadLocator.validateCharacterRequest(request);
    final index = await _loadCharacterIndex();
    _throwIfCancelled(cancelToken, '人物档案读取已取消。');
    final personId = request.personId.trim();
    final matches = index.people
        .where((item) => item.id == personId)
        .toList(growable: false);
    final person = matches.isEmpty ? null : matches.first;
    if (person == null) {
      throw LoreProviderException(
        LoreErrorCode.characterNotFound,
        '未找到人物档案：$personId',
      );
    }
    final detail = await characterRepository.loadDetail(person);
    _throwIfCancelled(cancelToken, '人物档案读取已取消。');

    final section = request.section;
    final formFilter = request.formId?.trim() ?? '';
    final entryFilter = request.entryId?.trim() ?? '';

    final formIds = {for (final form in person.forms) form.id};
    if (formFilter.isNotEmpty && !formIds.contains(formFilter)) {
      final hint = formIds.isEmpty
          ? '该人物没有可选形态。'
          : '可用 formId 为 ${formIds.join("、")}。';
      throw LoreProviderException(
        LoreErrorCode.formMismatch,
        '形态 formId="$formFilter" 不属于人物 ${person.name}（${person.id}）。$hint',
      );
    }

    final skinTotal = detail.artwork.where((a) => a.isSkin).length;
    final extraCounts = <String, int>{
      if (detail.modules.isNotEmpty) 'modules': detail.modules.length,
      if (detail.voices.isNotEmpty) 'voices': detail.voices.length,
      if (skinTotal > 0) 'skins': skinTotal,
    };
    final formsJson = <Map<String, Object?>>[
      for (final form in person.forms)
        <String, Object?>{'id': form.id, 'name': form.name},
    ];
    final aliasesList = List<String>.of(person.aliases);

    LoreCharacterReadResult buildResult({
      List<LoreCharacterProfileEntry> profile =
          const <LoreCharacterProfileEntry>[],
      List<LoreCharacterAppearanceItem> appearances =
          const <LoreCharacterAppearanceItem>[],
      List<Map<String, Object?>> modules = const <Map<String, Object?>>[],
      List<Map<String, Object?>> voiceLangs = const <Map<String, Object?>>[],
      Map<String, List<Map<String, Object?>>> voiceLangsByForm =
          const <String, List<Map<String, Object?>>>{},
      List<Map<String, Object?>> voices = const <Map<String, Object?>>[],
      List<Map<String, Object?>> skins = const <Map<String, Object?>>[],
      int? nextCursor,
      bool truncated = false,
      List<String> notices = const <String>[],
    }) => LoreCharacterReadResult(
      personId: person.id,
      name: person.name,
      kind: person.kind,
      appellation: person.appellation,
      aliases: aliasesList,
      faction: person.faction,
      profession: person.profession,
      rarity: person.rarity,
      forms: formsJson,
      storyCount: person.storyCount,
      lineCount: person.lineCount,
      profile: profile,
      appearances: appearances,
      modules: modules,
      voiceLangs: voiceLangs,
      voiceLangsByForm: voiceLangsByForm,
      voices: voices,
      skins: skins,
      extraCounts: extraCounts.isEmpty ? null : extraCounts,
      nextCursor: nextCursor,
      truncated: truncated,
      notices: notices,
    );

    final notices = <String>[];
    var truncated = false;
    var profile = <LoreCharacterProfileEntry>[];
    if (section == LoreCharacterSection.all ||
        section == LoreCharacterSection.profile) {
      final fullProfile = <LoreCharacterProfileEntry>[
        for (final entry in detail.profile)
          if (formFilter.isEmpty || entry.appliesTo(formFilter))
            LoreCharacterProfileEntry(
              title: entry.title,
              text: entry.text,
              formId: entry.formId.isEmpty ? null : entry.formId,
              formIds: List<String>.of(entry.formIds),
            ),
      ];
      if (request.maxCharsBudget != null && fullProfile.isNotEmpty) {
        final hasAppearances =
            section == LoreCharacterSection.all &&
            detail.appearances.isNotEmpty;
        final fitted = _fitProfileToBudget(
          fullProfile,
          // 综合档案留出至少一条出场记录的空间，避免空页游标反复返回 0。
          maxCharsBudget: hasAppearances
              ? request.maxCharsBudget! * 3 ~/ 4
              : request.maxCharsBudget!,
          formFiltered: formFilter.isNotEmpty,
          buildJson:
              ({
                required List<LoreCharacterProfileEntry> profile,
                required bool truncated,
                required List<String> notices,
                int? nextCursor,
              }) => buildResult(
                profile: profile,
                truncated: truncated,
                notices: notices,
                nextCursor: nextCursor,
              ).toJson(),
        );
        profile = fitted.entries;
        if (fitted.truncated) truncated = true;
        notices.addAll(fitted.notices);
      } else {
        profile = fullProfile;
      }
    }

    final cursor = math.max(0, request.cursor);
    final limit = math.max(0, request.limit);

    LoreCharacterAppearanceItem mapAppearance(Map<String, Object?> raw) =>
        LoreCharacterAppearanceItem(
          storyPath: raw['storyPath'] as String? ?? '',
          chapter: raw['chapter'] as String? ?? '',
          title: raw['title'] as String? ?? '',
          lineCount: (raw['lineCount'] as num?)?.toInt() ?? 0,
          snippets: [
            for (final s in (raw['snippets'] as List? ?? const []))
              Map<String, Object?>.of((s as Map).cast<String, Object?>()),
          ],
        );

    void verifyExactEntry({
      required List<Map<String, Object?>> matched,
      required Iterable<String> allFormsWithEntry,
    }) {
      if (entryFilter.isEmpty || matched.length == 1) return;
      final forms = allFormsWithEntry.where((id) => id.isNotEmpty).toSet();
      final hint = forms.isEmpty ? '' : '可用 formId 为 ${forms.join("、")}。';
      final target =
          '${person.name}（${person.id}）的 ${section.name} 条目 "$entryFilter"';
      if (matched.length > 1) {
        throw LoreProviderException(
          LoreErrorCode.ambiguousEntry,
          '$target 匹配到多条记录，请指定形态。$hint',
        );
      }
      throw LoreProviderException(
        LoreErrorCode.resourceNotFound,
        '未找到 $target。$hint',
      );
    }

    if (section == LoreCharacterSection.all ||
        section == LoreCharacterSection.appearances) {
      final allAppearances = <Map<String, Object?>>[
        for (final item in detail.appearances)
          <String, Object?>{
            'storyPath': item.story,
            'chapter': index.stories[item.story]?.chapter ?? '',
            'title': index.stories[item.story]?.title ?? item.story,
            'lineCount': item.lineCount,
            'snippets': [
              for (final snippet in item.snippets)
                <String, Object?>{
                  'commandIndex': snippet.commandIndex,
                  'line': snippet.line,
                  'speaker': snippet.speaker,
                  'text': snippet.text,
                },
            ],
          },
      ];
      return _paginateForBudget(
        allAppearances,
        cursor: cursor,
        limit: limit,
        maxCharsBudget: request.maxCharsBudget,
        build: (items, nextCursor, pageTruncated, pageNotices) => buildResult(
          profile: profile,
          appearances: [for (final raw in items) mapAppearance(raw)],
          nextCursor: nextCursor,
          truncated: truncated || pageTruncated,
          notices: [...notices, ...pageNotices],
        ),
      );
    }

    if (section == LoreCharacterSection.modules) {
      final allModules = <Map<String, Object?>>[
        for (final m in detail.modules)
          if ((formFilter.isEmpty || m.appliesTo(formFilter)) &&
              (entryFilter.isEmpty || m.id == entryFilter))
            <String, Object?>{
              'id': m.id,
              'formId': m.formId,
              'name': m.name,
              'type': m.type,
              if (m.code.isNotEmpty) 'code': m.code,
              if (m.unlock.isNotEmpty) 'unlock': m.unlock,
              if (m.missions.isNotEmpty)
                'missions': List<String>.of(m.missions),
              'desc': m.desc,
            },
      ];
      verifyExactEntry(
        matched: allModules,
        allFormsWithEntry: [
          for (final m in detail.modules)
            if (m.id == entryFilter) m.formId,
        ],
      );
      return _paginateForBudget(
        allModules,
        cursor: cursor,
        limit: limit,
        maxCharsBudget: request.maxCharsBudget,
        build: (items, nextCursor, truncated, notices) => buildResult(
          modules: items,
          nextCursor: nextCursor,
          truncated: truncated,
          notices: notices,
        ),
      );
    }

    if (section == LoreCharacterSection.voices) {
      final voiceLangs = <Map<String, Object?>>[];
      final voiceLangsByForm = <String, List<Map<String, Object?>>>{};
      List<Map<String, Object?>> serializeLangs(
        List<CharacterVoiceLang> list,
      ) => [
        for (final lang in list)
          <String, Object?>{
            'lang': lang.lang,
            'label': lang.displayLabel,
            if (lang.cv.isNotEmpty) 'cv': List<String>.of(lang.cv),
          },
      ];

      if (formFilter.isNotEmpty) {
        voiceLangs.addAll(serializeLangs(detail.langsForForm(formFilter)));
      } else {
        final orderedFormIds = <String>[
          for (final form in person.forms)
            if (form.id.isNotEmpty) form.id,
          for (final key in detail.voiceLangs.keys)
            if (key.isNotEmpty && !person.forms.any((f) => f.id == key)) key,
        ];
        final byForm = <String, List<Map<String, Object?>>>{};
        for (final fid in orderedFormIds) {
          final serialized = serializeLangs(detail.langsForForm(fid));
          if (serialized.isNotEmpty) {
            byForm[fid] = serialized;
          }
        }
        if (byForm.length <= 1) {
          if (byForm.isNotEmpty) {
            voiceLangs.addAll(byForm.values.first);
          }
        } else {
          voiceLangsByForm.addAll(byForm);
          final distinctShapes = byForm.values.map(jsonEncode).toSet();
          if (distinctShapes.length == 1) {
            voiceLangs.addAll(byForm.values.first);
          }
        }
      }

      final allVoices = <Map<String, Object?>>[
        for (final v in detail.voices)
          if ((formFilter.isEmpty || v.appliesTo(formFilter)) &&
              (entryFilter.isEmpty || v.id == entryFilter))
            <String, Object?>{
              'id': v.id,
              'formId': v.formId,
              'title': v.title,
              'category': v.category,
              if (v.unlock.isNotEmpty) 'unlock': v.unlock,
              'text': v.text,
            },
      ];
      verifyExactEntry(
        matched: allVoices,
        allFormsWithEntry: [
          for (final v in detail.voices)
            if (v.id == entryFilter) v.formId,
        ],
      );
      return _paginateForBudget(
        allVoices,
        cursor: cursor,
        limit: limit,
        maxCharsBudget: request.maxCharsBudget,
        build: (items, nextCursor, truncated, notices) => buildResult(
          voiceLangs: voiceLangs,
          voiceLangsByForm: voiceLangsByForm,
          voices: items,
          nextCursor: nextCursor,
          truncated: truncated,
          notices: notices,
        ),
      );
    }

    if (section == LoreCharacterSection.skins) {
      final allSkins = <Map<String, Object?>>[
        for (final s in detail.artwork)
          if (s.isSkin &&
              (formFilter.isEmpty ||
                  s.formId.isEmpty ||
                  s.formId == formFilter) &&
              (entryFilter.isEmpty ||
                  s.skinId == entryFilter ||
                  (s.skinId.isEmpty && s.title == entryFilter)))
            <String, Object?>{
              'skinId': s.skinId,
              'formId': s.formId,
              'title': s.title,
              if (s.brand.isNotEmpty) 'brand': s.brand,
              if (s.drawer.isNotEmpty) 'drawer': s.drawer,
              if (s.obtain.isNotEmpty) 'obtain': s.obtain,
              if (s.description.isNotEmpty) 'description': s.description,
              if (s.dialog.isNotEmpty) 'dialog': s.dialog,
              if (s.usage.isNotEmpty) 'usage': s.usage,
            },
      ];
      verifyExactEntry(
        matched: allSkins,
        allFormsWithEntry: [
          for (final s in detail.artwork)
            if (s.isSkin &&
                (s.skinId == entryFilter ||
                    (s.skinId.isEmpty && s.title == entryFilter)))
              s.formId,
        ],
      );
      return _paginateForBudget(
        allSkins,
        cursor: cursor,
        limit: limit,
        maxCharsBudget: request.maxCharsBudget,
        build: (items, nextCursor, truncated, notices) => buildResult(
          skins: items,
          nextCursor: nextCursor,
          truncated: truncated,
          notices: notices,
        ),
      );
    }

    return buildResult(
      profile: profile,
      truncated: truncated,
      notices: notices,
    );
  }

  // ---- 集成战略档案读取 ----

  @override
  Future<LoreRoguelikeReadResult> readRoguelike(
    LoreRoguelikeReadRequest request, {
    LoreCancelToken? cancelToken,
  }) async {
    _throwIfCancelled(cancelToken, '集成战略档案读取已取消。');
    LoreReadLocator.validateRoguelikeRequest(request);
    RoguelikeIndex index;
    try {
      index = await roguelikeRepository.loadIndex();
    } catch (error) {
      throw LoreProviderException(
        LoreErrorCode.loreIndexUnavailable,
        '集成战略档案索引不可用：$error',
      );
    }
    _throwIfCancelled(cancelToken, '集成战略档案读取已取消。');

    final cursor = math.max(0, request.cursor);
    final limit = math.max(0, request.limit);
    final topicId = request.topicId?.trim() ?? '';
    if (topicId.isEmpty) {
      final allTopics = <Map<String, Object?>>[
        for (final t in index.topics)
          <String, Object?>{
            'topicId': t.id,
            'name': t.name,
            if (t.lineText.isNotEmpty) 'lineText': t.lineText,
            'relicCount': t.relicCount,
            'squadCount': t.squadCount,
            'endingCount': t.endingCount,
          },
      ];
      return _paginateForBudget(
        allTopics,
        cursor: cursor,
        limit: limit,
        maxCharsBudget: request.maxCharsBudget,
        build: (items, nextCursor, truncated, notices) =>
            LoreRoguelikeReadResult(
              section: LoreRoguelikeSection.summary,
              topics: items,
              nextCursor: nextCursor,
              truncated: truncated,
              notices: notices,
            ),
      );
    }

    final summary = index.topics.where((t) => t.id == topicId).firstOrNull;
    if (summary == null) {
      throw LoreProviderException(
        LoreErrorCode.roguelikeNotFound,
        '未找到集成战略主题：$topicId',
      );
    }
    final detail = await roguelikeRepository.loadTopic(topicId);
    _throwIfCancelled(cancelToken, '集成战略档案读取已取消。');

    final entryFilter = request.entryId?.trim() ?? '';
    var effectiveSection = request.section;
    if (effectiveSection == LoreRoguelikeSection.summary &&
        entryFilter.isNotEmpty) {
      final matchedSections = <LoreRoguelikeSection>[
        if (detail.relics.any((r) => r.id == entryFilter))
          LoreRoguelikeSection.relics,
        if (detail.squads.any((s) => s.id == entryFilter))
          LoreRoguelikeSection.squads,
        if (detail.endings.any((e) => e.id == entryFilter))
          LoreRoguelikeSection.endings,
      ];
      if (matchedSections.isEmpty) {
        throw LoreProviderException(
          LoreErrorCode.roguelikeEntryNotFound,
          '在主题 ${detail.id} 中未找到条目：$entryFilter',
        );
      }
      if (matchedSections.length > 1) {
        throw LoreProviderException(
          LoreErrorCode.ambiguousEntry,
          '在主题 ${detail.id} 中，entryId="$entryFilter" 同时命中多个分区（${matchedSections.map((s) => s.name).join("、")}），请补充 section 指定具体分区。',
        );
      }
      effectiveSection = matchedSections.single;
    }

    if (effectiveSection == LoreRoguelikeSection.summary) {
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

    final allItems = <Map<String, Object?>>[];

    switch (effectiveSection) {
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

    if (entryFilter.isNotEmpty) {
      if (allItems.isEmpty) {
        throw LoreProviderException(
          LoreErrorCode.roguelikeEntryNotFound,
          '在主题 ${detail.id} 的 ${effectiveSection.name} 中未找到条目：$entryFilter',
        );
      }
      if (allItems.length > 1) {
        throw LoreProviderException(
          LoreErrorCode.ambiguousEntry,
          '在主题 ${detail.id} 的 ${effectiveSection.name} 中，entryId="$entryFilter" 命中了 ${allItems.length} 条记录，存在歧义。',
        );
      }
    }

    return _paginateForBudget(
      allItems,
      cursor: cursor,
      limit: limit,
      maxCharsBudget: request.maxCharsBudget,
      build: (items, nextCursor, truncated, notices) => LoreRoguelikeReadResult(
        topicId: detail.id,
        topicName: detail.name,
        lineText: detail.lineText,
        section: effectiveSection,
        items: items,
        nextCursor: nextCursor,
        truncated: truncated,
        notices: notices,
      ),
    );
  }

  ({List<LoreExtraHitItem> items, bool truncated}) _searchMusicCatalog(
    MsrCatalog catalog,
    String rawQuery, {
    required int limit,
  }) {
    final tokens = rawQuery
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    bool matches(String haystack) {
      if (tokens.isEmpty) return true;
      final lower = haystack.toLowerCase();
      return tokens.every(lower.contains);
    }

    final albumMap = {for (final a in catalog.albums) a.cid: a};
    final results = <LoreExtraHitItem>[];
    for (final album in catalog.albums) {
      if (!matches('${album.name} ${album.artistLabel}')) continue;
      results.add(
        LoreExtraHitItem(
          sourceType: 'music',
          subType: 'album',
          entryId: album.cid,
          topicId: album.cid,
          topicName: album.name,
          title: album.name,
          subtitle: album.artistLabel,
          excerpt: '塞壬唱片专辑（albumCid=${album.cid}）· ${album.artistLabel}',
          readArgs: LoreReadLocator.music(albumCid: album.cid),
        ),
      );
    }
    for (final song in catalog.songs) {
      final album = albumMap[song.albumCid];
      final albumName = album?.name ?? '';
      if (!matches('${song.name} ${song.artistLabel} $albumName')) continue;
      results.add(
        LoreExtraHitItem(
          sourceType: 'music',
          subType: 'song',
          entryId: song.cid,
          topicId: song.albumCid,
          topicName: albumName,
          title: song.name,
          subtitle: albumName.isEmpty
              ? song.artistLabel
              : '${song.artistLabel} · $albumName',
          excerpt: '塞壬唱片单曲（songCid=${song.cid}，albumCid=${song.albumCid}）',
          readArgs: LoreReadLocator.music(songCid: song.cid),
        ),
      );
    }
    final truncated = results.length > limit;
    return (items: results.take(limit).toList(), truncated: truncated);
  }

  ({List<LoreExtraHitItem> items, bool truncated}) _searchComicCatalog(
    List<TerraComicSummary> comics,
    String rawQuery, {
    required int limit,
  }) {
    final tokens = rawQuery
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    bool matches(String haystack) {
      if (tokens.isEmpty) return true;
      final lower = haystack.toLowerCase();
      return tokens.every(lower.contains);
    }

    final results = <LoreExtraHitItem>[];
    for (final comic in comics) {
      if (!matches(
        '${comic.title} ${comic.subtitle} ${comic.authorLabel} ${comic.typeLabel}',
      )) {
        continue;
      }
      results.add(
        LoreExtraHitItem(
          sourceType: 'comic',
          subType: comic.typeLabel,
          entryId: comic.cid,
          title: comic.title,
          subtitle: comic.subtitle.isEmpty
              ? comic.authorLabel
              : '${comic.typeLabel} · ${comic.subtitle}',
          excerpt:
              '《泰拉记事社》${comic.typeLabel}（comicCid=${comic.cid}）· ${comic.authorLabel}',
          readArgs: LoreReadLocator.comic(comicCid: comic.cid),
        ),
      );
    }
    final truncated = results.length > limit;
    return (items: results.take(limit).toList(), truncated: truncated);
  }

  @override
  Future<LoreMusicReadResult> readMusic(
    LoreMusicReadRequest request, {
    LoreCancelToken? cancelToken,
  }) async {
    _throwIfCancelled(cancelToken, '塞壬唱片档案读取已取消。');
    final repo = msrRepository;
    if (repo == null) {
      throw const LoreProviderException(
        LoreErrorCode.mediaLoreUnavailable,
        '塞壬唱片档案未配置。',
      );
    }
    final songCid = request.songCid?.trim() ?? '';
    final albumCid = request.albumCid?.trim() ?? '';
    final cursor = math.max(0, request.cursor);
    final limit = math.max(1, request.limit);

    if (songCid.isNotEmpty) {
      MsrSongDetail song;
      try {
        song = await repo.fetchSongDetail(songCid);
      } catch (error) {
        throw LoreProviderException(
          LoreErrorCode.musicNotFound,
          '无法读取塞壬唱片单曲（songCid=$songCid）：$error',
        );
      }
      _throwIfCancelled(cancelToken, '塞壬唱片档案读取已取消。');

      if (albumCid.isNotEmpty &&
          song.albumCid.isNotEmpty &&
          song.albumCid != albumCid) {
        throw LoreProviderException(
          LoreErrorCode.invalidOperation,
          '单曲 songCid=$songCid 所属专辑为 ${song.albumCid}，与传入的 albumCid=$albumCid 不一致。',
        );
      }

      MsrAlbumDetail? album;
      final effectiveAlbumCid = song.albumCid.isNotEmpty
          ? song.albumCid
          : albumCid;
      if (effectiveAlbumCid.isNotEmpty) {
        try {
          album = await repo.loadAlbumDetail(effectiveAlbumCid);
        } catch (_) {}
      }
      _throwIfCancelled(cancelToken, '塞壬唱片档案读取已取消。');

      final lyrics = <String>[];
      final notices = <String>[];
      if (song.hasLyrics) {
        try {
          final doc = await repo.loadLyrics(song.lyricUrl!);
          for (final line in doc.lines) {
            final sec = line.timestamp.inSeconds;
            final mm = (sec ~/ 60).toString().padLeft(2, '0');
            final ss = (sec % 60).toString().padLeft(2, '0');
            lyrics.add('[$mm:$ss] ${line.text.replaceAll('\n', ' / ')}');
          }
        } catch (error) {
          notices.add('LRC 歌词拉取失败：$error');
        }
      } else {
        notices.add('该曲目为纯音乐或暂无官方同步歌词。');
      }

      return LoreMusicReadResult(
        albumCid: effectiveAlbumCid.isEmpty ? null : effectiveAlbumCid,
        albumName: album?.name,
        albumIntro: album?.intro,
        songCid: song.cid,
        songName: song.name,
        artists: song.artists,
        hasLyrics: lyrics.isNotEmpty,
        lyrics: lyrics,
        mvUrl: song.mvUrl,
        officialUrl: effectiveAlbumCid.isNotEmpty
            ? MsrRepository.albumOfficialUri(effectiveAlbumCid).toString()
            : MsrRepository.officialSiteUrl,
        notices: notices,
      );
    }

    if (albumCid.isNotEmpty) {
      MsrAlbumDetail detail;
      try {
        detail = await repo.loadAlbumDetail(albumCid);
      } catch (error) {
        throw LoreProviderException(
          LoreErrorCode.musicNotFound,
          '无法读取塞壬唱片专辑（albumCid=$albumCid）：$error',
        );
      }
      _throwIfCancelled(cancelToken, '塞壬唱片档案读取已取消。');
      final allSongs = <Map<String, Object?>>[
        for (final s in detail.songs)
          <String, Object?>{
            'songCid': s.cid,
            'name': s.name,
            'artists': s.artists,
          },
      ];
      final officialUrl = MsrRepository.albumOfficialUri(detail.cid).toString();
      return _paginateForBudget(
        allSongs,
        cursor: cursor,
        limit: limit,
        maxCharsBudget: request.maxCharsBudget,
        build: (items, nextCursor, truncated, notices) => LoreMusicReadResult(
          albumCid: detail.cid,
          albumName: detail.name,
          albumIntro: detail.intro,
          officialUrl: officialUrl,
          songs: items,
          nextCursor: nextCursor,
          truncated: truncated,
          notices: notices,
        ),
      );
    }

    MsrCatalog catalog;
    try {
      catalog = await repo.loadCatalog();
    } catch (error) {
      throw LoreProviderException(
        LoreErrorCode.mediaFetchFailed,
        '塞壬唱片目录加载失败：$error',
      );
    }
    _throwIfCancelled(cancelToken, '塞壬唱片档案读取已取消。');
    final allAlbums = <Map<String, Object?>>[
      for (final a in catalog.albums)
        <String, Object?>{
          'albumCid': a.cid,
          'name': a.name,
          'artistes': a.artistes,
        },
    ];
    return _paginateForBudget(
      allAlbums,
      cursor: cursor,
      limit: limit,
      maxCharsBudget: request.maxCharsBudget,
      build: (items, nextCursor, truncated, notices) => LoreMusicReadResult(
        officialUrl: MsrRepository.officialSiteUrl,
        albums: items,
        nextCursor: nextCursor,
        truncated: truncated,
        notices: notices,
      ),
    );
  }

  @override
  Future<LoreComicReadResult> readComic(
    LoreComicReadRequest request, {
    LoreCancelToken? cancelToken,
  }) async {
    _throwIfCancelled(cancelToken, '泰拉记事社档案读取已取消。');
    LoreReadLocator.validateComicRequest(request);
    final repo = terraComicRepository;
    if (repo == null) {
      throw const LoreProviderException(
        LoreErrorCode.mediaLoreUnavailable,
        '泰拉记事社档案未配置。',
      );
    }
    final comicCid = request.comicCid?.trim() ?? '';
    final episodeCid = request.episodeCid?.trim() ?? '';
    final cursor = math.max(0, request.cursor);
    final limit = math.max(1, request.limit);

    if (comicCid.isEmpty) {
      List<TerraComicSummary> comics;
      try {
        comics = await repo.loadComics();
      } catch (error) {
        throw LoreProviderException(
          LoreErrorCode.mediaFetchFailed,
          '泰拉记事社目录加载失败：$error',
        );
      }
      _throwIfCancelled(cancelToken, '泰拉记事社档案读取已取消。');
      final allComics = <Map<String, Object?>>[
        for (final c in comics)
          <String, Object?>{
            'comicCid': c.cid,
            'title': c.title,
            if (c.subtitle.isNotEmpty) 'subtitle': c.subtitle,
            'type': c.type,
            'typeLabel': c.typeLabel,
            'authors': c.authors,
          },
      ];
      return _paginateForBudget(
        allComics,
        cursor: cursor,
        limit: limit,
        maxCharsBudget: request.maxCharsBudget,
        build: (items, nextCursor, truncated, notices) => LoreComicReadResult(
          officialUrl: TerraComicRepository.officialSiteUrl,
          comics: items,
          nextCursor: nextCursor,
          truncated: truncated,
          notices: notices,
        ),
      );
    }

    TerraComicDetail detail;
    try {
      detail = await repo.loadComicDetail(comicCid);
    } catch (error) {
      throw LoreProviderException(
        LoreErrorCode.comicNotFound,
        '无法读取泰拉记事社漫画（comicCid=$comicCid）：$error',
      );
    }
    _throwIfCancelled(cancelToken, '泰拉记事社档案读取已取消。');

    if (episodeCid.isEmpty) {
      final chrono = detail.chronologicalEpisodes;
      final allEpisodes = <Map<String, Object?>>[
        for (final ep in chrono)
          <String, Object?>{
            'episodeCid': ep.cid,
            'shortTitle': ep.shortTitle,
            'title': ep.title,
            'displayLabel': ep.displayLabel,
          },
      ];
      final officialUrl = TerraComicRepository.comicOfficialUri(detail.cid)
          .toString();
      return _paginateForBudget(
        allEpisodes,
        cursor: cursor,
        limit: limit,
        maxCharsBudget: request.maxCharsBudget,
        build: (items, nextCursor, truncated, notices) => LoreComicReadResult(
          comicCid: detail.cid,
          comicTitle: detail.title,
          subtitle: detail.subtitle,
          comicType: detail.type,
          typeLabel: detail.typeLabel,
          authors: detail.authors,
          keywords: detail.keywords,
          introduction: detail.introduction,
          direction: detail.direction,
          officialUrl: officialUrl,
          episodes: items,
          nextCursor: nextCursor,
          truncated: truncated,
          notices: notices,
        ),
      );
    }

    final epSummary = detail.episodes
        .where((e) => e.cid == episodeCid)
        .firstOrNull;
    TerraEpisodeDetail epDetail;
    try {
      epDetail = await repo.loadEpisodeDetail(comicCid, episodeCid);
    } catch (error) {
      throw LoreProviderException(
        'COMIC_EPISODE_NOT_FOUND',
        '无法读取漫画话数（comicCid=$comicCid, episodeCid=$episodeCid）：$error',
      );
    }
    _throwIfCancelled(cancelToken, '泰拉记事社档案读取已取消。');

    final totalPages = epDetail.pageCount;
    final episodeLabel =
        epSummary?.displayLabel ??
        (epDetail.shortTitle.isEmpty ? epDetail.title : epDetail.shortTitle);

    if (totalPages == 0) {
      return LoreComicReadResult(
        comicCid: detail.cid,
        comicTitle: detail.title,
        comicType: detail.type,
        typeLabel: detail.typeLabel,
        direction: detail.direction,
        officialUrl: TerraComicRepository.comicOfficialUri(detail.cid)
            .toString(),
        episodeCid: episodeCid,
        episodeLabel: episodeLabel,
        totalPages: 0,
        notices: const ['本话暂无可读取页面。'],
      );
    }

    final maxPerCall = request.detailMode == LoreComicDetailMode.single ? 1 : 6;
    final selectedPages = <int>[];
    final notices = <String>[];
    var usedExplicitPages = false;
    var truncatedByPageLimit = false;
    if (request.pageNumbers.isNotEmpty) {
      usedExplicitPages = true;
      final invalidPages = <int>[];
      final validUnique = <int>[];
      final seen = <int>{};
      for (final p in request.pageNumbers) {
        if (p < 1 || p > totalPages) {
          if (!invalidPages.contains(p)) invalidPages.add(p);
        } else if (seen.add(p)) {
          validUnique.add(p);
        }
      }
      if (validUnique.isEmpty) {
        throw LoreProviderException(
          'INVALID_OPERATION',
          '请求的页码均超出本话范围（共 $totalPages 页）：${invalidPages.join("、")}。',
        );
      }
      if (invalidPages.isNotEmpty) {
        notices.add('已忽略超出本话范围（共 $totalPages 页）的页码：${invalidPages.join("、")}。');
      }
      if (validUnique.length > maxPerCall) {
        final dropped = validUnique.sublist(maxPerCall);
        truncatedByPageLimit = true;
        notices.add(
          '单次最多读取 $maxPerCall 页，已忽略超出上限的页码：${dropped.join("、")}；请分批请求。',
        );
      }
      selectedPages.addAll(validUnique.take(maxPerCall));
    } else {
      if (request.startPage > totalPages) {
        throw LoreProviderException(
          'INVALID_OPERATION',
          '请求的起始页码 startPage=${request.startPage} 超出本话总页数（共 $totalPages 页）。',
        );
      }
      final startPage = math.max(1, request.startPage);
      final count = request.detailMode == LoreComicDetailMode.single
          ? 1
          : request.pageCount.clamp(1, maxPerCall);
      final endPage = math.min(totalPages, startPage + count - 1);
      for (var p = startPage; p <= endPage; p++) {
        selectedPages.add(p);
      }
    }

    final nextStartPage = !usedExplicitPages && selectedPages.last < totalPages
        ? selectedPages.last + 1
        : null;
    final selectedPageInfos = [
      for (final p in selectedPages)
        <String, Object?>{
          'pageNum': p,
          'width': epDetail.pageInfos[p - 1].width,
          'height': epDetail.pageInfos[p - 1].height,
          if (epDetail.pageInfos[p - 1].doublePage) 'doublePage': true,
        },
    ];

    final rawPages = <LoreComicRawPage>[];
    final failedPages = <int>[];

    if (request.includeImages) {
      // 有界并发 4 路拉取所选漫画页（复用 200 MB LRU 逻辑键缓存）。
      final results = <int, LoreComicRawPage>{};
      var cursorIdx = 0;
      Future<void> worker() async {
        while (cursorIdx < selectedPages.length) {
          _throwIfCancelled(cancelToken, '漫画页面拉取已取消。');
          final pageNum = selectedPages[cursorIdx++];
          try {
            final bytes = await repo.loadPageBytes(
              comicCid,
              episodeCid,
              pageNum,
            );
            _throwIfCancelled(cancelToken, '漫画页面拉取已取消。');
            final info = epDetail.pageInfos[pageNum - 1];
            results[pageNum] = LoreComicRawPage(
              pageNum: pageNum,
              bytes: bytes,
              width: info.width,
              height: info.height,
              doublePage: info.doublePage,
            );
          } catch (error) {
            if (error is LoreProviderException) rethrow;
            failedPages.add(pageNum);
          }
        }
      }

      await Future.wait(
        List.generate(math.min(4, selectedPages.length), (_) => worker()),
      );
      for (final pageNum in selectedPages) {
        final loaded = results[pageNum];
        if (loaded != null) rawPages.add(loaded);
      }
      if (failedPages.isNotEmpty) {
        failedPages.sort();
        notices.add('部分漫画页加载失败：第 ${failedPages.join("、")} 页。');
      }
    }

    return LoreComicReadResult(
      comicCid: detail.cid,
      comicTitle: detail.title,
      comicType: detail.type,
      typeLabel: detail.typeLabel,
      direction: detail.direction,
      officialUrl: TerraComicRepository.comicOfficialUri(detail.cid).toString(),
      episodeCid: episodeCid,
      episodeLabel: episodeLabel,
      totalPages: totalPages,
      nextStartPage: nextStartPage,
      pageInfos: selectedPageInfos,
      rawPages: rawPages,
      failedPages: failedPages,
      truncated: nextStartPage != null || truncatedByPageLimit,
      notices: notices,
    );
  }

  static Map<String, Object?>? _buildExtraReadArgs(LoreExtraDoc doc) {
    switch (doc.source) {
      case LoreExtraSourceType.module:
        if (doc.personId.trim().isEmpty) return null;
        return LoreReadLocator.character(
          personId: doc.personId,
          section: LoreCharacterSection.modules,
          formId: doc.formId,
          entryId: doc.entryId,
        );
      case LoreExtraSourceType.voice:
        if (doc.personId.trim().isEmpty) return null;
        return LoreReadLocator.character(
          personId: doc.personId,
          section: LoreCharacterSection.voices,
          formId: doc.formId,
          entryId: doc.entryId,
        );
      case LoreExtraSourceType.skin:
        if (doc.personId.trim().isEmpty) return null;
        return LoreReadLocator.character(
          personId: doc.personId,
          section: LoreCharacterSection.skins,
          formId: doc.formId,
          entryId: doc.entryId,
        );
      case LoreExtraSourceType.roguelike:
        if (doc.topicId.trim().isEmpty) return null;
        final section = switch (doc.subType) {
          'relic' => LoreRoguelikeSection.relics,
          'squad' => LoreRoguelikeSection.squads,
          'ending' => LoreRoguelikeSection.endings,
          _ => LoreRoguelikeSection.summary,
        };
        return LoreReadLocator.roguelike(
          topicId: doc.topicId,
          section: section,
          entryId: section == LoreRoguelikeSection.summary ? null : doc.entryId,
        );
    }
  }

  static ({
    List<LoreCharacterProfileEntry> entries,
    bool truncated,
    List<String> notices,
  })
  _fitProfileToBudget(
    List<LoreCharacterProfileEntry> fullProfile, {
    required int maxCharsBudget,
    required bool formFiltered,
    required Map<String, Object?> Function({
      required List<LoreCharacterProfileEntry> profile,
      required bool truncated,
      required List<String> notices,
      int? nextCursor,
    })
    buildJson,
  }) {
    if (jsonEncode(
          buildJson(profile: fullProfile, truncated: false, notices: const []),
        ).length <=
        maxCharsBudget) {
      return (
        entries: fullProfile,
        truncated: false,
        notices: const <String>[],
      );
    }
    final truncNotice = formFiltered
        ? '档案正文超出字符预算，已按预算安全截断。'
        : '档案正文超出字符预算，已按预算安全截断；可传 formId 指定单一形态读取。';
    final probeNotices = [truncNotice];
    final kept = <LoreCharacterProfileEntry>[];
    for (final entry in fullProfile) {
      final candidate = <LoreCharacterProfileEntry>[...kept, entry];
      final candidateLen = jsonEncode(
        buildJson(profile: candidate, truncated: true, notices: probeNotices),
      ).length;
      if (candidateLen <= maxCharsBudget) {
        kept.add(entry);
        continue;
      }
      if (kept.isEmpty) {
        final emptyLen = jsonEncode(
          buildJson(
            profile: const <LoreCharacterProfileEntry>[],
            truncated: true,
            notices: probeNotices,
          ),
        ).length;
        final available = maxCharsBudget - emptyLen - 16;
        if (available > 64) {
          final trimmedMap = _trimSingleItemToBudget(entry.toJson(), available);
          kept.add(
            LoreCharacterProfileEntry(
              title: trimmedMap['title'] as String? ?? entry.title,
              text: trimmedMap['text'] as String? ?? entry.text,
              formId: entry.formId,
              formIds: entry.formIds,
            ),
          );
        }
      }
      break;
    }
    return (entries: kept, truncated: true, notices: <String>[truncNotice]);
  }

  /// 用最终返回对象计算预算。每次候选页均由同一个构造器生成，
  /// 保证正文、元数据、提示和游标与执行器序列化的内容一致。
  static T _paginateForBudget<T>(
    List<Map<String, Object?>> allItems, {
    required int cursor,
    required int limit,
    required int? maxCharsBudget,
    required T Function(
      List<Map<String, Object?>> items,
      int? nextCursor,
      bool truncated,
      List<String> notices,
    )
    build,
  }) {
    final start = math.min(cursor, allItems.length);
    final end = math.min<int>(allItems.length, start + math.max(1, limit));
    T page(int until, {Map<String, Object?>? trimmed}) {
      final next = until < allItems.length ? until : null;
      return build(
        trimmed == null ? allItems.sublist(start, until) : [trimmed],
        next,
        next != null || trimmed != null,
        [
          if (trimmed != null) '单条内容超出字符预算，已截断部分正文。',
          if (until < end) '本页受字符预算限制，请传入 cursor=$until 继续读取。',
        ],
      );
    }

    final requested = page(end);
    if (maxCharsBudget == null ||
        jsonEncode(requested).length <= maxCharsBudget) {
      return requested;
    }
    // 完整页过长时二分寻找能容纳的最长前缀，绝不返回停留在原位的游标。
    var low = start;
    var high = end;
    while (low + 1 < high) {
      final mid = (low + high) ~/ 2;
      if (jsonEncode(page(mid)).length <= maxCharsBudget) {
        low = mid;
      } else {
        high = mid;
      }
    }
    if (low > start) return page(low);
    if (start < end) {
      final first = allItems[start];
      final size = jsonEncode(page(start + 1, trimmed: first)).length;
      final available = maxCharsBudget - size + jsonEncode(first).length;
      if (available > 64) {
        final trimmed = _trimSingleItemToBudget(first, available);
        final result = page(start + 1, trimmed: trimmed);
        if (jsonEncode(result).length <= maxCharsBudget) return result;
      }
    }
    throw LoreProviderException(
      LoreErrorCode.resultTooLarge,
      '无法在 $maxCharsBudget 字符内保留条目标识，请缩小读取范围或指定 section。',
    );
  }

  static Map<String, Object?> _trimSingleItemToBudget(
    Map<String, Object?> item,
    int maxChars,
  ) {
    final decoded = jsonDecode(jsonEncode(item)) as Map;
    final copy = <String, Object?>{
      for (final entry in decoded.entries) entry.key.toString(): entry.value,
    };
    const suffix = '…（已按字符预算截断）';
    var encoded = jsonEncode(copy);
    for (var guard = 0; guard < 64 && encoded.length > maxChars; guard++) {
      final prevLen = encoded.length;
      final excess = encoded.length - maxChars;
      // 优先裁剪内部最长的列表（如 chats/lines/entries/snippets）但至少保留首项。
      List<dynamic>? bestList;
      var bestListLen = -1;
      void findList(Object? node) {
        if (node is Map) {
          for (final v in node.values) {
            findList(v);
          }
        } else if (node is List) {
          if (node.length > 1) {
            final len = jsonEncode(node).length;
            if (len > bestListLen) {
              bestList = node;
              bestListLen = len;
            }
          }
          for (final v in node) {
            findList(v);
          }
        }
      }

      findList(copy);
      if (bestList != null && bestListLen > 0) {
        final count = bestList!.length;
        final maxDrop = count - 1;
        final drop = math.min(
          maxDrop,
          math.max(1, ((excess + 32) / bestListLen * count).ceil()),
        );
        bestList!.removeRange(count - drop, count);
        encoded = jsonEncode(copy);
        if (encoded.length < prevLen) continue;
      }

      // 其次截断最长字符串字段（剥离已有截断后缀后再缩减，避免重复拼接后缀）。
      Map<dynamic, dynamic>? strOwnerMap;
      dynamic strOwnerKey;
      List<dynamic>? strOwnerList;
      int? strOwnerIndex;
      var bestStrLen = 16;
      String stripSuffix(String s) =>
          s.endsWith(suffix) ? s.substring(0, s.length - suffix.length) : s;
      void findStr(Object? node) {
        if (node is Map) {
          for (final entry in node.entries) {
            // 任何预算下都不能截断可供下一次精确读取的定位字段。
            if (const {
              'id',
              'storyPath',
              'skinId',
              'formId',
              'topicId',
              'albumCid',
              'songCid',
              'comicCid',
              'episodeCid',
            }.contains(entry.key)) {
              continue;
            }
            final val = entry.value;
            if (val is String) {
              final baseLen = stripSuffix(val).length;
              if (baseLen > bestStrLen) {
                bestStrLen = baseLen;
                strOwnerMap = node;
                strOwnerKey = entry.key;
                strOwnerList = null;
                strOwnerIndex = null;
              }
            } else {
              findStr(val);
            }
          }
        } else if (node is List) {
          for (var i = 0; i < node.length; i++) {
            final val = node[i];
            if (val is String) {
              final baseLen = stripSuffix(val).length;
              if (baseLen > bestStrLen) {
                bestStrLen = baseLen;
                strOwnerList = node;
                strOwnerIndex = i;
                strOwnerMap = null;
                strOwnerKey = null;
              }
            } else {
              findStr(val);
            }
          }
        }
      }

      findStr(copy);
      if (strOwnerMap != null) {
        final base = stripSuffix(strOwnerMap![strOwnerKey] as String);
        final cut = math.max<int>(
          excess + suffix.length + 16,
          base.length ~/ 3,
        );
        final keep = math.max<int>(16, base.length - cut);
        if (keep < base.length) {
          strOwnerMap![strOwnerKey] = '${base.substring(0, keep)}$suffix';
          encoded = jsonEncode(copy);
          if (encoded.length < prevLen) continue;
        }
      }
      if (strOwnerList != null && strOwnerIndex != null) {
        final base = stripSuffix(strOwnerList![strOwnerIndex!] as String);
        final cut = math.max<int>(
          excess + suffix.length + 16,
          base.length ~/ 3,
        );
        final keep = math.max<int>(16, base.length - cut);
        if (keep < base.length) {
          strOwnerList![strOwnerIndex!] = '${base.substring(0, keep)}$suffix';
          encoded = jsonEncode(copy);
          if (encoded.length < prevLen) continue;
        }
      }
      break;
    }
    return copy;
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

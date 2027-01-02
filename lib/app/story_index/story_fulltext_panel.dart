import 'dart:async';

import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/collections/collections_model.dart';
import 'package:arknights_story_player/app/collections/collections_store.dart';
import 'package:arknights_story_player/app/collections/quote_editor_dialog.dart';
import 'package:arknights_story_player/app/collections/quote_share_dialog.dart';
import 'package:arknights_story_player/app/lore_extra/lore_extra_format.dart';
import 'package:arknights_story_player/app/lore_extra/lore_extra_search.dart';
import 'package:arknights_story_player/app/story_index/asset_bundle_reader.dart';
import 'package:arknights_story_player/app/story_index/story_index_format.dart';
import 'package:arknights_story_player/app/story_index/story_line_replay.dart';
import 'package:arknights_story_player/app/story_index/story_search_engine.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/runtime/story_engine.dart';

/// 台词全文检索状态摘要，供统一搜索中枢渲染徽标、loading 与跨 scope CTA。
class StoryFulltextStatus {
  const StoryFulltextStatus({
    this.loadingEngine = false,
    this.searching = false,
    this.matchedStories,
    this.matchedLines,
    this.matchedExtra,
    this.hasNotice = false,
    this.loadError,
  });

  final bool loadingEngine;
  final bool searching;
  final int? matchedStories;
  final int? matchedLines;
  final int? matchedExtra;
  final bool hasNotice;
  final Object? loadError;

  @override
  bool operator ==(Object other) =>
      other is StoryFulltextStatus &&
      other.loadingEngine == loadingEngine &&
      other.searching == searching &&
      other.matchedStories == matchedStories &&
      other.matchedLines == matchedLines &&
      other.matchedExtra == matchedExtra &&
      other.hasNotice == hasNotice &&
      other.loadError == loadError;

  @override
  int get hashCode => Object.hash(
    loadingEngine,
    searching,
    matchedStories,
    matchedLines,
    matchedExtra,
    hasNotice,
    loadError,
  );
}

/// 剧情馆内置全量文本检索面板。
class StoryFulltextPanel extends StatefulWidget {
  const StoryFulltextPanel({
    super.key,
    required this.query,
    required this.onQuerySuggestionTap,
    required this.onReplay,
    this.personId,
    this.personName,
    this.onClearPerson,
    this.speakerFilter,
    this.speakerFilterEpoch = 0,
    this.engine,
    this.engineLoader,
    this.onEngineReady,
    this.extraEngine,
    this.extraEngineLoader,
    this.onExtraEngineReady,
    this.onOpenExtraHit,
    this.onStatusChanged,
    this.collections,
    this.doctorName = '博士',
  });

  final String query;
  final ValueChanged<String> onQuerySuggestionTap;
  final Future<void> Function(StoryLineReplayTarget target) onReplay;
  final String? personId;
  final String? personName;
  final VoidCallback? onClearPerson;

  /// 由联想浮层等外部入口指定的说话人筛选词；配合 `speakerFilterEpoch` 触发同步更新。
  final String? speakerFilter;
  final int speakerFilterEpoch;

  /// 若上层已缓存检索引擎，可直接复用避免重复加载。
  final StorySearchEngine? engine;
  final Future<StorySearchEngine> Function()? engineLoader;
  final ValueChanged<StorySearchEngine>? onEngineReady;
  final LoreExtraSearchEngine? extraEngine;
  final Future<LoreExtraSearchEngine?> Function()? extraEngineLoader;
  final ValueChanged<LoreExtraSearchEngine>? onExtraEngineReady;
  final ValueChanged<LoreExtraHit>? onOpenExtraHit;
  final ValueChanged<StoryFulltextStatus>? onStatusChanged;
  final CollectionsStore? collections;
  final String doctorName;

  @override
  State<StoryFulltextPanel> createState() => _StoryFulltextPanelState();
}

class _StoryFulltextPanelState extends State<StoryFulltextPanel> {
  static const _sourceOptions = <(String, String)>[
    ('all', '全部来源'),
    ('story', 'AVG 剧情'),
    ('module', '干员模组'),
    ('voice', '干员语音'),
    ('skin', '干员时装'),
    ('roguelike', '集成战略'),
  ];

  static const _groupOptions = <(String, String)>[
    ('', '全部分类'),
    ('MAINLINE', '主线'),
    ('ACTIVITY', '支线活动'),
    ('MINI_ACTIVITY', '微型故事集'),
  ];

  static const _lineTypeOptions = <(StoryLineType?, String)>[
    (null, '全部文本'),
    (StoryLineType.dialogue, '对白'),
    (StoryLineType.narration, '旁白'),
    (StoryLineType.decision, '选项'),
    (StoryLineType.subtitle, '字幕'),
  ];

  static const _sampleQueries = <String>['巴别塔', '维什戴尔', '凯尔希 源石', 'PRTS'];

  static const _pageSize = 30;
  static const _maxHitsPerStory = 20;
  static const _narrowBreakpoint = 720.0;

  StorySearchEngine? _engine;
  LoreExtraSearchEngine? _extraEngine;
  LoreExtraSearchResult? _extraResult;
  String _selectedSource = 'all';
  Object? _loadError;
  bool _loadingEngine = true;
  bool _searching = false;
  StorySearchResult? _result;
  String _selectedGroup = '';
  StoryLineType? _selectedLineType;
  StorySearchSort _sort = StorySearchSort.relevance;
  bool _userSelectedSort = false;
  final TextEditingController _speakerController = TextEditingController();
  String _speakerFilter = '';
  int _visibleStories = _pageSize;
  bool _filtersExpanded = false;
  final Set<int> _expandedStories = {};
  Timer? _debounce;
  int _searchEpoch = 0;
  StorySearchCancelToken? _activeCancelToken;
  StoryFulltextStatus? _lastReportedStatus;

  @override
  void initState() {
    super.initState();
    if (widget.personId != null && widget.personId!.isNotEmpty) {
      _sort = StorySearchSort.storyOrder;
    }
    if (widget.speakerFilter != null && widget.speakerFilter!.isNotEmpty) {
      _speakerFilter = widget.speakerFilter!;
      _speakerController.text = _speakerFilter;
    }
    if (widget.extraEngine != null) {
      _extraEngine = widget.extraEngine;
    } else if (widget.extraEngineLoader != null ||
        (widget.engine == null && widget.engineLoader == null)) {
      unawaited(_initExtraEngine());
    }
    if (widget.engine != null) {
      _engine = widget.engine;
      _loadingEngine = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (widget.query.trim().isNotEmpty || _hasActiveFilters) {
          _runSearch();
        } else {
          _reportStatus();
        }
      });
    } else {
      _initEngine();
    }
  }

  @override
  void didUpdateWidget(StoryFulltextPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.engine != null && widget.engine != _engine) {
      _engine = widget.engine;
      _loadingEngine = false;
      _loadError = null;
    }
    if (widget.extraEngine != null && widget.extraEngine != _extraEngine) {
      _extraEngine = widget.extraEngine;
    }
    var needImmediateSearch = false;
    var needDebouncedSearch = false;

    if (oldWidget.personId != widget.personId) {
      _visibleStories = _pageSize;
      _expandedStories.clear();
      if (widget.personId != null && widget.personId!.isNotEmpty) {
        _sort = StorySearchSort.storyOrder;
        _userSelectedSort = false;
      } else if (!_userSelectedSort) {
        _sort = StorySearchSort.relevance;
      }
      needImmediateSearch = true;
    }

    if (oldWidget.speakerFilterEpoch != widget.speakerFilterEpoch) {
      final incoming = widget.speakerFilter ?? '';
      if (_speakerFilter != incoming) {
        _speakerFilter = incoming;
        _speakerController.text = incoming;
        _visibleStories = _pageSize;
        _expandedStories.clear();
        needImmediateSearch = true;
      }
    }

    if (oldWidget.query != widget.query) {
      _visibleStories = _pageSize;
      _expandedStories.clear();
      if (!needImmediateSearch) {
        needDebouncedSearch = true;
      }
    }

    if (needImmediateSearch) {
      _runSearch();
    } else if (needDebouncedSearch) {
      _scheduleSearch();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _activeCancelToken?.cancel();
    _speakerController.dispose();
    super.dispose();
  }

  Future<void> _initExtraEngine() async {
    try {
      final loader = widget.extraEngineLoader ?? LoreExtraSearchEngine.open;
      final extra = await loader();
      if (!mounted || extra == null) return;
      setState(() => _extraEngine = extra);
      widget.onExtraEngineReady?.call(extra);
      if (widget.query.trim().isNotEmpty || _hasActiveFilters) {
        _runExtraSearchOnly();
      }
    } catch (_) {
      // 扩展档案索引缺失时保持原有 AVG 全文检索可用。
    }
  }

  void _runExtraSearchOnly() {
    final extra = _extraEngine;
    if (extra == null || _selectedSource == 'story') {
      if (_extraResult != null) {
        setState(() => _extraResult = null);
        _reportStatus();
      }
      return;
    }
    final raw = widget.query.trim();
    final hasPerson = widget.personId != null && widget.personId!.isNotEmpty;
    if (raw.isEmpty && !hasPerson) {
      if (_extraResult != null) {
        setState(() => _extraResult = null);
        _reportStatus();
      }
      return;
    }
    final parsedSource = LoreExtraSourceType.tryParse(_selectedSource);
    final res = extra.search(
      LoreExtraSearchQuery(
        rawQuery: raw,
        sourceTypes: parsedSource == null ? const {} : {parsedSource},
        personId: widget.personId,
        limit: 40,
      ),
    );
    if (!mounted) return;
    setState(() => _extraResult = res);
    _reportStatus();
  }

  void _reportStatus() {
    final callback = widget.onStatusChanged;
    if (callback == null) return;
    final result = _result;
    final extraCount = _selectedSource == 'story'
        ? null
        : _extraResult?.totalMatches;
    final status = StoryFulltextStatus(
      loadingEngine: _loadingEngine,
      searching: _searching,
      matchedStories: result == null || result.diagnostics.notice != null
          ? null
          : (_selectedSource != 'all' && _selectedSource != 'story'
                ? 0
                : result.diagnostics.matchedStories),
      matchedLines: result == null || result.diagnostics.notice != null
          ? null
          : (_selectedSource != 'all' && _selectedSource != 'story'
                ? 0
                : result.diagnostics.matchedLines),
      matchedExtra: extraCount,
      hasNotice:
          result?.diagnostics.notice != null &&
          (extraCount == null || extraCount == 0),
      loadError: _loadError,
    );
    if (status == _lastReportedStatus) return;
    _lastReportedStatus = status;
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onStatusChanged?.call(status);
      });
    } else {
      callback(status);
    }
  }

  Future<void> _initEngine() async {
    setState(() {
      _loadingEngine = true;
      _loadError = null;
    });
    _reportStatus();
    try {
      final loader =
          widget.engineLoader ??
          () => StorySearchEngine.open(AssetBundleStoryIndexReader());
      final engine = await loader();
      if (!mounted) return;
      setState(() {
        _engine = engine;
        _loadingEngine = false;
      });
      widget.onEngineReady?.call(engine);
      if (widget.query.trim().isNotEmpty || _hasActiveFilters) {
        _runSearch();
      } else {
        _reportStatus();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadError = error;
        _loadingEngine = false;
      });
      _reportStatus();
    }
  }

  bool get _hasActiveFilters =>
      _selectedGroup.isNotEmpty ||
      _selectedLineType != null ||
      _speakerFilter.trim().isNotEmpty ||
      (widget.personId != null && widget.personId!.isNotEmpty);

  int get _activeFilterCount {
    var count = 0;
    if (_selectedSource != 'all') count++;
    if (_selectedGroup.isNotEmpty) count++;
    if (_selectedLineType != null) count++;
    if (_speakerFilter.trim().isNotEmpty) count++;
    return count;
  }

  void _scheduleSearch() {
    _debounce?.cancel();
    _activeCancelToken?.cancel();
    final raw = widget.query.trim();
    if (raw.isEmpty && !_hasActiveFilters) {
      if (mounted) {
        setState(() {
          _searching = false;
          _result = null;
          _extraResult = null;
        });
        _reportStatus();
      }
      return;
    }
    if (mounted && !_searching) {
      setState(() => _searching = true);
      _reportStatus();
    }
    _debounce = Timer(const Duration(milliseconds: 220), _runSearch);
  }

  Future<void> _runSearch() async {
    _debounce?.cancel();
    _activeCancelToken?.cancel();
    final engine = _engine;
    if (engine == null) return;
    final epoch = ++_searchEpoch;
    final raw = widget.query.trim();
    if (raw.isEmpty && !_hasActiveFilters) {
      if (mounted) {
        setState(() {
          _searching = false;
          _result = null;
          _extraResult = null;
        });
        _reportStatus();
      }
      return;
    }

    final extraEngine = _extraEngine;
    final includeStory = _selectedSource == 'all' || _selectedSource == 'story';
    final includeExtra = extraEngine != null && _selectedSource != 'story';
    LoreExtraSearchResult? nextExtra;
    if (includeExtra) {
      final parsedSource = LoreExtraSourceType.tryParse(_selectedSource);
      nextExtra = extraEngine.search(
        LoreExtraSearchQuery(
          rawQuery: raw,
          sourceTypes: parsedSource == null ? const {} : {parsedSource},
          personId: widget.personId,
          limit: 40,
        ),
      );
    }

    if (!includeStory) {
      if (!mounted || epoch != _searchEpoch) return;
      setState(() {
        _searching = false;
        _result = null;
        _extraResult = nextExtra;
      });
      _reportStatus();
      return;
    }

    final cancelToken = StorySearchCancelToken();
    _activeCancelToken = cancelToken;
    if (mounted && !_searching) {
      setState(() => _searching = true);
      _reportStatus();
    }
    final result = await engine.search(
      StorySearchQuery(
        rawQuery: raw,
        groupTypes: _selectedGroup.isEmpty ? const {} : {_selectedGroup},
        personId: widget.personId,
        speakerContains: _speakerFilter.trim().isEmpty
            ? null
            : _speakerFilter.trim(),
        lineTypes: _selectedLineType == null ? const {} : {_selectedLineType!},
        sort: _sort,
        // 一次拉回全部分组缓存于本地，翻页纯内存切片不再重复检索。
        maxStories: 0,
        maxHitsPerStory: _maxHitsPerStory,
        contextRadius: 1,
      ),
      cancelToken: cancelToken,
    );
    if (!mounted || epoch != _searchEpoch || result.cancelled) return;
    setState(() {
      _searching = false;
      _result = result;
      _extraResult = nextExtra;
    });
    _reportStatus();
  }

  void _toggleSort() {
    final nextSort = _sort == StorySearchSort.relevance
        ? StorySearchSort.storyOrder
        : StorySearchSort.relevance;
    setState(() {
      _sort = nextSort;
      _userSelectedSort = true;
      _visibleStories = _pageSize;
      final current = _result;
      if (current != null && current.groups.length > 1) {
        final resorted = List<StorySearchGroup>.of(current.groups);
        if (nextSort == StorySearchSort.relevance) {
          resorted.sort((a, b) {
            final scoreCmp = b.score.compareTo(a.score);
            if (scoreCmp != 0) return scoreCmp;
            return a.story.storyId.compareTo(b.story.storyId);
          });
        } else {
          resorted.sort((a, b) => a.story.storyId.compareTo(b.story.storyId));
        }
        _result = StorySearchResult(
          groups: resorted,
          terms: current.terms,
          hasMore: current.hasMore,
          diagnostics: current.diagnostics,
        );
      }
    });
    if (_result == null &&
        (widget.query.trim().isNotEmpty || _hasActiveFilters)) {
      _runSearch();
    }
  }

  String _storySourceLabel(IndexedStoryMeta story) => story.chapter.isEmpty
      ? story.displayTitle
      : '${story.chapter} · ${story.displayTitle}';

  QuoteLine _quoteLineFromHit(StoryLineHit hit) => QuoteLine(
    commandIndex: hit.line.commandIndex,
    line: hit.line.line,
    type: hit.line.type.name,
    speaker: hit.rawSpeaker,
    text: hit.line.text,
  );

  Future<void> _copyHitQuote(IndexedStoryMeta story, StoryLineHit hit) async {
    final prefix = _storySourceLabel(story);
    final speaker = hit.rawSpeaker.isEmpty ? '' : '${hit.rawSpeaker}：';
    final quote = '【$prefix】\n$speaker${hit.line.text}';
    await Clipboard.setData(ClipboardData(text: quote));
    if (mounted) {
      AkToast.show(context, '已复制台词与出处', tone: AkToastTone.success);
    }
  }

  Future<void> _copyStorySource(IndexedStoryMeta story) async {
    await Clipboard.setData(ClipboardData(text: _storySourceLabel(story)));
    if (mounted) {
      AkToast.show(context, '已复制幕次出处', tone: AkToastTone.success);
    }
  }

  Future<void> _replayHit(IndexedStoryMeta story, StoryLineHit hit) =>
      widget.onReplay(
        StoryLineReplayTarget(
          storyPath: story.path,
          storyTitle: story.displayTitle,
          scriptHash: story.scriptHash,
          commandIndex: hit.line.commandIndex,
          line: hit.line.line,
          type: hit.line.type,
          rawSpeaker: hit.rawSpeaker,
          text: hit.line.text,
        ),
      );

  Future<void> _bookmarkHit(IndexedStoryMeta story, StoryLineHit hit) async {
    final collections = widget.collections;
    if (collections == null) return;
    final result = await showQuoteEditorDialog(
      context: context,
      sourceLabel: _storySourceLabel(story),
      selectedLines: [_quoteLineFromHit(hit)],
      suggestedTags: collections.allTags,
      doctorName: widget.doctorName,
    );
    if (result == null || !mounted) return;
    try {
      await collections.saveQuote(
        storyPath: story.path,
        chapterName: story.chapter,
        storyTitle: story.displayTitle,
        scriptHash: story.scriptHash,
        lines: result.lines,
        note: result.note,
        tags: result.tags,
      );
      if (mounted) {
        AkToast.show(context, '已收藏到台词摘录本', tone: AkToastTone.success);
      }
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '摘录保存失败，请检查存储权限或稍后重试', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _shareHit(IndexedStoryMeta story, StoryLineHit hit) =>
      showQuoteShareDialog(
        context: context,
        lines: [_quoteLineFromHit(hit)],
        sourceLabel: _storySourceLabel(story),
        doctorName: widget.doctorName,
      );

  void _filterBySpeaker(String speaker) {
    final trimmed = speaker.trim();
    if (trimmed.isEmpty) return;
    _speakerController.value = TextEditingValue(
      text: trimmed,
      selection: TextSelection.collapsed(offset: trimmed.length),
    );
    setState(() {
      _speakerFilter = trimmed;
      _visibleStories = _pageSize;
      _expandedStories.clear();
    });
    _runSearch();
  }

  void _openContextSheet(
    IndexedStoryMeta story,
    StoryLineHit hit,
    List<String> highlightTerms,
  ) {
    final engine = _engine;
    if (engine == null) return;
    showStoryContextSheet(
      context: context,
      engine: engine,
      story: story,
      hit: hit,
      highlightTerms: highlightTerms,
      onReplay: widget.onReplay,
      collections: widget.collections,
      doctorName: widget.doctorName,
    );
  }

  Widget _filterBar(BuildContext context, {required bool narrow}) {
    final c = AkControlTheme.colorsOf(context);
    final hasPerson = widget.personId != null && widget.personId!.isNotEmpty;
    final showExpandedFilters = !narrow || _filtersExpanded;

    if (narrow && !showExpandedFilters && !hasPerson) {
      return const SizedBox.shrink();
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border(bottom: BorderSide(color: c.borderSubtle)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (hasPerson) ...[
            Row(
              children: [
                Flexible(
                  child: AkTag(
                    '限定人物：${widget.personName ?? widget.personId}',
                    tone: AkTagTone.accentSoft,
                    icon: Icons.person,
                  ),
                ),
                const SizedBox(width: 8),
                if (widget.onClearPerson != null)
                  AkButton(
                    key: const Key('fulltext-clear-person'),
                    variant: AkButtonVariant.ghost,
                    size: AkControlSize.xs,
                    icon: Icons.close,
                    label: '取消限定',
                    onPressed: widget.onClearPerson,
                  ),
                if (narrow && !showExpandedFilters) ...[
                  const Spacer(),
                  AkButton(
                    key: const Key('fulltext-sort-toggle'),
                    variant: AkButtonVariant.outline,
                    size: AkControlSize.xs,
                    icon: Icons.swap_vert,
                    label: _sort.label,
                    onPressed: _toggleSort,
                  ),
                ],
              ],
            ),
            if (showExpandedFilters) const SizedBox(height: 8),
          ],
          if (showExpandedFilters) ...[
            if (_extraEngine != null) ...[
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final (code, label) in _sourceOptions)
                    AkChip(
                      key: ValueKey('fulltext-source-$code'),
                      label: label,
                      selected: _selectedSource == code,
                      onTap: () {
                        if (_selectedSource == code) return;
                        setState(() {
                          _selectedSource = code;
                          _visibleStories = _pageSize;
                        });
                        _runSearch();
                      },
                    ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            if (_selectedSource == 'all' || _selectedSource == 'story') ...[
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final (code, label) in _groupOptions)
                    AkButton(
                      key: ValueKey(
                        'fulltext-group-${code.isEmpty ? 'all' : code}',
                      ),
                      variant: _selectedGroup == code
                          ? AkButtonVariant.primary
                          : AkButtonVariant.outline,
                      size: AkControlSize.xs,
                      label: label,
                      onPressed: () {
                        if (_selectedGroup == code) return;
                        setState(() {
                          _selectedGroup = code;
                          _visibleStories = _pageSize;
                        });
                        _runSearch();
                      },
                    ),
                  Container(width: 1, height: 16, color: c.border),
                  for (final (type, label) in _lineTypeOptions)
                    AkButton(
                      key: ValueKey('fulltext-type-${type?.name ?? 'all'}'),
                      variant: _selectedLineType == type
                          ? AkButtonVariant.primary
                          : AkButtonVariant.ghost,
                      size: AkControlSize.xs,
                      label: label,
                      onPressed: () {
                        if (_selectedLineType == type) return;
                        setState(() {
                          _selectedLineType = type;
                          _visibleStories = _pageSize;
                        });
                        _runSearch();
                      },
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: AkInput(
                      key: const Key('fulltext-speaker-filter'),
                      controller: _speakerController,
                      compact: true,
                      prefixIcon: Icons.person_outline,
                      hintText: '按说话人筛选（可选，如 凯尔希 / 阿米娅）',
                      suffix: _speakerFilter.isEmpty
                          ? null
                          : AkIconButton(
                              size: AkControlSize.xs,
                              tooltip: '清除说话人筛选',
                              icon: Icons.close,
                              onPressed: () {
                                _speakerController.clear();
                                setState(() {
                                  _speakerFilter = '';
                                  _visibleStories = _pageSize;
                                });
                                _runSearch();
                              },
                            ),
                      onChanged: (value) {
                        setState(() {
                          _speakerFilter = value;
                          _visibleStories = _pageSize;
                        });
                        _scheduleSearch();
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  AkButton(
                    key: const Key('fulltext-sort-toggle'),
                    variant: AkButtonVariant.outline,
                    size: AkControlSize.sm,
                    icon: Icons.swap_vert,
                    label: _sort.label,
                    onPressed: _toggleSort,
                  ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _idleGuide(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final storyCount = _engine?.meta.stories.length ?? 0;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: c.bgSurface,
              border: Border.all(color: c.border),
              borderRadius: AkRadius.none,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Icon(Icons.manage_search, size: 18, color: c.accent),
                    const SizedBox(width: 8),
                    Text(
                      '全量剧情台词检索',
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.md,
                        fontWeight: FontWeight.w700,
                        color: c.fg,
                      ),
                    ),
                    const Spacer(),
                    AkTag('已索引 $storyCount 幕', tone: AkTagTone.accentSoft),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  '支持检索对白、旁白、博士选项与字幕原文。多个词以空格分隔表示同时包含，引号表示精确短语，词前加 - 表示排除。',
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.sm,
                    color: c.fgSecondary,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  '示例检索',
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.xs,
                    fontWeight: FontWeight.w700,
                    color: c.fgMuted,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final sample in _sampleQueries)
                      AkButton(
                        variant: AkButtonVariant.outline,
                        size: AkControlSize.xs,
                        label: sample,
                        onPressed: () => widget.onQuerySuggestionTap(sample),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _groupCard(
    BuildContext context,
    StorySearchGroup group,
    List<String> highlightTerms,
  ) {
    final c = AkControlTheme.colorsOf(context);
    final story = group.story;
    final expanded = _expandedStories.contains(story.storyId);
    final visibleHits = expanded ? group.hits : group.hits.take(3).toList();
    final hasHidden = !expanded && group.hits.length > 3;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border.all(color: c.border),
        borderRadius: AkRadius.none,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AkContextMenuRegion<String>(
            key: ValueKey('fulltext-group-context-${story.storyId}'),
            enableLongPress: true,
            itemBuilder: (context, _) => [
              AkMenuEntry.header(story.displayTitle),
              if (group.hits.length > 3)
                AkMenuEntry(
                  value: 'toggle_expand',
                  icon: expanded ? Icons.unfold_less : Icons.unfold_more,
                  label: expanded
                      ? '收起其余命中'
                      : '展开其余 ${group.hits.length - 3} 条命中',
                ),
              if (group.hits.isNotEmpty)
                const AkMenuEntry(
                  value: 'replay_first',
                  icon: Icons.play_arrow,
                  label: '从本幕首条命中回放',
                ),
              const AkMenuEntry.divider(),
              const AkMenuEntry(
                value: 'copy_source',
                icon: Icons.copy_outlined,
                label: '复制幕次出处',
              ),
            ],
            onSelected: (action) => switch (action) {
              'toggle_expand' => setState(() {
                if (!expanded) {
                  _expandedStories.add(story.storyId);
                } else {
                  _expandedStories.remove(story.storyId);
                }
              }),
              'replay_first' when group.hits.isNotEmpty => unawaited(
                _replayHit(story, group.hits.first),
              ),
              'copy_source' => unawaited(_copyStorySource(story)),
              _ => null,
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: c.bgSurface2,
                border: Border(
                  left: BorderSide(color: c.accent, width: AkSpacing.barW),
                  bottom: BorderSide(color: c.borderSubtle),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (story.chapter.isNotEmpty)
                          Text(
                            story.chapter,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: AkTypography.sans,
                              fontSize: AkTypography.xs,
                              color: c.fgMuted,
                            ),
                          ),
                        Text(
                          story.displayTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: AkTypography.sans,
                            fontSize: AkTypography.base,
                            fontWeight: FontWeight.w700,
                            color: c.fg,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  AkTag(
                    '命中 ${group.totalHitsInStory} 句',
                    tone: AkTagTone.accentSoft,
                  ),
                ],
              ),
            ),
          ),
          for (var i = 0; i < visibleHits.length; i++)
            _hitRow(
              context,
              story,
              visibleHits[i],
              highlightTerms,
              showDivider: i > 0,
            ),
          if (hasHidden)
            Container(
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: c.borderSubtle)),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: AkButton(
                  variant: AkButtonVariant.ghost,
                  size: AkControlSize.xs,
                  label: '展开本幕其余 ${group.hits.length - 3} 条命中',
                  onPressed: () =>
                      setState(() => _expandedStories.add(story.storyId)),
                ),
              ),
            ),
          if (!hasHidden && group.totalHitsInStory > group.hits.length)
            Container(
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: c.borderSubtle)),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Text(
                '仅显示前 ${group.hits.length} 句命中（本幕共 ${group.totalHitsInStory} 句）',
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.xs,
                  color: c.fgMuted,
                ),
              ),
            ),
        ],
      ),
    );
  }

  String _formatContextLine(IndexedLine line) {
    final speaker = _engine?.speakerNameOf(line.speakerId) ?? '';
    if (speaker.isNotEmpty) return '…$speaker：${line.text}';
    return '…${line.text}';
  }

  Widget _hitRow(
    BuildContext context,
    IndexedStoryMeta story,
    StoryLineHit hit,
    List<String> highlightTerms, {
    required bool showDivider,
  }) {
    final c = AkControlTheme.colorsOf(context);
    final contextStyle = TextStyle(
      fontFamily: AkTypography.sans,
      fontSize: AkTypography.xs,
      color: c.fgMuted,
      height: 1.4,
    );
    return AkContextMenuRegion<String>(
      key: ValueKey('fulltext-hit-context-${story.storyId}-${hit.lineIndex}'),
      enableLongPress: true,
      itemBuilder: (context, _) => [
        AkMenuEntry.header(hit.rawSpeaker.isEmpty ? '命中台词' : hit.rawSpeaker),
        const AkMenuEntry(
          value: 'context',
          icon: Icons.subject_outlined,
          label: '查看前后上下文',
        ),
        const AkMenuEntry(
          value: 'replay',
          icon: Icons.play_arrow,
          label: '从此处回放',
        ),
        if (widget.collections != null)
          const AkMenuEntry(
            value: 'bookmark',
            icon: Icons.bookmark_add_outlined,
            label: '收藏到摘录本…',
          ),
        const AkMenuEntry(
          value: 'share',
          icon: Icons.image_outlined,
          label: '生成分享图…',
        ),
        const AkMenuEntry.divider(),
        const AkMenuEntry(
          value: 'copy',
          icon: Icons.copy_outlined,
          label: '复制台词与出处',
        ),
        if (hit.rawSpeaker.isNotEmpty)
          AkMenuEntry(
            value: 'filter_speaker',
            icon: Icons.person_search_outlined,
            label: '按说话人「${hit.rawSpeaker}」筛选',
          ),
      ],
      onSelected: (action) => switch (action) {
        'context' => _openContextSheet(story, hit, highlightTerms),
        'replay' => unawaited(_replayHit(story, hit)),
        'bookmark' => unawaited(_bookmarkHit(story, hit)),
        'share' => unawaited(_shareHit(story, hit)),
        'copy' => unawaited(_copyHitQuote(story, hit)),
        'filter_speaker' => _filterBySpeaker(hit.rawSpeaker),
        _ => null,
      },
      child: InkWell(
        onTap: () => _openContextSheet(story, hit, highlightTerms),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            border: showDivider
                ? Border(top: BorderSide(color: c.borderSubtle))
                : null,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (hit.rawSpeaker.isNotEmpty) ...[
                          AkTag(hit.rawSpeaker, tone: AkTagTone.subtle),
                          const SizedBox(width: 6),
                        ],
                        if (hit.line.type != StoryLineType.dialogue)
                          AkTag(hit.line.type.label, tone: AkTagTone.outline),
                        const Spacer(),
                        Text(
                          '第 ${hit.line.line} 行',
                          style: TextStyle(
                            fontFamily: AkTypography.bender,
                            fontSize: AkTypography.xs,
                            color: c.fgMuted,
                          ),
                        ),
                      ],
                    ),
                    if (hit.contextBefore.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      for (final ctx in hit.contextBefore)
                        Text(
                          _formatContextLine(ctx),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: contextStyle,
                        ),
                    ],
                    const SizedBox(height: 4),
                    _HighlightedText(
                      text: hit.line.text,
                      terms: highlightTerms,
                      baseStyle: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.sm,
                        color: c.fg,
                        height: 1.5,
                      ),
                      highlightBg: c.accentSubtle,
                      highlightFg: c.accent,
                    ),
                    if (hit.contextAfter.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      for (final ctx in hit.contextAfter)
                        Text(
                          _formatContextLine(ctx),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: contextStyle,
                        ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 4),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AkIconButton(
                    size: AkControlSize.xs,
                    tooltip: '复制台词',
                    icon: Icons.copy_outlined,
                    onPressed: () => _copyHitQuote(story, hit),
                  ),
                  const SizedBox(height: 2),
                  Icon(Icons.chevron_right, size: 16, color: c.fgMuted),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _extraHitCard(BuildContext context, LoreExtraHit hit) {
    final c = AkControlTheme.colorsOf(context);
    final doc = hit.doc;
    final ownerLabel = doc.source == LoreExtraSourceType.roguelike
        ? doc.topicName
        : doc.personName;
    final sourceSummary = [
      ownerLabel,
      doc.title,
      if (doc.subtitle.isNotEmpty) doc.subtitle,
    ].where((s) => s.isNotEmpty).join(' · ');
    return Container(
      key: ValueKey('fulltext-extra-${doc.source.code}-${doc.entryId}'),
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border.all(color: c.border),
      ),
      child: InkWell(
        onTap: widget.onOpenExtraHit == null
            ? null
            : () => widget.onOpenExtraHit!(hit),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        AkTag(doc.source.label, tone: AkTagTone.accentSoft),
                        if (ownerLabel.isNotEmpty)
                          AkTag(ownerLabel, tone: AkTagTone.subtle),
                        if (doc.subtitle.isNotEmpty)
                          AkTag(doc.subtitle, tone: AkTagTone.outline),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      doc.title,
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.base,
                        fontWeight: FontWeight.w700,
                        color: c.fg,
                      ),
                    ),
                    const SizedBox(height: 4),
                    _HighlightedText(
                      text: hit.excerpt,
                      terms: hit.matchedTerms,
                      baseStyle: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.sm,
                        color: c.fgSecondary,
                        height: 1.5,
                      ),
                      highlightBg: c.accentSubtle,
                      highlightFg: c.accent,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AkIconButton(
                    size: AkControlSize.xs,
                    tooltip: '复制出处',
                    icon: Icons.copy_outlined,
                    onPressed: () async {
                      await Clipboard.setData(
                        ClipboardData(text: '【$sourceSummary】\n${doc.text}'),
                      );
                      if (context.mounted) {
                        AkToast.show(
                          context,
                          '已复制内容与出处',
                          tone: AkToastTone.success,
                        );
                      }
                    },
                  ),
                  if (widget.onOpenExtraHit != null) ...[
                    const SizedBox(height: 2),
                    Icon(Icons.chevron_right, size: 16, color: c.fgMuted),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    if (_loadingEngine) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: AkNotice(text: '正在加载全量剧情索引…', tone: AkNoticeTone.info),
        ),
      );
    }
    if (_loadError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: AkEmpty(
            icon: Icons.error_outline,
            title: '全文索引加载失败',
            message: '$_loadError',
            action: AkButton(
              variant: AkButtonVariant.primary,
              size: AkControlSize.sm,
              label: '重试',
              onPressed: _initEngine,
            ),
          ),
        ),
      );
    }

    final result = _result;
    final extraResult = _extraResult;
    final allGroups = result?.groups ?? const <StorySearchGroup>[];
    final extraHits = extraResult?.hits ?? const <LoreExtraHit>[];
    final shownCount = _visibleStories.clamp(0, allGroups.length);
    final hasMoreLocal = shownCount < allGroups.length;
    final filterCount = _activeFilterCount;
    final hasAnyResult = result != null || extraResult != null;
    final totalExtraMatches = extraResult?.totalMatches ?? 0;

    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < _narrowBreakpoint;
        final statusTextParts = <String>[
          if (result != null && result.diagnostics.notice == null)
            '命中 ${result.diagnostics.matchedStories} 幕 · 共 ${result.diagnostics.matchedLines} 句'
                '（${(result.diagnostics.elapsedMicros / 1000).toStringAsFixed(1)} ms）',
          if (extraResult != null && totalExtraMatches > 0)
            '扩展档案 $totalExtraMatches 条',
        ];
        final showExtraSectionHeader =
            allGroups.isNotEmpty && extraHits.isNotEmpty;
        final totalListItems =
            shownCount +
            (hasMoreLocal ? 1 : 0) +
            (showExtraSectionHeader ? 1 : 0) +
            extraHits.length;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _filterBar(context, narrow: narrow),
            if (result != null &&
                result.diagnostics.notice != null &&
                extraHits.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                child: AkNotice(
                  text: result.diagnostics.notice!,
                  tone: AkNoticeTone.warning,
                ),
              ),
            if (statusTextParts.isNotEmpty || narrow)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 6,
                ),
                color: c.bgCanvas,
                child: Row(
                  children: [
                    if (statusTextParts.isNotEmpty)
                      Flexible(
                        child: Text(
                          statusTextParts.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: AkTypography.bender,
                            fontSize: AkTypography.xs,
                            color: c.fgMuted,
                          ),
                        ),
                      )
                    else
                      const Spacer(),
                    if (statusTextParts.isNotEmpty) const Spacer(),
                    if (_searching) ...[
                      Text(
                        '检索中…',
                        style: TextStyle(
                          fontFamily: AkTypography.sans,
                          fontSize: AkTypography.xs,
                          color: c.accent,
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    if (narrow)
                      AkButton(
                        key: const Key('fulltext-filter-toggle'),
                        variant: _filtersExpanded || filterCount > 0
                            ? AkButtonVariant.primary
                            : AkButtonVariant.outline,
                        size: AkControlSize.xs,
                        icon: Icons.tune,
                        label: filterCount > 0 ? '筛选 · $filterCount' : '筛选',
                        onPressed: () => setState(
                          () => _filtersExpanded = !_filtersExpanded,
                        ),
                      ),
                  ],
                ),
              ),
            Expanded(
              child: !hasAnyResult
                  ? _idleGuide(context)
                  : (allGroups.isEmpty && extraHits.isEmpty)
                  ? Center(
                      child: AkEmpty(
                        icon: Icons.search_off,
                        title: '未找到匹配的档案文本',
                        message: '尝试缩短关键词、更换同义词或清除筛选条件。',
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                      itemCount: totalListItems,
                      itemBuilder: (context, index) {
                        if (index < shownCount) {
                          return _groupCard(
                            context,
                            allGroups[index],
                            result!.terms.includes,
                          );
                        }
                        var offset = index - shownCount;
                        if (hasMoreLocal) {
                          if (offset == 0) {
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Center(
                                child: AkButton(
                                  key: const Key('fulltext-load-more'),
                                  variant: AkButtonVariant.outline,
                                  size: AkControlSize.sm,
                                  label:
                                      '加载更多幕次（已显示 $shownCount / ${allGroups.length}）',
                                  onPressed: () {
                                    setState(
                                      () => _visibleStories += _pageSize,
                                    );
                                  },
                                ),
                              ),
                            );
                          }
                          offset--;
                        }
                        if (showExtraSectionHeader) {
                          if (offset == 0) {
                            return Padding(
                              padding: const EdgeInsets.fromLTRB(0, 12, 0, 8),
                              child: Row(
                                children: [
                                  Text(
                                    '扩展档案命中',
                                    style: TextStyle(
                                      fontFamily: AkTypography.sans,
                                      fontSize: AkTypography.sm,
                                      fontWeight: FontWeight.w700,
                                      color: c.fgSecondary,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  AkTag(
                                    '$totalExtraMatches 条',
                                    tone: AkTagTone.accentSoft,
                                  ),
                                ],
                              ),
                            );
                          }
                          offset--;
                        }
                        return _extraHitCard(context, extraHits[offset]);
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

/// 展示命中台词的前后上下文，并提供复制引用、收藏摘录、生成分享图与从此处回放。
Future<void> showStoryContextSheet({
  required BuildContext context,
  required StorySearchEngine engine,
  required IndexedStoryMeta story,
  required StoryLineHit hit,
  required List<String> highlightTerms,
  required Future<void> Function(StoryLineReplayTarget target) onReplay,
  CollectionsStore? collections,
  String doctorName = '博士',
}) {
  return showAkBottomSheet<void>(
    context: context,
    builder: (sheetContext) => _StoryContextSheet(
      engine: engine,
      story: story,
      hit: hit,
      highlightTerms: highlightTerms,
      onReplay: onReplay,
      collections: collections,
      doctorName: doctorName,
    ),
  );
}

class _StoryContextSheet extends StatefulWidget {
  const _StoryContextSheet({
    required this.engine,
    required this.story,
    required this.hit,
    required this.highlightTerms,
    required this.onReplay,
    this.collections,
    this.doctorName = '博士',
  });

  final StorySearchEngine engine;
  final IndexedStoryMeta story;
  final StoryLineHit hit;
  final List<String> highlightTerms;
  final Future<void> Function(StoryLineReplayTarget target) onReplay;
  final CollectionsStore? collections;
  final String doctorName;

  @override
  State<_StoryContextSheet> createState() => _StoryContextSheetState();
}

class _StoryContextSheetState extends State<_StoryContextSheet> {
  IndexedStoryBlock? _block;
  bool _loading = true;
  late final Set<int> _selectedLineIndices = {widget.hit.lineIndex};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final block = await widget.engine.loadStory(widget.story.storyId);
    if (!mounted) return;
    setState(() {
      _block = block;
      _loading = false;
    });
  }

  String get _sourceLabel => widget.story.chapter.isEmpty
      ? widget.story.displayTitle
      : '${widget.story.chapter} · ${widget.story.displayTitle}';

  QuoteLine _toQuoteLine(IndexedLine item) => QuoteLine(
    commandIndex: item.commandIndex,
    line: item.line,
    type: item.type.name,
    speaker: widget.engine.speakerNameOf(item.speakerId),
    text: item.text,
  );

  List<QuoteLine> _selectedQuoteLines() {
    final lines = _block?.lines;
    if (lines == null || lines.isEmpty) {
      return [_toQuoteLine(widget.hit.line)];
    }
    final indices = _selectedLineIndices.toList()..sort();
    final picked = <QuoteLine>[
      for (final idx in indices)
        if (idx >= 0 && idx < lines.length) _toQuoteLine(lines[idx]),
    ];
    return picked.isEmpty ? [_toQuoteLine(widget.hit.line)] : picked;
  }

  void _toggleLineSelection(int idx) {
    setState(() {
      if (_selectedLineIndices.contains(idx)) {
        if (_selectedLineIndices.length > 1) {
          _selectedLineIndices.remove(idx);
        }
      } else if (_selectedLineIndices.length < QuoteBookmark.maxLinesPerQuote) {
        _selectedLineIndices.add(idx);
      }
    });
  }

  Future<void> _copyQuote([List<QuoteLine>? overrideLines]) async {
    final picked = overrideLines ?? _selectedQuoteLines();
    final buffer = StringBuffer('【$_sourceLabel】\n');
    for (final item in picked) {
      final speaker = StoryEngine.replaceNickname(
        item.speaker,
        widget.doctorName,
      ).trim();
      final text = StoryEngine.replaceNickname(item.text, widget.doctorName);
      buffer.writeln(speaker.isEmpty ? text : '$speaker：$text');
    }
    await Clipboard.setData(ClipboardData(text: buffer.toString().trimRight()));
    if (mounted) {
      AkToast.show(context, '已复制台词与出处', tone: AkToastTone.success);
    }
  }

  Future<void> _bookmarkSelected({
    List<QuoteLine>? overrideLines,
    Set<int>? overrideIndices,
  }) async {
    final collections = widget.collections;
    if (collections == null) return;
    final lines = _block?.lines ?? const <IndexedLine>[];
    final center = widget.hit.lineIndex;
    final start = (center - 6).clamp(0, lines.length);
    final end = (center + 7).clamp(0, lines.length);
    final candidates = [
      for (var i = start; i < end; i++) _toQuoteLine(lines[i]),
    ];
    final targetIndices = overrideIndices ?? _selectedLineIndices;
    final initialSelected = {
      for (final idx in targetIndices)
        if (idx >= start && idx < end) idx - start,
    };
    final result = await showQuoteEditorDialog(
      context: context,
      sourceLabel: _sourceLabel,
      selectedLines: overrideLines ?? _selectedQuoteLines(),
      candidateLines: candidates.isEmpty ? null : candidates,
      initialSelectedIndices: initialSelected.isEmpty ? null : initialSelected,
      suggestedTags: collections.allTags,
      doctorName: widget.doctorName,
    );
    if (result == null || !mounted) return;
    try {
      await collections.saveQuote(
        storyPath: widget.story.path,
        chapterName: widget.story.chapter,
        storyTitle: widget.story.displayTitle,
        scriptHash: widget.story.scriptHash,
        lines: result.lines,
        note: result.note,
        tags: result.tags,
      );
      if (mounted) {
        AkToast.show(context, '已收藏到台词摘录本', tone: AkToastTone.success);
      }
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '摘录保存失败，请检查存储权限或稍后重试', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _shareSelected() async {
    await showQuoteShareDialog(
      context: context,
      lines: _selectedQuoteLines(),
      sourceLabel: _sourceLabel,
      doctorName: widget.doctorName,
    );
  }

  void _triggerReplay([IndexedLine? lineOverride]) {
    final targetLine = lineOverride ?? widget.hit.line;
    final rawSpeaker = lineOverride == null
        ? widget.hit.rawSpeaker
        : widget.engine.speakerNameOf(lineOverride.speakerId);
    final target = StoryLineReplayTarget(
      storyPath: widget.story.path,
      storyTitle: widget.story.displayTitle,
      scriptHash: widget.story.scriptHash,
      commandIndex: targetLine.commandIndex,
      line: targetLine.line,
      type: targetLine.type,
      rawSpeaker: rawSpeaker,
      text: targetLine.text,
    );
    Navigator.of(context).pop();
    widget.onReplay(target);
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final lines = _block?.lines ?? const <IndexedLine>[];
    final center = widget.hit.lineIndex;
    final start = (center - 6).clamp(0, lines.length);
    final end = (center + 7).clamp(0, lines.length);

    return AkBottomSheet(
      title: _sourceLabel,
      trailing: AkIconButton(
        size: AkControlSize.xs,
        tooltip: '关闭',
        icon: Icons.close,
        onPressed: () => Navigator.of(context).pop(),
      ),
      padding: EdgeInsets.zero,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!_loading && lines.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
              child: Text(
                '轻点上下文可多选段落（已选 ${_selectedLineIndices.length} 句，用于收藏、复制或分享图）',
                style: TextStyle(fontSize: AkTypography.xs, color: c.fgMuted),
              ),
            ),
          Flexible(
            child: _loading
                ? const Padding(
                    padding: EdgeInsets.all(24),
                    child: AkNotice(text: '正在读取上下文…', tone: AkNoticeTone.info),
                  )
                : ListView.builder(
                    shrinkWrap: true,
                    padding: const EdgeInsets.all(14),
                    itemCount: end - start,
                    itemBuilder: (context, offset) {
                      final idx = start + offset;
                      final item = lines[idx];
                      final isTarget = idx == center;
                      final isSelected = _selectedLineIndices.contains(idx);
                      final speaker = StoryEngine.replaceNickname(
                        widget.engine.speakerNameOf(item.speakerId),
                        widget.doctorName,
                      );
                      final displayText = StoryEngine.replaceNickname(
                        item.text,
                        widget.doctorName,
                      );
                      final multiActive =
                          isSelected && _selectedLineIndices.length > 1;
                      return AkContextMenuRegion<String>(
                        key: ValueKey('context-line-menu-$idx'),
                        enableLongPress: true,
                        itemBuilder: (context, _) => [
                          AkMenuEntry.header(
                            speaker.isNotEmpty
                                ? speaker
                                : '[${item.type.label}]',
                          ),
                          const AkMenuEntry(
                            value: 'replay_line',
                            icon: Icons.play_arrow,
                            label: '从这一句回放',
                          ),
                          AkMenuEntry(
                            value: 'toggle_select',
                            icon: isSelected
                                ? Icons.check_box_outline_blank
                                : Icons.check_box_outlined,
                            label: isSelected ? '取消选中此句' : '加入多选',
                            enabled: isSelected
                                ? _selectedLineIndices.length > 1
                                : _selectedLineIndices.length <
                                      QuoteBookmark.maxLinesPerQuote,
                          ),
                          if (!isSelected || _selectedLineIndices.length > 1)
                            const AkMenuEntry(
                              value: 'select_only',
                              icon: Icons.radio_button_checked,
                              label: '仅选中此句',
                            ),
                          const AkMenuEntry.divider(),
                          AkMenuEntry(
                            value: 'copy',
                            icon: Icons.copy_outlined,
                            label: multiActive
                                ? '复制已选 ${_selectedLineIndices.length} 句'
                                : '复制此句与出处',
                          ),
                          if (widget.collections != null)
                            AkMenuEntry(
                              value: 'bookmark',
                              icon: Icons.bookmark_add_outlined,
                              label: multiActive
                                  ? '收藏已选 ${_selectedLineIndices.length} 句…'
                                  : '收藏此句…',
                            ),
                        ],
                        onSelected: (action) => switch (action) {
                          'replay_line' => _triggerReplay(item),
                          'toggle_select' => _toggleLineSelection(idx),
                          'select_only' => setState(() {
                            _selectedLineIndices
                              ..clear()
                              ..add(idx);
                          }),
                          'copy' => unawaited(
                            multiActive
                                ? _copyQuote()
                                : _copyQuote([_toQuoteLine(item)]),
                          ),
                          'bookmark' => unawaited(
                            multiActive
                                ? _bookmarkSelected()
                                : _bookmarkSelected(
                                    overrideLines: [_toQuoteLine(item)],
                                    overrideIndices: {idx},
                                  ),
                          ),
                          _ => null,
                        },
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _toggleLineSelection(idx),
                          child: Container(
                            margin: const EdgeInsets.only(bottom: 6),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: isSelected ? c.accentSubtle : c.bgSurface2,
                              border: Border(
                                left: BorderSide(
                                  color: isSelected ? c.accent : c.border,
                                  width: isSelected ? 3 : 2,
                                ),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (speaker.isNotEmpty ||
                                    item.type != StoryLineType.dialogue)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 3),
                                    child: Text(
                                      speaker.isNotEmpty
                                          ? speaker
                                          : '[${item.type.label}]',
                                      style: TextStyle(
                                        fontFamily: AkTypography.sans,
                                        fontSize: AkTypography.xs,
                                        fontWeight: FontWeight.w700,
                                        color: isSelected
                                            ? c.accent
                                            : c.fgSecondary,
                                      ),
                                    ),
                                  ),
                                isTarget
                                    ? _HighlightedText(
                                        text: displayText,
                                        terms: widget.highlightTerms,
                                        baseStyle: TextStyle(
                                          fontFamily: AkTypography.sans,
                                          fontSize: AkTypography.sm,
                                          color: c.fg,
                                          height: 1.5,
                                        ),
                                        highlightBg: c.accentMuted,
                                        highlightFg: c.fg,
                                      )
                                    : Text(
                                        displayText,
                                        style: TextStyle(
                                          fontFamily: AkTypography.sans,
                                          fontSize: AkTypography.sm,
                                          color: isSelected
                                              ? c.fg
                                              : c.fgSecondary,
                                          height: 1.5,
                                        ),
                                      ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
            decoration: BoxDecoration(
              color: c.bgSurface2,
              border: Border(top: BorderSide(color: c.borderSubtle)),
            ),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (widget.collections != null)
                  AkButton(
                    key: const Key('context-bookmark-quote'),
                    variant: AkButtonVariant.outline,
                    size: AkControlSize.sm,
                    icon: Icons.bookmark_add_outlined,
                    label: '收藏摘录',
                    onPressed: _bookmarkSelected,
                  ),
                AkButton(
                  key: const Key('context-share-quote'),
                  variant: AkButtonVariant.outline,
                  size: AkControlSize.sm,
                  icon: Icons.image_outlined,
                  label: '分享图',
                  onPressed: _shareSelected,
                ),
                AkButton(
                  key: const Key('context-copy-quote'),
                  variant: AkButtonVariant.outline,
                  size: AkControlSize.sm,
                  icon: Icons.copy_outlined,
                  label: '复制',
                  onPressed: _copyQuote,
                ),
                AkButton(
                  key: const Key('context-replay-here'),
                  variant: AkButtonVariant.primary,
                  size: AkControlSize.sm,
                  icon: Icons.play_arrow,
                  label: '从此处回放',
                  onPressed: _triggerReplay,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HighlightedText extends StatelessWidget {
  const _HighlightedText({
    required this.text,
    required this.terms,
    required this.baseStyle,
    required this.highlightBg,
    required this.highlightFg,
  });

  final String text;
  final List<String> terms;
  final TextStyle baseStyle;
  final Color highlightBg;
  final Color highlightFg;

  @override
  Widget build(BuildContext context) {
    if (terms.isEmpty) {
      return Text(text, style: baseStyle);
    }
    final normalized = normalizeForSearch(text);
    final marks = List<bool>.filled(text.length, false);
    if (normalized.length == text.length) {
      for (final term in terms) {
        if (term.isEmpty) continue;
        var pos = 0;
        while (pos < normalized.length) {
          final found = normalized.indexOf(term, pos);
          if (found < 0) break;
          for (
            var i = found;
            i < found + term.length && i < marks.length;
            i++
          ) {
            marks[i] = true;
          }
          pos = found + term.length;
        }
      }
    }
    final spans = <TextSpan>[];
    var i = 0;
    while (i < text.length) {
      final marked = marks[i];
      final start = i;
      while (i < text.length && marks[i] == marked) {
        i++;
      }
      spans.add(
        TextSpan(
          text: text.substring(start, i),
          style: marked
              ? baseStyle.copyWith(
                  backgroundColor: highlightBg,
                  color: highlightFg,
                  fontWeight: FontWeight.w700,
                )
              : baseStyle,
        ),
      );
    }
    return RichText(text: TextSpan(children: spans));
  }
}

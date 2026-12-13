import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/collections/collections_model.dart';
import 'package:arknights_story_player/app/collections/collections_store.dart';
import 'package:arknights_story_player/app/collections/quote_editor_dialog.dart';
import 'package:arknights_story_player/app/collections/quote_share_dialog.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';

import '../data/playback_settings.dart';
import '../data/preview_cache.dart';
import '../data/story_repository.dart';
import '../ui/story_text.dart';
import 'script_avatar_resolver.dart';
import 'script_reader_builder.dart';
import 'script_reader_document.dart';

/// 剧本式纯文本纵向阅读视图，可嵌入剧场播放器内原位切换，也可由独立阅读页托管。
class ScriptReaderView extends StatefulWidget {
  const ScriptReaderView({
    super.key,
    required this.story,
    required this.settings,
    required this.onSettingsChanged,
    required this.onClose,
    required this.onJumpToTheater,
    this.initialCommandIndex,
    this.fromTheater = false,
    this.preloadedTextures = const {},
    this.avatarResolver,
    this.collections,
    this.chapterName = '',
    this.storyTitle = '',
    this.storyPath,
    this.scriptHash,
  });

  final PreparedStory story;
  final PlaybackSettings settings;
  final ValueChanged<PlaybackSettings> onSettingsChanged;

  /// 退出阅读视图：在剧场内切入时回到剧场当前位置，独立阅读页时返回上一页。
  final VoidCallback onClose;

  /// 点击「从此播放」或双击句子时切回剧场从目标位置播放。
  final Future<void> Function(ScriptJumpTarget target) onJumpToTheater;

  /// 进入时自动定位与高亮的脚本指令索引（例如剧场当前句）。
  final int? initialCommandIndex;

  /// 是否从剧场播放器内部切入（影响顶栏返回按钮文案与快捷入口）。
  final bool fromTheater;

  /// 剧场已解码纹理复用表，避免从剧场切入阅读时重复下载或解码 CG。
  final Map<Uri, ui.Image> preloadedTextures;

  /// 可注入的头像解析器；缺省时异步加载随包人物档案索引。
  final ScriptAvatarResolver? avatarResolver;

  final CollectionsStore? collections;
  final String chapterName;
  final String storyTitle;
  final String? storyPath;
  final String? scriptHash;

  @override
  State<ScriptReaderView> createState() => _ScriptReaderViewState();
}

class _ScriptReaderViewState extends State<ScriptReaderView> {
  static final Future<ScriptAvatarResolver> _sharedAvatarFuture =
      CharacterRepository()
          .loadIndex()
          .then(ScriptAvatarResolver.fromIndex)
          .catchError((Object _) => ScriptAvatarResolver.empty);

  late ScriptReaderDocument _document;
  late PlaybackSettings _settings = widget.settings;
  late PreviewCache _cgCache;
  late PreviewCache _avatarCache;
  ScriptAvatarResolver _avatarResolver = ScriptAvatarResolver.empty;

  final ScrollController _scrollController = ScrollController();
  final GlobalKey _centerKey = GlobalKey();
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

  int _anchorIndex = 0;
  int? _selectedCommandIndex;
  int? _highlightCommandIndex;
  bool _searching = false;
  String _searchQuery = '';
  List<ScriptSearchMatch> _searchMatches = const [];
  int _activeSearchIndex = -1;

  /// 各决策块已展开的分支下标集合：键为 `ScriptDecisionBlock.commandIndex`。
  final Map<int, Set<int>> _expandedBranches = {};

  /// 差分 CG 卡片的当前选中页码：键为 `ScriptCgBlock.commandIndex`。
  final Map<int, int> _cgSlideIndex = {};

  /// 底部快速滑块状态。
  bool _scrubbing = false;
  double _scrubFraction = 0;
  double _scrollFraction = 0;

  @override
  void initState() {
    super.initState();
    _initCaches();
    _rebuildDocument();
    _initExpandedBranches();
    _applyInitialLocation();
    _scrollController.addListener(_onScroll);
    if (widget.avatarResolver != null) {
      _avatarResolver = widget.avatarResolver!;
    } else {
      unawaited(_loadAvatarResolver());
    }
    HardwareKeyboard.instance.addHandler(_handleKey);
  }

  void _initCaches() {
    final store = widget.story.assets;
    final scopedPath = widget.storyPath;
    _cgCache = PreviewCache((uri) async {
      if (scopedPath != null && scopedPath.isNotEmpty) {
        final cached = await store.readStoryCache(uri, scopedPath);
        if (cached != null && cached.isNotEmpty) return cached;
      }
      return store.loadTransient(uri);
    }, maxBytes: 36 << 20);
    _avatarCache = PreviewCache(
      (uri) => store.loadShared(uri),
      maxBytes: 12 << 20,
    );
  }

  Future<void> _loadAvatarResolver() async {
    final resolver = await _sharedAvatarFuture;
    if (!mounted || widget.avatarResolver != null) return;
    setState(() => _avatarResolver = resolver);
  }

  void _rebuildDocument() {
    _document = ScriptReaderBuilder(
      script: widget.story.document.script,
      catalog: widget.story.catalog,
      title: _effectiveTitle,
      doctorName: _settings.effectiveDoctorName,
    ).build();
  }

  void _initExpandedBranches() {
    _expandedBranches.clear();
    void applyDefault(List<ScriptReaderBlock> blocks) {
      for (final block in blocks) {
        if (block is ScriptDecisionBlock) {
          final expanded = switch (_settings.readerBranchExpandMode) {
            ReaderBranchExpandMode.first =>
              block.branches.isEmpty ? <int>{} : <int>{0},
            ReaderBranchExpandMode.all => {
              for (var i = 0; i < block.branches.length; i++) i,
            },
            ReaderBranchExpandMode.collapsed => <int>{},
          };
          _expandedBranches[block.commandIndex] = expanded;
          for (final branch in block.branches) {
            applyDefault(branch.blocks);
          }
        }
      }
    }

    applyDefault(_document.blocks);
  }

  void _applyInitialLocation() {
    final target = widget.initialCommandIndex;
    if (target == null || _document.blocks.isEmpty) return;
    final loc = _document.locateCommand(target);
    if (loc == null) return;
    _anchorIndex = loc.topLevelIndex;
    _highlightCommandIndex = loc.commandIndex;
    _mergeExpanded(loc.expandedBranches);
    if (_document.blocks.length > 1) {
      _scrollFraction = _anchorIndex / (_document.blocks.length - 1);
    }
  }

  void _mergeExpanded(Map<int, Set<int>> extra) {
    for (final entry in extra.entries) {
      _expandedBranches
          .putIfAbsent(entry.key, () => <int>{})
          .addAll(entry.value);
    }
  }

  @override
  void didUpdateWidget(covariant ScriptReaderView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.avatarResolver != widget.avatarResolver &&
        widget.avatarResolver != null) {
      _avatarResolver = widget.avatarResolver!;
    }
    if (oldWidget.settings != widget.settings) {
      final doctorChanged =
          oldWidget.settings.effectiveDoctorName !=
          widget.settings.effectiveDoctorName;
      final branchModeChanged =
          oldWidget.settings.readerBranchExpandMode !=
          widget.settings.readerBranchExpandMode;
      _settings = widget.settings;
      if (doctorChanged) {
        _rebuildDocument();
        if (_searchQuery.isNotEmpty) _runSearch(_searchQuery, jump: false);
      }
      if (branchModeChanged) {
        _initExpandedBranches();
      }
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKey);
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _cgCache.clear();
    _avatarCache.clear();
    super.dispose();
  }

  bool _handleKey(KeyEvent event) {
    if (!mounted || event is! KeyDownEvent) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    if (event.logicalKey == LogicalKeyboardKey.keyF &&
        (HardwareKeyboard.instance.isControlPressed ||
            HardwareKeyboard.instance.isMetaPressed)) {
      _openSearch();
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape && _searching) {
      _closeSearch();
      return true;
    }
    return false;
  }

  void _onScroll() {
    if (_scrubbing || !_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final span = pos.maxScrollExtent - pos.minScrollExtent;
    final next = span <= 0
        ? (_document.blocks.length <= 1
              ? 0.0
              : _anchorIndex / (_document.blocks.length - 1))
        : ((pos.pixels - pos.minScrollExtent) / span).clamp(0.0, 1.0);
    if ((next - _scrollFraction).abs() >= 0.005) {
      setState(() => _scrollFraction = next);
    }
  }

  String get _effectiveTitle => widget.storyTitle.isNotEmpty
      ? widget.storyTitle
      : widget.story.document.title;

  String get _effectiveStoryPath => widget.storyPath?.isNotEmpty == true
      ? widget.storyPath!
      : widget.story.document.title;

  String get _sourceLabel => widget.chapterName.isEmpty
      ? _effectiveTitle
      : '${widget.chapterName} · $_effectiveTitle';

  void _updateSettings(PlaybackSettings next) {
    final branchChanged =
        next.readerBranchExpandMode != _settings.readerBranchExpandMode;
    setState(() {
      _settings = next;
      if (branchChanged) _initExpandedBranches();
    });
    widget.onSettingsChanged(next);
  }

  void _hideInlineCg() {
    _updateSettings(_settings.copyWith(readerShowCg: false));
    if (mounted) {
      AkToast.show(context, '已隐藏全部内联 CG，可在阅读排版设置中重新开启', tone: AkToastTone.info);
    }
  }

  void _jumpToTopLevel(
    int topLevelIndex, {
    int? highlightCommand,
    Map<int, Set<int>> expandedBranches = const {},
  }) {
    if (_document.blocks.isEmpty) return;
    final clamped = topLevelIndex.clamp(0, _document.blocks.length - 1);
    setState(() {
      _anchorIndex = clamped;
      if (highlightCommand != null) _highlightCommandIndex = highlightCommand;
      _mergeExpanded(expandedBranches);
      if (_document.blocks.length > 1) {
        _scrollFraction = clamped / (_document.blocks.length - 1);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollController.jumpTo(0);
    });
  }

  void _openSearch() {
    setState(() => _searching = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocus.requestFocus();
    });
  }

  void _closeSearch() {
    _searchCtrl.clear();
    _searchFocus.unfocus();
    setState(() {
      _searching = false;
      _searchQuery = '';
      _searchMatches = const [];
      _activeSearchIndex = -1;
    });
  }

  void _runSearch(String query, {bool jump = true}) {
    final trimmed = query.trim();
    final matches = _document.search(trimmed);
    setState(() {
      _searchQuery = trimmed;
      _searchMatches = matches;
      _activeSearchIndex = matches.isEmpty ? -1 : 0;
    });
    if (jump && matches.isNotEmpty) {
      final first = matches.first;
      _jumpToTopLevel(
        first.topLevelIndex,
        highlightCommand: first.commandIndex,
        expandedBranches: first.expandedBranches,
      );
    }
  }

  void _stepSearch(int delta) {
    if (_searchMatches.isEmpty) return;
    final next =
        (_activeSearchIndex + delta + _searchMatches.length) %
        _searchMatches.length;
    setState(() => _activeSearchIndex = next);
    final match = _searchMatches[next];
    _jumpToTopLevel(
      match.topLevelIndex,
      highlightCommand: match.commandIndex,
      expandedBranches: match.expandedBranches,
    );
  }

  Future<void> _copyLine(ScriptLineBlock block) async {
    final text = block.hasSpeaker
        ? '${block.speaker}：${block.plainText}'
        : block.plainText;
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) {
        AkToast.show(context, '已复制台词', tone: AkToastTone.success);
      }
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '复制失败，请重试', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _shareLine(ScriptLineBlock block) async {
    await showQuoteShareDialog(
      context: context,
      lines: [_toQuoteLine(block)],
      sourceLabel: _sourceLabel,
      doctorName: _settings.effectiveDoctorName,
    );
  }

  void _searchSpeaker(String speaker) {
    final trimmed = speaker.trim();
    if (trimmed.isEmpty) return;
    _searchCtrl.value = TextEditingValue(
      text: trimmed,
      selection: TextSelection.collapsed(offset: trimmed.length),
    );
    setState(() => _searching = true);
    _runSearch(trimmed);
  }

  QuoteLine _toQuoteLine(ScriptLineBlock block) => QuoteLine(
    commandIndex: block.jumpTarget?.commandIndex ?? block.commandIndex,
    line: block.line,
    type: switch (block.kind) {
      ScriptLineKind.dialogue => 'dialogue',
      ScriptLineKind.subtitle || ScriptLineKind.sticker => 'subtitle',
      _ => 'narration',
    },
    speaker: block.rawSpeaker,
    text: block.rawText,
  );

  Future<void> _bookmarkLine(
    ScriptLineBlock target,
    List<ScriptReaderBlock> siblings,
  ) async {
    final collections = widget.collections;
    if (collections == null) return;
    final lineSiblings = siblings.whereType<ScriptLineBlock>().toList();
    final idx = lineSiblings.indexWhere(
      (item) => item.commandIndex == target.commandIndex,
    );
    List<QuoteLine>? candidates;
    Set<int>? initialIndices;
    if (idx >= 0 && lineSiblings.length > 1) {
      final start = math.max(0, idx - 5);
      final end = math.min(lineSiblings.length, idx + 6);
      candidates = [
        for (var i = start; i < end; i++) _toQuoteLine(lineSiblings[i]),
      ];
      initialIndices = {idx - start};
    }
    final result = await showQuoteEditorDialog(
      context: context,
      sourceLabel: _sourceLabel,
      selectedLines: [_toQuoteLine(target)],
      candidateLines: candidates,
      initialSelectedIndices: initialIndices,
      suggestedTags: collections.allTags,
      doctorName: _settings.effectiveDoctorName,
    );
    if (result == null || !mounted) return;
    try {
      await collections.saveQuote(
        storyPath: _effectiveStoryPath,
        chapterName: widget.chapterName,
        storyTitle: _effectiveTitle,
        scriptHash: widget.scriptHash,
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

  Future<void> _openSettingsSheet() async {
    await showAkBottomSheet<void>(
      context: context,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final c = AkControlTheme.colorsOf(sheetContext);
          void apply(PlaybackSettings next) {
            _updateSettings(next);
            setSheetState(() {});
          }

          return AkBottomSheet(
            title: '阅读排版设置',
            trailing: AkIconButton(
              tooltip: '关闭',
              size: AkControlSize.sm,
              icon: Icons.close,
              onPressed: () => Navigator.pop(sheetContext),
            ),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Text(
                        '正文字号',
                        style: TextStyle(
                          fontSize: AkTypography.md,
                          fontWeight: FontWeight.w600,
                          color: c.fg,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '${_settings.readerFontSize.round()} px',
                        key: const Key('reader-font-size-value'),
                        style: AkTypography.tacticalCode.copyWith(
                          fontSize: AkTypography.sm,
                          color: c.accent,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      AkIconButton(
                        key: const Key('reader-font-decrease'),
                        size: AkControlSize.sm,
                        tooltip: '缩小字号',
                        icon: Icons.text_decrease,
                        onPressed:
                            _settings.readerFontSize <=
                                PlaybackSettings.minReaderFontSize
                            ? null
                            : () => apply(
                                _settings.copyWith(
                                  readerFontSize: _settings.readerFontSize - 1,
                                ),
                              ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: AkSlider(
                          key: const Key('reader-font-slider'),
                          value: _settings.readerFontSize,
                          min: PlaybackSettings.minReaderFontSize,
                          max: PlaybackSettings.maxReaderFontSize,
                          divisions:
                              (PlaybackSettings.maxReaderFontSize -
                                      PlaybackSettings.minReaderFontSize)
                                  .round(),
                          onChanged: (value) =>
                              apply(_settings.copyWith(readerFontSize: value)),
                        ),
                      ),
                      const SizedBox(width: 8),
                      AkIconButton(
                        key: const Key('reader-font-increase'),
                        size: AkControlSize.sm,
                        tooltip: '增大字号',
                        icon: Icons.text_increase,
                        onPressed:
                            _settings.readerFontSize >=
                                PlaybackSettings.maxReaderFontSize
                            ? null
                            : () => apply(
                                _settings.copyWith(
                                  readerFontSize: _settings.readerFontSize + 1,
                                ),
                              ),
                      ),
                    ],
                  ),
                  const AkDivider(spacing: 16),
                  Text(
                    '选项分支默认状态',
                    style: TextStyle(
                      fontSize: AkTypography.md,
                      fontWeight: FontWeight.w600,
                      color: c.fg,
                    ),
                  ),
                  const SizedBox(height: 8),
                  AkSegmentedControl<ReaderBranchExpandMode>(
                    key: const Key('reader-branch-mode'),
                    expand: true,
                    selected: _settings.readerBranchExpandMode,
                    onChanged: (mode) =>
                        apply(_settings.copyWith(readerBranchExpandMode: mode)),
                    segments: const [
                      AkSegment(
                        value: ReaderBranchExpandMode.first,
                        label: '展开首项',
                      ),
                      AkSegment(
                        value: ReaderBranchExpandMode.all,
                        label: '全部展开',
                      ),
                      AkSegment(
                        value: ReaderBranchExpandMode.collapsed,
                        label: '全部收起',
                      ),
                    ],
                  ),
                  const AkDivider(spacing: 14),
                  AkListItem.switchTile(
                    key: const Key('reader-toggle-avatars'),
                    padding: EdgeInsets.zero,
                    title: '显示人物头像',
                    subtitle: '按人物档案匹配说话人头像，未收录称呼显示首字徽章',
                    value: _settings.readerShowAvatars,
                    onChanged: (value) =>
                        apply(_settings.copyWith(readerShowAvatars: value)),
                  ),
                  const AkDivider(spacing: 8),
                  AkListItem.switchTile(
                    key: const Key('reader-toggle-cg'),
                    padding: EdgeInsets.zero,
                    title: '显示内联 CG 与物品特写',
                    subtitle: '在对应剧情位置嵌入缩略图，点击可全屏缩放查看',
                    value: _settings.readerShowCg,
                    onChanged: (value) =>
                        apply(_settings.copyWith(readerShowCg: value)),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _openCgViewer(ScriptCgBlock block, int initialIndex) async {
    var currentIndex = initialIndex.clamp(0, block.items.length - 1);
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭图片预览',
      barrierColor: Colors.black.withValues(alpha: 0.92),
      transitionDuration: const Duration(milliseconds: 160),
      pageBuilder: (dialogContext, _, _) => AkHudScope(
        child: StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            final item = block.items[currentIndex];
            final hud = AkSemantic.hudOverlay;
            return Material(
              type: MaterialType.transparency,
              child: SafeArea(
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AkSpacing.s3,
                        vertical: AkSpacing.s2,
                      ),
                      child: Row(
                        children: [
                          AkTag(item.kindLabel, tone: AkTagTone.accent),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              block.items.length > 1
                                  ? '${item.key} (${currentIndex + 1}/${block.items.length})'
                                  : item.key,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: AkTypography.md,
                                color: hud.fg,
                              ),
                            ),
                          ),
                          AkIconButton(
                            tooltip: '关闭预览',
                            size: AkControlSize.md,
                            icon: Icons.close,
                            color: hud.fg,
                            onPressed: () => Navigator.pop(dialogContext),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: InteractiveViewer(
                        minScale: 1,
                        maxScale: 4,
                        child: Center(
                          child: _ReaderCgImage(
                            uri: item.uri,
                            preloaded: widget.preloadedTextures[item.uri],
                            cache: _cgCache,
                            fit: BoxFit.contain,
                            cacheWidth: null,
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AkSpacing.s4,
                        AkSpacing.s2,
                        AkSpacing.s4,
                        AkSpacing.s4,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (block.items.length > 1) ...[
                            AkIconButton(
                              tooltip: '上一张差分',
                              size: AkControlSize.sm,
                              icon: Icons.chevron_left,
                              color: hud.fg,
                              onPressed: currentIndex > 0
                                  ? () => setDialogState(() => currentIndex--)
                                  : null,
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              child: Text(
                                '${currentIndex + 1} / ${block.items.length}',
                                style: AkTypography.tacticalCode.copyWith(
                                  color: hud.fg,
                                ),
                              ),
                            ),
                            AkIconButton(
                              tooltip: '下一张差分',
                              size: AkControlSize.sm,
                              icon: Icons.chevron_right,
                              color: hud.fg,
                              onPressed: currentIndex < block.items.length - 1
                                  ? () => setDialogState(() => currentIndex++)
                                  : null,
                            ),
                            const SizedBox(width: 16),
                          ],
                          if (item.jumpTarget != null)
                            AkButton(
                              variant: AkButtonVariant.primary,
                              size: AkControlSize.sm,
                              icon: Icons.play_arrow,
                              label: '从此场景进入剧场',
                              onPressed: () {
                                Navigator.pop(dialogContext);
                                unawaited(
                                  widget.onJumpToTheater(item.jumpTarget!),
                                );
                              },
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// 校正剧本富文本中为暗底硬编码的浅色/深色字，保证双主题下清晰可读。
  Color _adaptInlineColor(
    Color color,
    Brightness brightness,
    AkSemantic palette,
  ) {
    final lum = color.computeLuminance();
    if (brightness == Brightness.light && lum > 0.65) {
      final hsl = HSLColor.fromColor(color);
      if (hsl.saturation < 0.15) return palette.fg;
      return hsl.withLightness(0.32).toColor();
    }
    if (brightness == Brightness.dark && lum < 0.08) {
      final hsl = HSLColor.fromColor(color);
      if (hsl.saturation < 0.15) return palette.fg;
      return hsl.withLightness(0.68).toColor();
    }
    return color;
  }

  List<InlineSpan> _buildHighlightedSpans(
    String richText,
    TextStyle base,
    Brightness brightness,
    AkSemantic palette,
  ) {
    final spans = storyTextSpans(
      richText,
      richText.runes.length,
      base,
      colorTransform: (color) => _adaptInlineColor(color, brightness, palette),
    );
    final query = _searchQuery.trim().toLowerCase();
    if (query.isEmpty) return spans;
    final highlighted = <InlineSpan>[];
    for (final span in spans) {
      if (span is! TextSpan || span.text == null || span.text!.isEmpty) {
        highlighted.add(span);
        continue;
      }
      final text = span.text!;
      final lower = text.toLowerCase();
      var start = 0;
      while (true) {
        final found = lower.indexOf(query, start);
        if (found < 0) {
          if (start < text.length) {
            highlighted.add(
              TextSpan(text: text.substring(start), style: span.style),
            );
          }
          break;
        }
        if (found > start) {
          highlighted.add(
            TextSpan(text: text.substring(start, found), style: span.style),
          );
        }
        highlighted.add(
          TextSpan(
            text: text.substring(found, found + query.length),
            style: (span.style ?? base).copyWith(
              backgroundColor: palette.accent.withValues(alpha: 0.35),
              fontWeight: FontWeight.w700,
            ),
          ),
        );
        start = found + query.length;
      }
    }
    return highlighted;
  }

  Widget _buildTopBar(AkSemantic c) => Container(
    decoration: BoxDecoration(
      color: c.bgSurface,
      border: Border(bottom: BorderSide(color: c.borderSubtle)),
    ),
    child: SafeArea(
      bottom: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AkSpacing.s2,
              vertical: AkSpacing.s1,
            ),
            child: Row(
              children: [
                AkIconButton(
                  key: const Key('reader-back-btn'),
                  tooltip: widget.fromTheater ? '返回剧场模式' : '返回',
                  size: AkControlSize.md,
                  icon: Icons.arrow_back,
                  onPressed: widget.onClose,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _effectiveTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AkTypography.md,
                          fontWeight: FontWeight.w600,
                          color: c.fg,
                        ),
                      ),
                      Text(
                        widget.chapterName.isEmpty
                            ? '剧本模式 · 共 ${_document.totalLines} 句'
                            : '${widget.chapterName} · 共 ${_document.totalLines} 句',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AkTypography.xs,
                          color: c.fgMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                AkIconButton(
                  key: const Key('reader-search-btn'),
                  tooltip: '幕内搜索',
                  size: AkControlSize.sm,
                  selected: _searching,
                  icon: Icons.search,
                  onPressed: _searching ? _closeSearch : _openSearch,
                ),
                const SizedBox(width: 2),
                AkIconButton(
                  key: const Key('reader-settings-btn'),
                  tooltip: '字号与排版设置',
                  size: AkControlSize.sm,
                  icon: Icons.format_size,
                  onPressed: _openSettingsSheet,
                ),
                const SizedBox(width: 4),
                AkButton(
                  key: const Key('reader-theater-btn'),
                  variant: AkButtonVariant.outline,
                  size: AkControlSize.xs,
                  icon: Icons.theaters_outlined,
                  label: '剧场',
                  onPressed: widget.fromTheater
                      ? widget.onClose
                      : () {
                          final fallback = _firstJumpTargetInDocument();
                          if (fallback != null) {
                            unawaited(widget.onJumpToTheater(fallback));
                          } else {
                            unawaited(
                              widget.onJumpToTheater(
                                const ScriptJumpTarget(commandIndex: 0),
                              ),
                            );
                          }
                        },
                ),
              ],
            ),
          ),
          if (_searching)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AkSpacing.s3,
                0,
                AkSpacing.s2,
                AkSpacing.s2,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: AkSearch(
                      key: const Key('reader-search-input'),
                      controller: _searchCtrl,
                      focusNode: _searchFocus,
                      hintText: '搜索本幕台词、说话人或选项…',
                      onChanged: (value) => _runSearch(value),
                      onSubmitted: (_) => _stepSearch(1),
                      onClear: () => _runSearch('', jump: false),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    _searchQuery.isEmpty
                        ? ''
                        : _searchMatches.isEmpty
                        ? '0 / 0'
                        : '${_activeSearchIndex + 1} / ${_searchMatches.length}',
                    key: const Key('reader-search-count'),
                    style: AkTypography.tacticalCode.copyWith(
                      fontSize: AkTypography.sm,
                      color: _searchMatches.isEmpty ? c.fgMuted : c.accent,
                    ),
                  ),
                  const SizedBox(width: 4),
                  AkIconButton(
                    key: const Key('reader-search-prev'),
                    size: AkControlSize.sm,
                    tooltip: '上一处匹配',
                    icon: Icons.keyboard_arrow_up,
                    onPressed: _searchMatches.isEmpty
                        ? null
                        : () => _stepSearch(-1),
                  ),
                  AkIconButton(
                    key: const Key('reader-search-next'),
                    size: AkControlSize.sm,
                    tooltip: '下一处匹配',
                    icon: Icons.keyboard_arrow_down,
                    onPressed: _searchMatches.isEmpty
                        ? null
                        : () => _stepSearch(1),
                  ),
                  AkIconButton(
                    key: const Key('reader-search-close'),
                    size: AkControlSize.sm,
                    tooltip: '关闭搜索',
                    icon: Icons.close,
                    onPressed: _closeSearch,
                  ),
                ],
              ),
            ),
        ],
      ),
    ),
  );

  ScriptJumpTarget? _firstJumpTargetInDocument() {
    for (final block in _document.blocks) {
      if (block.jumpTarget != null) return block.jumpTarget;
    }
    return null;
  }

  Widget _buildQuickScrubBar(AkSemantic c) {
    final totalBlocks = _document.blocks.length;
    if (totalBlocks <= 1) return const SizedBox.shrink();
    final fraction = (_scrubbing ? _scrubFraction : _scrollFraction).clamp(
      0.0,
      1.0,
    );
    final previewBlockIndex = (fraction * (totalBlocks - 1)).round().clamp(
      0,
      totalBlocks - 1,
    );
    final ordinal = _document.ordinalAtTopLevel(previewBlockIndex);
    final preview = _document.previewLabelAtTopLevel(previewBlockIndex);
    final location = _document.locationLabelAtTopLevel(previewBlockIndex);
    return Container(
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border(top: BorderSide(color: c.borderSubtle)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AkSpacing.s4,
            AkSpacing.s2,
            AkSpacing.s4,
            AkSpacing.s2,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_scrubbing)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Container(
                    key: const Key('reader-scrub-preview'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: c.bgSurface2,
                      border: Border.all(color: c.borderStrong),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Text(
                              '第 $ordinal / ${_document.totalLines} 句',
                              style: AkTypography.tacticalCode.copyWith(
                                fontSize: AkTypography.xs,
                                color: c.accent,
                              ),
                            ),
                            if (location != null && location.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  location,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: AkTypography.xs,
                                    color: c.fgMuted,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (preview.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            preview,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: AkTypography.sm,
                              color: c.fg,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              Row(
                children: [
                  Text(
                    '${(fraction * 100).round()}%',
                    style: AkTypography.tacticalCode.copyWith(
                      fontSize: AkTypography.xs,
                      color: c.fgMuted,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: AkSlider(
                      key: const Key('reader-quick-scrub'),
                      value: fraction,
                      min: 0,
                      max: 1,
                      onChanged: (v) => setState(() {
                        _scrubbing = true;
                        _scrubFraction = v;
                      }),
                      onChangeEnd: (v) {
                        final targetIndex = (v * (totalBlocks - 1))
                            .round()
                            .clamp(0, totalBlocks - 1);
                        setState(() => _scrubbing = false);
                        _jumpToTopLevel(targetIndex);
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    '$ordinal/${_document.totalLines}',
                    style: AkTypography.tacticalCode.copyWith(
                      fontSize: AkTypography.xs,
                      color: c.fgMuted,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBlock(
    ScriptReaderBlock block,
    List<ScriptReaderBlock> siblings,
    AkSemantic c,
    Brightness brightness,
  ) => switch (block) {
    ScriptLineBlock() => _buildLineBlock(block, siblings, c, brightness),
    ScriptLocationBlock() => _buildLocationBlock(block, c, brightness),
    ScriptSceneBreakBlock() => _buildSceneBreak(c),
    ScriptCgBlock() => _buildCgBlock(block, c),
    ScriptVideoBlock() => _buildVideoBlock(block, c),
    ScriptDecisionBlock() => _buildDecisionBlock(block, c, brightness),
  };

  Widget _buildLineBlock(
    ScriptLineBlock block,
    List<ScriptReaderBlock> siblings,
    AkSemantic c,
    Brightness brightness,
  ) {
    final selected = _selectedCommandIndex == block.commandIndex;
    final highlighted = _highlightCommandIndex == block.commandIndex;
    final fontSize = _settings.readerFontSize;
    final bodyStyle = TextStyle(
      fontFamily: AkTypography.sans,
      fontSize: fontSize,
      height: 1.65,
      color: block.kind == ScriptLineKind.endtip ? c.fgMuted : c.fg,
      fontStyle:
          block.kind == ScriptLineKind.subtitle ||
              block.kind == ScriptLineKind.sticker
          ? FontStyle.italic
          : FontStyle.normal,
    );

    final showAvatarColumn =
        _settings.readerShowAvatars && block.kind == ScriptLineKind.dialogue;
    final showSpeakerHeader =
        block.kind == ScriptLineKind.dialogue && !block.groupedWithPrevious;

    final richText = Text.rich(
      TextSpan(
        children: _buildHighlightedSpans(block.text, bodyStyle, brightness, c),
      ),
      textAlign: block.kind == ScriptLineKind.subtitle
          ? TextAlign.center
          : TextAlign.start,
    );

    Widget content;
    if (block.kind == ScriptLineKind.dialogue) {
      content = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showAvatarColumn) ...[
            SizedBox(
              width: 38,
              child: showSpeakerHeader
                  ? _SpeakerAvatar(
                      speaker: block.speaker,
                      url: _avatarResolver.avatarUrlFor(block.speaker),
                      cache: _avatarCache,
                    )
                  : const SizedBox(height: 1),
            ),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (showSpeakerHeader)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Wrap(
                      spacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          block.speaker,
                          style: TextStyle(
                            fontSize: math.max(12.5, fontSize - 2),
                            fontWeight: FontWeight.w700,
                            color: c.accent,
                          ),
                        ),
                        if (block.branchNote != null)
                          AkTag(block.branchNote!, tone: AkTagTone.subtle),
                      ],
                    ),
                  ),
                richText,
              ],
            ),
          ),
        ],
      );
    } else if (block.kind == ScriptLineKind.subtitle ||
        block.kind == ScriptLineKind.sticker) {
      content = Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: c.bgSurface2.withValues(alpha: 0.65),
          border: Border(
            left: BorderSide(color: c.borderStrong, width: 2),
            right: BorderSide(color: c.borderStrong, width: 2),
          ),
        ),
        child: richText,
      );
    } else {
      content = Container(
        width: double.infinity,
        padding: const EdgeInsets.only(left: 12),
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: c.borderSubtle, width: 2)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (block.branchNote != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: AkTag(block.branchNote!, tone: AkTagTone.subtle),
              ),
            richText,
          ],
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.only(
        top: block.groupedWithPrevious ? 4 : 10,
        bottom: 2,
      ),
      child: AkContextMenuRegion<String>(
        key: ValueKey('reader-line-context-${block.commandIndex}'),
        enableLongPress: true,
        onBeforeOpen: (_) {
          if (_highlightCommandIndex != block.commandIndex) {
            setState(() => _highlightCommandIndex = block.commandIndex);
          }
        },
        itemBuilder: (context, _) => [
          AkMenuEntry.header(block.hasSpeaker ? block.speaker : '台词操作'),
          if (block.jumpTarget != null)
            const AkMenuEntry(
              value: 'play',
              icon: Icons.play_arrow,
              label: '从此播放',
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
            label: '复制台词',
          ),
          if (block.hasSpeaker)
            AkMenuEntry(
              value: 'search_speaker',
              icon: Icons.person_search_outlined,
              label: '幕内搜索「${block.speaker}」',
            ),
        ],
        onSelected: (action) => switch (action) {
          'play' when block.jumpTarget != null => unawaited(
            widget.onJumpToTheater(block.jumpTarget!),
          ),
          'bookmark' => unawaited(_bookmarkLine(block, siblings)),
          'share' => unawaited(_shareLine(block)),
          'copy' => unawaited(_copyLine(block)),
          'search_speaker' => _searchSpeaker(block.speaker),
          _ => null,
        },
        child: AnimatedContainer(
          duration: AkMotion.duration(context, AkMotion.fast),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: selected
                ? c.accentSubtle
                : (highlighted ? c.bgSurface2 : Colors.transparent),
            border: Border(
              left: BorderSide(
                color: selected
                    ? c.accent
                    : (highlighted ? c.borderStrong : Colors.transparent),
                width: 2.5,
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              GestureDetector(
                key: ValueKey('reader-line-${block.commandIndex}'),
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() {
                  _selectedCommandIndex = selected ? null : block.commandIndex;
                  _highlightCommandIndex = block.commandIndex;
                }),
                onDoubleTap: block.jumpTarget == null
                    ? null
                    : () =>
                          unawaited(widget.onJumpToTheater(block.jumpTarget!)),
                child: content,
              ),
              if (selected) ...[
                const SizedBox(height: 8),
                Wrap(
                  key: ValueKey('reader-line-actions-${block.commandIndex}'),
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (block.jumpTarget != null)
                      AkButton(
                        key: ValueKey('reader-play-from-${block.commandIndex}'),
                        variant: AkButtonVariant.primary,
                        size: AkControlSize.xs,
                        icon: Icons.play_arrow,
                        label: '从此播放',
                        onPressed: () => unawaited(
                          widget.onJumpToTheater(block.jumpTarget!),
                        ),
                      ),
                    if (widget.collections != null)
                      AkButton(
                        key: ValueKey(
                          'reader-bookmark-line-${block.commandIndex}',
                        ),
                        variant: AkButtonVariant.outline,
                        size: AkControlSize.xs,
                        icon: Icons.bookmark_add_outlined,
                        label: '摘录',
                        onPressed: () =>
                            unawaited(_bookmarkLine(block, siblings)),
                      ),
                    AkButton(
                      key: ValueKey('reader-copy-line-${block.commandIndex}'),
                      variant: AkButtonVariant.ghost,
                      size: AkControlSize.xs,
                      icon: Icons.copy_outlined,
                      label: '复制',
                      onPressed: () => unawaited(_copyLine(block)),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLocationBlock(
    ScriptLocationBlock block,
    AkSemantic c,
    Brightness brightness,
  ) {
    final primaryStyle = TextStyle(
      fontSize: AkTypography.md,
      fontWeight: FontWeight.w700,
      color: c.fg,
    );
    final secondaryStyle = TextStyle(
      fontSize: AkTypography.sm,
      color: c.fgMuted,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: c.bgSurface2,
          border: Border(left: BorderSide(color: c.accent, width: 3)),
        ),
        child: Row(
          children: [
            Icon(Icons.place_outlined, size: 16, color: c.accent),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text.rich(
                    TextSpan(
                      children: _buildHighlightedSpans(
                        block.primary,
                        primaryStyle,
                        brightness,
                        c,
                      ),
                    ),
                  ),
                  if (block.secondary.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text.rich(
                        TextSpan(
                          children: _buildHighlightedSpans(
                            block.secondary,
                            secondaryStyle,
                            brightness,
                            c,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSceneBreak(AkSemantic c) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 24),
    child: Row(
      children: [
        Expanded(child: Container(height: 1, color: c.borderSubtle)),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Container(width: 5, height: 5, color: c.borderStrong),
        ),
        Expanded(child: Container(height: 1, color: c.borderSubtle)),
      ],
    ),
  );

  Widget _buildCgBlock(ScriptCgBlock block, AkSemantic c) {
    if (!_settings.readerShowCg || block.items.isEmpty) {
      return const SizedBox.shrink();
    }
    final slideIndex = (_cgSlideIndex[block.commandIndex] ?? 0).clamp(
      0,
      block.items.length - 1,
    );
    final item = block.items[slideIndex];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
      child: AkContextMenuRegion<String>(
        key: ValueKey('reader-cg-context-${block.commandIndex}'),
        enableLongPress: true,
        itemBuilder: (context, _) => [
          AkMenuEntry.header(item.kindLabel),
          const AkMenuEntry(
            value: 'zoom',
            icon: Icons.zoom_in,
            label: '全屏缩放查看',
          ),
          if (item.jumpTarget != null)
            const AkMenuEntry(
              value: 'play',
              icon: Icons.play_arrow,
              label: '从此场景进入剧场',
            ),
          if (block.items.length > 1) ...[
            const AkMenuEntry.divider(),
            AkMenuEntry(
              value: 'prev',
              icon: Icons.chevron_left,
              label: '上一张差分',
              enabled: slideIndex > 0,
            ),
            AkMenuEntry(
              value: 'next',
              icon: Icons.chevron_right,
              label: '下一张差分',
              enabled: slideIndex < block.items.length - 1,
            ),
          ],
          const AkMenuEntry.divider(),
          const AkMenuEntry(
            value: 'hide_cg',
            icon: Icons.visibility_off_outlined,
            label: '隐藏全部内联 CG',
          ),
        ],
        onSelected: (action) => switch (action) {
          'zoom' => unawaited(_openCgViewer(block, slideIndex)),
          'play' when item.jumpTarget != null => unawaited(
            widget.onJumpToTheater(item.jumpTarget!),
          ),
          'prev' when slideIndex > 0 => setState(
            () => _cgSlideIndex[block.commandIndex] = slideIndex - 1,
          ),
          'next' when slideIndex < block.items.length - 1 => setState(
            () => _cgSlideIndex[block.commandIndex] = slideIndex + 1,
          ),
          'hide_cg' => _hideInlineCg(),
          _ => null,
        },
        child: AkPanel(
          key: ValueKey('reader-cg-${block.commandIndex}'),
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => unawaited(_openCgViewer(block, slideIndex)),
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: ColoredBox(
                    color: c.bgSurface2,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        _ReaderCgImage(
                          uri: item.uri,
                          preloaded: widget.preloadedTextures[item.uri],
                          cache: _cgCache,
                          fit: BoxFit.cover,
                          cacheWidth: 760,
                        ),
                        Positioned(
                          left: 8,
                          top: 8,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            color: Colors.black.withValues(alpha: 0.7),
                            child: Text(
                              block.items.length > 1
                                  ? '${item.kindLabel} ${slideIndex + 1}/${block.items.length}'
                                  : item.kindLabel,
                              style: const TextStyle(
                                fontSize: 11,
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          right: 8,
                          bottom: 8,
                          child: Container(
                            padding: const EdgeInsets.all(4),
                            color: Colors.black.withValues(alpha: 0.65),
                            child: const Icon(
                              Icons.zoom_in,
                              size: 16,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (block.items.length > 1 || item.jumpTarget != null)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      if (block.items.length > 1) ...[
                        AkIconButton(
                          key: ValueKey('reader-cg-prev-${block.commandIndex}'),
                          size: AkControlSize.xs,
                          tooltip: '上一张差分',
                          icon: Icons.chevron_left,
                          onPressed: slideIndex > 0
                              ? () => setState(
                                  () => _cgSlideIndex[block.commandIndex] =
                                      slideIndex - 1,
                                )
                              : null,
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: Text(
                            '差分 ${slideIndex + 1} / ${block.items.length}',
                            style: TextStyle(
                              fontSize: AkTypography.xs,
                              color: c.fgMuted,
                            ),
                          ),
                        ),
                        AkIconButton(
                          key: ValueKey('reader-cg-next-${block.commandIndex}'),
                          size: AkControlSize.xs,
                          tooltip: '下一张差分',
                          icon: Icons.chevron_right,
                          onPressed: slideIndex < block.items.length - 1
                              ? () => setState(
                                  () => _cgSlideIndex[block.commandIndex] =
                                      slideIndex + 1,
                                )
                              : null,
                        ),
                      ] else
                        Expanded(
                          child: Text(
                            item.key,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: AkTypography.xs,
                              color: c.fgMuted,
                            ),
                          ),
                        ),
                      if (block.items.length > 1) const Spacer(),
                      if (item.jumpTarget != null)
                        AkButton(
                          variant: AkButtonVariant.ghost,
                          size: AkControlSize.xs,
                          icon: Icons.play_arrow,
                          label: '进入剧场',
                          onPressed: () => unawaited(
                            widget.onJumpToTheater(item.jumpTarget!),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildVideoBlock(ScriptVideoBlock block, AkSemantic c) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
    child: AkContextMenuRegion<String>(
      enabled: block.jumpTarget != null,
      enableLongPress: true,
      itemBuilder: (context, _) => [
        const AkMenuEntry.header('过场视频'),
        const AkMenuEntry(value: 'play', icon: Icons.play_arrow, label: '剧场播放'),
      ],
      onSelected: (action) {
        if (action == 'play' && block.jumpTarget != null) {
          unawaited(widget.onJumpToTheater(block.jumpTarget!));
        }
      },
      child: AkPanel(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Icon(Icons.movie_outlined, size: 20, color: c.accent),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '过场视频',
                    style: TextStyle(
                      fontSize: AkTypography.sm,
                      fontWeight: FontWeight.w600,
                      color: c.fg,
                    ),
                  ),
                  Text(
                    block.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AkTypography.xs,
                      color: c.fgMuted,
                    ),
                  ),
                ],
              ),
            ),
            if (block.jumpTarget != null)
              AkButton(
                variant: AkButtonVariant.outline,
                size: AkControlSize.xs,
                icon: Icons.play_arrow,
                label: '剧场播放',
                onPressed: () =>
                    unawaited(widget.onJumpToTheater(block.jumpTarget!)),
              ),
          ],
        ),
      ),
    ),
  );

  Widget _buildDecisionBlock(
    ScriptDecisionBlock block,
    AkSemantic c,
    Brightness brightness,
  ) {
    final expanded = _expandedBranches.putIfAbsent(
      block.commandIndex,
      () => switch (_settings.readerBranchExpandMode) {
        ReaderBranchExpandMode.first =>
          block.branches.isEmpty ? <int>{} : <int>{0},
        ReaderBranchExpandMode.all => {
          for (var i = 0; i < block.branches.length; i++) i,
        },
        ReaderBranchExpandMode.collapsed => <int>{},
      },
    );
    final allExpanded =
        block.branches.isNotEmpty && expanded.length >= block.branches.length;

    void toggleAllBranches() => setState(() {
      if (allExpanded) {
        expanded.clear();
      } else {
        expanded.addAll(Iterable<int>.generate(block.branches.length));
      }
    });

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
      child: Container(
        key: ValueKey('reader-decision-${block.commandIndex}'),
        decoration: BoxDecoration(
          color: c.bgSurface,
          border: Border.all(color: c.borderSubtle),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AkContextMenuRegion<String>(
              key: ValueKey('reader-decision-context-${block.commandIndex}'),
              enabled: block.branches.length > 1 || block.jumpTarget != null,
              enableLongPress: true,
              itemBuilder: (context, _) => [
                AkMenuEntry.header(block.hasBranchContent ? '选项分支' : '互动选项'),
                if (block.branches.length > 1)
                  AkMenuEntry(
                    value: 'toggle_all',
                    icon: allExpanded ? Icons.unfold_less : Icons.unfold_more,
                    label: allExpanded ? '收起全部分支' : '展开全部分支',
                  ),
                if (block.jumpTarget != null)
                  const AkMenuEntry(
                    value: 'play',
                    icon: Icons.play_arrow,
                    label: '从此处选项进入剧场',
                  ),
              ],
              onSelected: (action) => switch (action) {
                'toggle_all' => toggleAllBranches(),
                'play' when block.jumpTarget != null => unawaited(
                  widget.onJumpToTheater(block.jumpTarget!),
                ),
                _ => null,
              },
              child: Container(
                padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                decoration: BoxDecoration(
                  color: c.bgSurface2,
                  border: Border(bottom: BorderSide(color: c.borderSubtle)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.alt_route, size: 15, color: c.accent),
                    const SizedBox(width: 6),
                    Text(
                      block.hasBranchContent ? '选项分支' : '互动选项',
                      style: TextStyle(
                        fontSize: AkTypography.sm,
                        fontWeight: FontWeight.w700,
                        color: c.fg,
                      ),
                    ),
                    const Spacer(),
                    if (block.branches.length > 1)
                      AkButton(
                        key: ValueKey(
                          'reader-decision-toggle-all-${block.commandIndex}',
                        ),
                        variant: AkButtonVariant.ghost,
                        size: AkControlSize.xs,
                        label: allExpanded ? '收起全部' : '展开全部',
                        onPressed: toggleAllBranches,
                      ),
                    if (block.jumpTarget != null)
                      AkIconButton(
                        tooltip: '从此处选项进入剧场',
                        size: AkControlSize.xs,
                        icon: Icons.play_arrow,
                        onPressed: () => unawaited(
                          widget.onJumpToTheater(block.jumpTarget!),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (!block.hasBranchContent)
              Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final opt in block.options)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '0${opt.index + 1}',
                              style: AkTypography.tacticalCode.copyWith(
                                fontSize: AkTypography.xs,
                                color: opt.disabled ? c.fgDisabled : c.accent,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                opt.label,
                                style: TextStyle(
                                  fontSize: math.max(
                                    13,
                                    _settings.readerFontSize - 1,
                                  ),
                                  color: opt.disabled ? c.fgMuted : c.fg,
                                ),
                              ),
                            ),
                            if (opt.disabled)
                              const AkTag('不可选', tone: AkTagTone.subtle),
                          ],
                        ),
                      ),
                  ],
                ),
              )
            else
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var b = 0; b < block.branches.length; b++)
                    _buildBranchSection(
                      decision: block,
                      branchIndex: b,
                      branch: block.branches[b],
                      isExpanded: expanded.contains(b),
                      allExpanded: allExpanded,
                      onToggle: () => setState(() {
                        if (!expanded.remove(b)) expanded.add(b);
                      }),
                      onToggleAll: toggleAllBranches,
                      c: c,
                      brightness: brightness,
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildBranchSection({
    required ScriptDecisionBlock decision,
    required int branchIndex,
    required ScriptBranchSection branch,
    required bool isExpanded,
    required bool allExpanded,
    required VoidCallback onToggle,
    required VoidCallback onToggleAll,
    required AkSemantic c,
    required Brightness brightness,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (branchIndex > 0) Container(height: 1, color: c.borderSubtle),
      AkContextMenuRegion<String>(
        key: ValueKey(
          'reader-branch-context-${decision.commandIndex}-$branchIndex',
        ),
        enableLongPress: true,
        itemBuilder: (context, _) => [
          AkMenuEntry.header(branch.title),
          AkMenuEntry(
            value: 'toggle',
            icon: isExpanded
                ? Icons.keyboard_arrow_up
                : Icons.keyboard_arrow_down,
            label: isExpanded ? '收起此分支' : '展开此分支',
          ),
          if (decision.branches.length > 1)
            AkMenuEntry(
              value: 'toggle_all',
              icon: allExpanded ? Icons.unfold_less : Icons.unfold_more,
              label: allExpanded ? '收起全部分支' : '展开全部分支',
            ),
          if (decision.jumpTarget != null) ...[
            const AkMenuEntry.divider(),
            const AkMenuEntry(
              value: 'play',
              icon: Icons.play_arrow,
              label: '从此处选项进入剧场',
            ),
          ],
        ],
        onSelected: (action) => switch (action) {
          'toggle' => onToggle(),
          'toggle_all' => onToggleAll(),
          'play' when decision.jumpTarget != null => unawaited(
            widget.onJumpToTheater(decision.jumpTarget!),
          ),
          _ => null,
        },
        child: GestureDetector(
          key: ValueKey('reader-branch-${decision.commandIndex}-$branchIndex'),
          behavior: HitTestBehavior.opaque,
          onTap: onToggle,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            color: isExpanded ? c.accentSubtle.withValues(alpha: 0.45) : null,
            child: Row(
              children: [
                Icon(
                  isExpanded
                      ? Icons.keyboard_arrow_down
                      : Icons.keyboard_arrow_right,
                  size: 18,
                  color: isExpanded ? c.accent : c.fgMuted,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    branch.title,
                    style: TextStyle(
                      fontSize: math.max(13, _settings.readerFontSize - 1),
                      fontWeight: isExpanded
                          ? FontWeight.w600
                          : FontWeight.w500,
                      color: branch.isDisabledOnly ? c.fgMuted : c.fg,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                if (branch.isDisabledOnly) ...[
                  const AkTag('不可选', tone: AkTagTone.subtle),
                  const SizedBox(width: 6),
                ],
                Text(
                  '${branch.lineCount} 句',
                  style: AkTypography.tacticalCode.copyWith(
                    fontSize: AkTypography.xs,
                    color: c.fgMuted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      if (isExpanded)
        Container(
          margin: const EdgeInsets.fromLTRB(12, 0, 8, 10),
          padding: const EdgeInsets.only(left: 8),
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(
                color: c.accent.withValues(alpha: 0.5),
                width: 2,
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final child in branch.blocks)
                _buildBlock(child, branch.blocks, c, brightness),
            ],
          ),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final brightness = Theme.of(context).brightness;
    final blocks = _document.blocks;

    Widget body;
    if (_document.isVideoOnly || blocks.isEmpty) {
      body = AkEmpty(
        icon: Icons.movie_outlined,
        title: _document.isVideoOnly ? '本幕为纯视频演出' : '暂无可阅读台词',
        message: _document.isVideoOnly
            ? '纯视频剧情不包含文本台词，可切换到剧场模式观看。'
            : '该脚本中没有检测到对白、旁白或字幕内容。',
        action: AkButton(
          variant: AkButtonVariant.primary,
          icon: Icons.play_arrow,
          label: '进入剧场播放',
          onPressed: () => unawaited(
            widget.onJumpToTheater(const ScriptJumpTarget(commandIndex: 0)),
          ),
        ),
      );
    } else {
      body = LayoutBuilder(
        builder: (context, constraints) {
          final horizontalPad = constraints.maxWidth > 820
              ? (constraints.maxWidth - 780) / 2
              : 14.0;
          final safeAnchor = _anchorIndex.clamp(0, blocks.length - 1);
          return Scrollbar(
            controller: _scrollController,
            child: CustomScrollView(
              key: const Key('script-reader-scroll'),
              controller: _scrollController,
              center: _centerKey,
              slivers: [
                if (safeAnchor > 0)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      horizontalPad,
                      12,
                      horizontalPad,
                      0,
                    ),
                    sliver: SliverList.builder(
                      itemCount: safeAnchor,
                      itemBuilder: (context, index) => _buildBlock(
                        blocks[safeAnchor - 1 - index],
                        blocks,
                        c,
                        brightness,
                      ),
                    ),
                  ),
                SliverPadding(
                  key: _centerKey,
                  padding: EdgeInsets.fromLTRB(
                    horizontalPad,
                    safeAnchor == 0 ? 12 : 0,
                    horizontalPad,
                    48,
                  ),
                  sliver: SliverList.builder(
                    itemCount: blocks.length - safeAnchor,
                    itemBuilder: (context, index) => _buildBlock(
                      blocks[safeAnchor + index],
                      blocks,
                      c,
                      brightness,
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      );
    }

    return Scaffold(
      backgroundColor: c.bgCanvas,
      body: Column(
        children: [
          _buildTopBar(c),
          Expanded(child: body),
          _buildQuickScrubBar(c),
        ],
      ),
    );
  }
}

class _SpeakerAvatar extends StatefulWidget {
  const _SpeakerAvatar({
    required this.speaker,
    required this.url,
    required this.cache,
  });

  final String speaker;
  final String? url;
  final PreviewCache cache;

  @override
  State<_SpeakerAvatar> createState() => _SpeakerAvatarState();
}

class _SpeakerAvatarState extends State<_SpeakerAvatar> {
  Future<Uint8List>? _bytes;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _SpeakerAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url || oldWidget.cache != widget.cache) {
      _load();
    }
  }

  void _load() {
    final raw = widget.url;
    if (raw == null || raw.isEmpty) {
      _bytes = null;
      return;
    }
    final uri = Uri.tryParse(raw);
    _bytes =
        uri != null && uri.scheme == 'https' && uri.host == 'media.prts.wiki'
        ? widget.cache.load(uri)
        : null;
  }

  Widget _badge(AkSemantic c) {
    final initial = widget.speaker.trim().characters.firstOrNull ?? '?';
    final hash = widget.speaker.hashCode.abs();
    const tones = [
      Color(0xFF2B4C6F),
      Color(0xFF4B5563),
      Color(0xFF5B4B6E),
      Color(0xFF3E6259),
      Color(0xFF6E513E),
      Color(0xFF6A4351),
    ];
    final bg = tones[hash % tones.length];
    return Container(
      width: 36,
      height: 36,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        border: Border.all(color: c.borderSubtle),
      ),
      child: Text(
        initial,
        style: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w700,
          color: Colors.white,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    if (_bytes == null) return _badge(c);
    return SizedBox(
      width: 36,
      height: 36,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.bgSurface2,
          border: Border.all(color: c.borderSubtle),
        ),
        child: FutureBuilder<Uint8List>(
          future: _bytes,
          builder: (context, snapshot) {
            final data = snapshot.data;
            if (data == null || data.isEmpty) return _badge(c);
            return Image.memory(
              data,
              width: 36,
              height: 36,
              fit: BoxFit.cover,
              alignment: Alignment.topCenter,
              cacheWidth: 96,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => _badge(c),
            );
          },
        ),
      ),
    );
  }
}

class _ReaderCgImage extends StatefulWidget {
  const _ReaderCgImage({
    required this.uri,
    required this.preloaded,
    required this.cache,
    required this.fit,
    required this.cacheWidth,
  });

  final Uri uri;
  final ui.Image? preloaded;
  final PreviewCache cache;
  final BoxFit fit;
  final int? cacheWidth;

  @override
  State<_ReaderCgImage> createState() => _ReaderCgImageState();
}

class _ReaderCgImageState extends State<_ReaderCgImage> {
  Future<Uint8List>? _bytes;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _ReaderCgImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uri != widget.uri ||
        oldWidget.preloaded != widget.preloaded) {
      _load();
    }
  }

  void _load() {
    _bytes = widget.preloaded != null ? null : widget.cache.load(widget.uri);
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    if (widget.preloaded != null) {
      return RawImage(image: widget.preloaded, fit: widget.fit);
    }
    return FutureBuilder<Uint8List>(
      future: _bytes,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.broken_image_outlined, size: 24, color: c.fgMuted),
                const SizedBox(height: 4),
                Text(
                  '图片暂不可用',
                  style: TextStyle(fontSize: AkTypography.xs, color: c.fgMuted),
                ),
              ],
            ),
          );
        }
        final data = snapshot.data;
        if (data == null) {
          return const Center(child: AkSpinner(size: 20));
        }
        return Image.memory(
          data,
          fit: widget.fit,
          cacheWidth: widget.cacheWidth,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => Center(
            child: Icon(
              Icons.broken_image_outlined,
              size: 24,
              color: c.fgMuted,
            ),
          ),
        );
      },
    );
  }
}

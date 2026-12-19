import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/character/character_archive_widgets.dart';
import 'package:arknights_story_player/app/character/character_detail_page.dart';
import 'package:arknights_story_player/app/story_index/story_index_format.dart';
import 'package:arknights_story_player/app/story_index/story_line_replay.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/story_repository.dart';
import 'package:arknights_story_player/story_player/runtime/story_engine.dart';

import 'collections_model.dart';
import 'collections_store.dart';
import 'quote_editor_dialog.dart';
import 'quote_share_dialog.dart';

enum _CollectionTab { quotes, chapters, characters }

/// 个人收藏与台词摘录内部页面（由剧情馆与人物档案顶栏打开，不额外占用底栏主导航）。
class CollectionsPage extends StatefulWidget {
  const CollectionsPage({
    super.key,
    required this.collections,
    required this.store,
    required this.groups,
    required this.cachedPaths,
    required this.doctorName,
    this.active = true,
    this.onBack,
    this.onOpenChapter,
    this.onReplayQuote,
    this.onCharacterReplay,
    this.onSearchAllLines,
    this.characterRepository,
  });

  final CollectionsStore collections;
  final AssetStore store;
  final List<StoryGroup> groups;
  final Set<String> cachedPaths;
  final String doctorName;
  final bool active;
  final VoidCallback? onBack;
  final ValueChanged<StoryGroup>? onOpenChapter;
  final Future<void> Function(StoryLineReplayTarget target)? onReplayQuote;
  final CharacterReplay? onCharacterReplay;
  final ValueChanged<CharacterSummary>? onSearchAllLines;
  final CharacterRepository? characterRepository;

  @override
  State<CollectionsPage> createState() => _CollectionsPageState();
}

class _CollectionsPageState extends State<CollectionsPage> {
  _CollectionTab _tab = _CollectionTab.quotes;
  final _searchCtrl = TextEditingController();
  String _query = '';
  String _selectedTag = '';
  late final CharacterRepository _characterRepo =
      widget.characterRepository ?? CharacterRepository();
  Future<CharacterIndex>? _characterIndexFuture;

  @override
  void initState() {
    super.initState();
    widget.collections.addListener(_onCollectionsChanged);
    if (widget.active) _ensureCharacterIndex();
  }

  @override
  void didUpdateWidget(covariant CollectionsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.collections != widget.collections) {
      oldWidget.collections.removeListener(_onCollectionsChanged);
      widget.collections.addListener(_onCollectionsChanged);
    }
    if (widget.active && _characterIndexFuture == null) {
      _ensureCharacterIndex();
    }
  }

  @override
  void dispose() {
    widget.collections.removeListener(_onCollectionsChanged);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onCollectionsChanged() {
    if (!mounted) return;
    if (_selectedTag.isNotEmpty &&
        !widget.collections.allTags.contains(_selectedTag)) {
      _selectedTag = '';
    }
    setState(() {});
  }

  void _ensureCharacterIndex() {
    _characterIndexFuture ??= _characterRepo.loadIndex();
  }

  StoryLineType _lineTypeFromString(String raw) => switch (raw) {
    'narration' => StoryLineType.narration,
    'decision' => StoryLineType.decision,
    'subtitle' => StoryLineType.subtitle,
    _ => StoryLineType.dialogue,
  };

  Future<void> _editQuote(QuoteBookmark quote) async {
    final result = await showQuoteEditorDialog(
      context: context,
      sourceLabel: quote.sourceLabel,
      selectedLines: quote.lines,
      initialNote: quote.note,
      initialTags: quote.tags,
      suggestedTags: widget.collections.allTags,
      doctorName: widget.doctorName,
      isEditing: true,
    );
    if (result == null || !mounted) return;
    try {
      await widget.collections.saveQuote(
        id: quote.id,
        storyPath: quote.storyPath,
        chapterName: quote.chapterName,
        storyTitle: quote.storyTitle,
        scriptHash: quote.scriptHash,
        lines: result.lines,
        note: result.note,
        tags: result.tags,
      );
      if (mounted) {
        AkToast.show(context, '摘录已更新', tone: AkToastTone.success);
      }
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '摘录保存失败，请检查存储权限或稍后重试', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _deleteQuote(QuoteBookmark quote) async {
    final confirmed = await showAkDialog<bool>(
      context: context,
      builder: (ctx) => AkDialog(
        size: AkDialogSize.sm,
        title: '删除这条台词摘录？',
        content: const Text('删除后将从台词摘录本移除（含个人批注），无法撤销。'),
        actions: [
          AkButton(
            variant: AkButtonVariant.ghost,
            size: AkControlSize.sm,
            onPressed: () => Navigator.pop(ctx, false),
            label: '取消',
          ),
          AkButton(
            variant: AkButtonVariant.danger,
            size: AkControlSize.sm,
            onPressed: () => Navigator.pop(ctx, true),
            label: '删除',
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.collections.deleteQuote(quote.id);
      if (mounted) {
        AkToast.show(context, '已删除台词摘录', tone: AkToastTone.info);
      }
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '删除失败，请检查存储权限或稍后重试', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _removeChapter(String groupId) async {
    try {
      await widget.collections.removeChapter(groupId);
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '取消收藏失败，请检查存储权限或稍后重试', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _removeCharacter(String characterId) async {
    try {
      await widget.collections.removeCharacter(characterId);
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '取消收藏失败，请检查存储权限或稍后重试', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _copyQuote(QuoteBookmark quote) async {
    final buffer = StringBuffer('【${quote.sourceLabel}】\n');
    for (final line in quote.lines) {
      final speaker = StoryEngine.replaceNickname(
        line.speaker,
        widget.doctorName,
      ).trim();
      final text = StoryEngine.plainText(
        StoryEngine.replaceNickname(line.text, widget.doctorName),
      );
      if (speaker.isNotEmpty) {
        buffer.writeln('$speaker：$text');
      } else {
        buffer.writeln(text);
      }
    }
    if (quote.note.trim().isNotEmpty) {
      buffer.writeln('—— 批注：${quote.note.trim()}');
    }
    await Clipboard.setData(ClipboardData(text: buffer.toString().trimRight()));
    if (mounted) {
      AkToast.show(context, '已复制台词与出处', tone: AkToastTone.success);
    }
  }

  Future<void> _replayQuote(QuoteBookmark quote) async {
    final onReplay = widget.onReplayQuote;
    if (onReplay == null) return;
    final anchor = quote.anchor;
    await onReplay(
      StoryLineReplayTarget(
        storyPath: quote.storyPath,
        storyTitle: quote.storyTitle,
        scriptHash: quote.scriptHash ?? '',
        commandIndex: anchor.commandIndex ?? 0,
        line: anchor.line ?? 1,
        type: _lineTypeFromString(anchor.type),
        rawSpeaker: anchor.speaker,
        text: anchor.text,
      ),
    );
  }

  StoryGroup? _matchGroup(FavoriteChapter fav) {
    for (final group in widget.groups) {
      if (FavoriteChapter.stableKeyOf(group) == fav.groupId) return group;
    }
    for (final group in widget.groups) {
      if (group.name == fav.groupName && group.entryType == fav.entryType) {
        return group;
      }
    }
    return null;
  }

  CharacterSummary? _matchCharacter(
    CharacterIndex index,
    FavoriteCharacter fav,
  ) {
    for (final p in index.people) {
      if (p.id == fav.characterId) return p;
    }
    final normalizedName = fav.name.trim().toLowerCase();
    for (final p in index.people) {
      if (p.name.trim().toLowerCase() == normalizedName) return p;
    }
    for (final p in index.people) {
      if (p.aliases.any((a) => a.trim().toLowerCase() == normalizedName) ||
          fav.aliases.any(
            (a) => a.trim().toLowerCase() == p.name.trim().toLowerCase(),
          )) {
        return p;
      }
    }
    return null;
  }

  Future<void> _openCharacterDetail(
    CharacterIndex index,
    CharacterSummary person,
  ) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CharacterDetailPage(
          person: person,
          index: index,
          repository: _characterRepo,
          store: widget.store,
          collections: widget.collections,
          onReplay: widget.onCharacterReplay,
          onSearchAllLines: widget.onSearchAllLines,
        ),
      ),
    );
  }

  List<QuoteBookmark> _filteredQuotes() {
    final q = _query.trim().toLowerCase();
    return widget.collections.quotes.where((item) {
      if (_selectedTag.isNotEmpty && !item.tags.contains(_selectedTag)) {
        return false;
      }
      if (q.isEmpty) return true;
      if (item.sourceLabel.toLowerCase().contains(q) ||
          item.note.toLowerCase().contains(q) ||
          item.tags.any((t) => t.toLowerCase().contains(q))) {
        return true;
      }
      return item.lines.any((line) {
        final speaker = StoryEngine.replaceNickname(
          line.speaker,
          widget.doctorName,
        ).toLowerCase();
        final text = StoryEngine.replaceNickname(
          line.text,
          widget.doctorName,
        ).toLowerCase();
        return speaker.contains(q) || text.contains(q);
      });
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final quotesCount = widget.collections.quotes.length;
    final chaptersCount = widget.collections.chapters.length;
    final charactersCount = widget.collections.characters.length;

    return PopScope(
      canPop: !widget.active || widget.onBack == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && widget.active) widget.onBack?.call();
      },
      child: Column(
        children: [
          AkPageHeader(
            key: const Key('collections-header'),
            title: '个人收藏与摘录',
            subtitle:
                '摘录 $quotesCount 条 · 章节 $chaptersCount · 人物 $charactersCount',
            leading: widget.onBack == null
                ? null
                : AkIconButton(
                    tooltip: '返回',
                    size: AkControlSize.sm,
                    onPressed: widget.onBack,
                    icon: Icons.arrow_back,
                  ),
            bottom: AkSegmentedControl<_CollectionTab>(
              key: const Key('collections-tab-segment'),
              expand: true,
              selected: _tab,
              onChanged: (next) {
                setState(() => _tab = next);
                if (next == _CollectionTab.characters) {
                  _ensureCharacterIndex();
                }
              },
              segments: [
                AkSegment(
                  value: _CollectionTab.quotes,
                  label: '台词摘录 ($quotesCount)',
                ),
                AkSegment(
                  value: _CollectionTab.chapters,
                  label: '收藏章节 ($chaptersCount)',
                ),
                AkSegment(
                  value: _CollectionTab.characters,
                  label: '收藏人物 ($charactersCount)',
                ),
              ],
            ),
          ),
          Expanded(
            child: switch (_tab) {
              _CollectionTab.quotes => _quotesView(),
              _CollectionTab.chapters => _chaptersView(),
              _CollectionTab.characters => _charactersView(),
            },
          ),
        ],
      ),
    );
  }

  Widget _quotesView() {
    final c = AkControlTheme.colorsOf(context);
    final allTags = widget.collections.allTags;
    final filtered = _filteredQuotes();

    if (widget.collections.quotes.isEmpty) {
      return const Center(
        child: AkEmpty(
          icon: Icons.bookmarks_outlined,
          title: '台词摘录本还是空的',
          message: '在剧情播放顶栏「摘录与截图」、对话记录或全文检索中，点击收藏即可保存名台词与个人批注。',
        ),
      );
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AkSearch(
                key: const Key('collections-quote-search'),
                controller: _searchCtrl,
                hintText: '搜索台词、说话人、出处或个人批注…',
                onChanged: (value) => setState(() => _query = value),
                onClear: () => setState(() => _query = ''),
              ),
              if (allTags.isNotEmpty) ...[
                const SizedBox(height: 8),
                AkHorizontalScroll(
                  builder: (_, controller) => SingleChildScrollView(
                    controller: controller,
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        AkChip(
                          label: '全部标签',
                          selected: _selectedTag.isEmpty,
                          onTap: () => setState(() => _selectedTag = ''),
                        ),
                        for (final tag in allTags) ...[
                          const SizedBox(width: 6),
                          AkChip(
                            label: '# $tag',
                            selected: _selectedTag == tag,
                            onTap: () => setState(
                              () =>
                                  _selectedTag = _selectedTag == tag ? '' : tag,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: filtered.isEmpty
              ? Center(
                  child: AkEmpty(
                    icon: Icons.search_off,
                    title: '没有匹配的摘录',
                    message: '尝试清除关键词或切换其他标签。',
                    action: AkButton(
                      variant: AkButtonVariant.outline,
                      size: AkControlSize.sm,
                      label: '清除筛选',
                      onPressed: () {
                        _searchCtrl.clear();
                        setState(() {
                          _query = '';
                          _selectedTag = '';
                        });
                      },
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
                  itemCount: filtered.length,
                  itemBuilder: (context, index) =>
                      _quoteCard(c, filtered[index]),
                ),
        ),
      ],
    );
  }

  Future<void> _copyText(String text, String toast) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) {
        AkToast.show(context, toast, tone: AkToastTone.success);
      }
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '复制失败，请重试', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _shareQuote(QuoteBookmark quote) => showQuoteShareDialog(
    context: context,
    lines: quote.lines,
    sourceLabel: quote.sourceLabel,
    initialNote: quote.note,
    tags: quote.tags,
    doctorName: widget.doctorName,
  );

  List<AkMenuEntry<String>> _quoteMenuEntries(
    QuoteBookmark quote, {
    required bool includeHeader,
  }) => [
    if (includeHeader) AkMenuEntry.header(quote.sourceLabel),
    if (widget.onReplayQuote != null)
      const AkMenuEntry(
        value: 'replay',
        icon: Icons.play_arrow,
        label: '从此处回放',
      ),
    const AkMenuEntry(
      value: 'share',
      icon: Icons.image_outlined,
      label: '生成分享图…',
    ),
    const AkMenuEntry(
      value: 'edit',
      icon: Icons.edit_outlined,
      label: '编辑批注与标签…',
    ),
    const AkMenuEntry(
      value: 'copy',
      icon: Icons.copy_outlined,
      label: '复制台词与出处',
    ),
    const AkMenuEntry.divider(),
    const AkMenuEntry(
      value: 'delete',
      icon: Icons.delete_outline,
      danger: true,
      label: '删除摘录',
    ),
  ];

  void _handleQuoteMenuAction(QuoteBookmark quote, String action) {
    switch (action) {
      case 'replay':
        unawaited(_replayQuote(quote));
      case 'share':
        unawaited(_shareQuote(quote));
      case 'edit':
        unawaited(_editQuote(quote));
      case 'copy':
        unawaited(_copyQuote(quote));
      case 'delete':
        unawaited(_deleteQuote(quote));
    }
  }

  List<AkMenuEntry<String>> _chapterMenuEntries(
    FavoriteChapter fav,
    StoryGroup? matched, {
    required bool includeHeader,
  }) => [
    if (includeHeader) AkMenuEntry.header(matched?.name ?? fav.groupName),
    if (matched != null && widget.onOpenChapter != null)
      const AkMenuEntry(
        value: 'open',
        icon: Icons.folder_open_outlined,
        label: '打开章节',
      ),
    const AkMenuEntry(
      value: 'copy_name',
      icon: Icons.copy_outlined,
      label: '复制章节名称',
    ),
    const AkMenuEntry.divider(),
    const AkMenuEntry(
      value: 'remove',
      icon: Icons.bookmark_remove_outlined,
      danger: true,
      label: '取消收藏',
    ),
  ];

  void _handleChapterMenuAction(
    FavoriteChapter fav,
    StoryGroup? matched,
    String action,
  ) {
    switch (action) {
      case 'open':
        if (matched != null && widget.onOpenChapter != null) {
          widget.onOpenChapter!(matched);
        }
      case 'copy_name':
        unawaited(_copyText(matched?.name ?? fav.groupName, '已复制章节名称'));
      case 'remove':
        unawaited(_removeChapter(fav.groupId));
    }
  }

  List<AkMenuEntry<String>> _characterMenuEntries(
    FavoriteCharacter fav,
    CharacterIndex? index,
    CharacterSummary? person, {
    required bool includeHeader,
  }) => [
    if (includeHeader) AkMenuEntry.header(person?.name ?? fav.name),
    if (person != null && index != null)
      const AkMenuEntry(
        value: 'open',
        icon: Icons.person_outline,
        label: '查看人物档案',
      ),
    if (person != null && widget.onSearchAllLines != null)
      const AkMenuEntry(
        value: 'search_lines',
        icon: Icons.manage_search,
        label: '检索全部台词',
      ),
    const AkMenuEntry(
      value: 'copy_name',
      icon: Icons.copy_outlined,
      label: '复制人物名',
    ),
    const AkMenuEntry.divider(),
    const AkMenuEntry(
      value: 'remove',
      icon: Icons.bookmark_remove_outlined,
      danger: true,
      label: '取消收藏',
    ),
  ];

  void _handleCharacterMenuAction(
    FavoriteCharacter fav,
    CharacterIndex? index,
    CharacterSummary? person,
    String action,
  ) {
    switch (action) {
      case 'open':
        if (person != null && index != null) {
          unawaited(_openCharacterDetail(index, person));
        }
      case 'search_lines':
        if (person != null && widget.onSearchAllLines != null) {
          widget.onSearchAllLines!(person);
        }
      case 'copy_name':
        unawaited(_copyText(person?.name ?? fav.name, '已复制人物名'));
      case 'remove':
        unawaited(_removeCharacter(fav.characterId));
    }
  }

  Widget _quoteCard(AkSemantic c, QuoteBookmark quote) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      // 正文使用 SelectableText 支持划词，整卡仅响应桌面右键；顶部出处栏额外支持触屏长按。
      child: AkContextMenuRegion<String>(
        key: ValueKey('quote-context-${quote.id}'),
        enableLongPress: false,
        mobileSheetTitle: quote.sourceLabel,
        itemBuilder: (context, _) =>
            _quoteMenuEntries(quote, includeHeader: true),
        onSelected: (action) => _handleQuoteMenuAction(quote, action),
        child: AkPanel(
          key: ValueKey('quote-${quote.id}'),
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AkContextMenuRegion<String>(
                key: ValueKey('quote-header-context-${quote.id}'),
                enableLongPress: true,
                mobileSheetTitle: quote.sourceLabel,
                itemBuilder: (context, _) =>
                    _quoteMenuEntries(quote, includeHeader: true),
                onSelected: (action) => _handleQuoteMenuAction(quote, action),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        quote.sourceLabel,
                        style: TextStyle(
                          fontSize: AkTypography.sm,
                          fontWeight: FontWeight.w600,
                          color: c.fgSecondary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _formatDate(quote.updatedAt),
                      style: TextStyle(
                        fontSize: AkTypography.xs,
                        color: c.fgMuted,
                      ),
                    ),
                    const SizedBox(width: 2),
                    AkMenuButton<String>(
                      key: ValueKey('quote-more-${quote.id}'),
                      size: AkControlSize.xs,
                      tooltip: '更多操作',
                      mobileSheetTitle: quote.sourceLabel,
                      itemBuilder: (context) =>
                          _quoteMenuEntries(quote, includeHeader: false),
                      onSelected: (action) =>
                          _handleQuoteMenuAction(quote, action),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                decoration: BoxDecoration(
                  color: c.bgSurface2,
                  border: Border(left: BorderSide(color: c.accent, width: 3)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < quote.lines.length; i++) ...[
                      if (i > 0) const SizedBox(height: 8),
                      if (quote.lines[i].speaker.trim().isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: Text(
                            StoryEngine.replaceNickname(
                              quote.lines[i].speaker,
                              widget.doctorName,
                            ),
                            style: TextStyle(
                              fontSize: AkTypography.xs,
                              fontWeight: FontWeight.w700,
                              color: c.accent,
                            ),
                          ),
                        ),
                      SelectableText(
                        StoryEngine.plainText(
                          StoryEngine.replaceNickname(
                            quote.lines[i].text,
                            widget.doctorName,
                          ),
                        ),
                        style: TextStyle(
                          fontSize: AkTypography.md,
                          color: c.fg,
                          height: 1.55,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (quote.note.trim().isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: c.bgInset,
                    border: Border.all(color: c.borderSubtle),
                  ),
                  child: Text(
                    quote.note.trim(),
                    style: TextStyle(
                      fontSize: AkTypography.sm,
                      color: c.fgSecondary,
                      height: 1.5,
                    ),
                  ),
                ),
              ],
              if (quote.tags.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final tag in quote.tags)
                      AkContextMenuRegion<String>(
                        enableLongPress: true,
                        itemBuilder: (context, _) => [
                          AkMenuEntry.header('# $tag'),
                          AkMenuEntry(
                            value: 'filter_tag',
                            icon: Icons.filter_alt_outlined,
                            label: _selectedTag == tag
                                ? '取消按「# $tag」筛选'
                                : '按「# $tag」筛选',
                          ),
                        ],
                        onSelected: (action) {
                          if (action == 'filter_tag') {
                            setState(
                              () =>
                                  _selectedTag = _selectedTag == tag ? '' : tag,
                            );
                          }
                        },
                        child: GestureDetector(
                          onTap: () => setState(
                            () => _selectedTag = _selectedTag == tag ? '' : tag,
                          ),
                          child: AkTag(
                            '# $tag',
                            tone: _selectedTag == tag
                                ? AkTagTone.accent
                                : AkTagTone.accentSoft,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (widget.onReplayQuote != null)
                    AkButton(
                      variant: AkButtonVariant.outline,
                      size: AkControlSize.xs,
                      icon: Icons.play_arrow,
                      label: '回放',
                      onPressed: () => unawaited(_replayQuote(quote)),
                    ),
                  AkButton(
                    variant: AkButtonVariant.outline,
                    size: AkControlSize.xs,
                    icon: Icons.image_outlined,
                    label: '分享图',
                    onPressed: () => unawaited(_shareQuote(quote)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chaptersView() {
    final c = AkControlTheme.colorsOf(context);
    final chapters = widget.collections.chapters;
    if (chapters.isEmpty) {
      return const Center(
        child: AkEmpty(
          icon: Icons.bookmark_border,
          title: '尚未收藏任何章节',
          message: '在剧情馆章节卡片菜单或章节详情页顶栏点击收藏即可添加到这里。',
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.all(20),
      itemCount: chapters.length,
      itemBuilder: (context, index) {
        final fav = chapters[index];
        final matched = _matchGroup(fav);
        final cachedCount = matched == null
            ? 0
            : matched.entries
                  .where((e) => widget.cachedPaths.contains(e.path))
                  .length;
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: AkContextMenuRegion<String>(
            key: ValueKey('fav-chapter-context-${fav.groupId}'),
            enableLongPress: true,
            mobileSheetTitle: matched?.name ?? fav.groupName,
            itemBuilder: (context, _) =>
                _chapterMenuEntries(fav, matched, includeHeader: true),
            onSelected: (action) =>
                _handleChapterMenuAction(fav, matched, action),
            child: AkPanel(
              padding: EdgeInsets.zero,
              child: AkListItem(
                key: ValueKey('fav-chapter-${fav.groupId}'),
                title: Text(
                  matched?.name ?? fav.groupName,
                  style: TextStyle(
                    fontSize: AkTypography.body,
                    fontWeight: FontWeight.w600,
                    color: c.fg,
                  ),
                ),
                subtitle: Text(
                  matched == null
                      ? '目录尚未加载，联网刷新后可直达'
                      : '${matched.entries.length} 幕${cachedCount > 0 ? ' · 已缓存 $cachedCount 幕' : ''}',
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AkMenuButton<String>(
                      size: AkControlSize.sm,
                      tooltip: '${matched?.name ?? fav.groupName}的更多操作',
                      mobileSheetTitle: matched?.name ?? fav.groupName,
                      itemBuilder: (context) => _chapterMenuEntries(
                        fav,
                        matched,
                        includeHeader: false,
                      ),
                      onSelected: (action) =>
                          _handleChapterMenuAction(fav, matched, action),
                    ),
                    if (matched != null)
                      Icon(Icons.chevron_right, size: 18, color: c.fgMuted),
                  ],
                ),
                onTap: matched == null || widget.onOpenChapter == null
                    ? null
                    : () => widget.onOpenChapter!(matched),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _charactersView() {
    final c = AkControlTheme.colorsOf(context);
    final favs = widget.collections.characters;
    if (favs.isEmpty) {
      return const Center(
        child: AkEmpty(
          icon: Icons.person_outline,
          title: '尚未收藏任何人物',
          message: '在人物档案详情页顶栏点击收藏，即可在此快速查看。',
        ),
      );
    }
    _ensureCharacterIndex();
    return FutureBuilder<CharacterIndex>(
      future: _characterIndexFuture,
      builder: (context, snapshot) {
        final index = snapshot.data;
        if (index == null && !snapshot.hasError) {
          return const Center(child: AkSpinner(size: 28));
        }
        return ListView.builder(
          padding: const EdgeInsets.all(20),
          itemCount: favs.length,
          itemBuilder: (context, i) {
            final fav = favs[i];
            final person = index == null ? null : _matchCharacter(index, fav);
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: AkContextMenuRegion<String>(
                key: ValueKey('fav-character-context-${fav.characterId}'),
                enableLongPress: true,
                mobileSheetTitle: person?.name ?? fav.name,
                itemBuilder: (context, _) => _characterMenuEntries(
                  fav,
                  index,
                  person,
                  includeHeader: true,
                ),
                onSelected: (action) =>
                    _handleCharacterMenuAction(fav, index, person, action),
                child: AkPanel(
                  padding: EdgeInsets.zero,
                  child: AkListItem(
                    key: ValueKey('fav-character-${fav.characterId}'),
                    leading: person != null
                        ? SizedBox(
                            width: 44,
                            height: 44,
                            child: CharacterPortrait(
                              store: widget.store,
                              url: person.thumbnailUrl.isNotEmpty
                                  ? person.thumbnailUrl
                                  : person.portraitUrl,
                              name: person.name,
                            ),
                          )
                        : Icon(
                            Icons.person_outline,
                            size: 22,
                            color: c.fgMuted,
                          ),
                    title: Text(
                      person?.name ?? fav.name,
                      style: TextStyle(
                        fontSize: AkTypography.body,
                        fontWeight: FontWeight.w600,
                        color: c.fg,
                      ),
                    ),
                    subtitle: Text(
                      person != null
                          ? [
                              if (person.faction.isNotEmpty) person.faction,
                              '已识别 ${person.storyCount} 幕',
                            ].join(' · ')
                          : (index == null ? '档案加载失败' : '人物档案已变动，未能自动匹配'),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AkMenuButton<String>(
                          size: AkControlSize.sm,
                          tooltip: '${person?.name ?? fav.name}的更多操作',
                          mobileSheetTitle: person?.name ?? fav.name,
                          itemBuilder: (context) => _characterMenuEntries(
                            fav,
                            index,
                            person,
                            includeHeader: false,
                          ),
                          onSelected: (action) => _handleCharacterMenuAction(
                            fav,
                            index,
                            person,
                            action,
                          ),
                        ),
                        if (person != null)
                          Icon(Icons.chevron_right, size: 18, color: c.fgMuted),
                      ],
                    ),
                    onTap: person == null || index == null
                        ? null
                        : () => unawaited(_openCharacterDetail(index, person)),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  String _formatDate(DateTime utc) {
    final local = utc.toLocal();
    final y = local.year.toString().padLeft(4, '0');
    final m = local.month.toString().padLeft(2, '0');
    final d = local.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }
}

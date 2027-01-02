import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/story_index/story_fulltext_panel.dart';
import 'package:arknights_story_player/app/story_index/story_index_format.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/data/story_repository.dart';

/// 统一搜索中枢的结果作用域。
enum StorySearchScope { catalog, lines }

/// 空输入聚焦时展示的示例检索词。
const List<String> storySearchSampleQueries = <String>[
  '巴别塔',
  '维什戴尔',
  '凯尔希 源石',
  'PRTS',
];

/// 统一搜索结果视图：顶部 scope 分段控件 + IndexedStack（剧情目录 / 台词全文）。
class StorySearchHubResults extends StatelessWidget {
  const StorySearchHubResults({
    super.key,
    required this.query,
    required this.scope,
    required this.onScopeChanged,
    required this.catalogGroups,
    required this.catalogEntryCount,
    required this.catalogCardBuilder,
    required this.fulltextStatus,
    required this.fulltextPanel,
    required this.onClearSearch,
    this.personName,
  });

  final String query;
  final StorySearchScope scope;
  final ValueChanged<StorySearchScope> onScopeChanged;
  final List<StoryGroup> catalogGroups;
  final int catalogEntryCount;
  final Widget Function(StoryGroup group) catalogCardBuilder;
  final StoryFulltextStatus fulltextStatus;
  final Widget fulltextPanel;
  final VoidCallback onClearSearch;
  final String? personName;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final linesSelected = scope == StorySearchScope.lines;

    Widget? linesBadge;
    if (fulltextStatus.searching || fulltextStatus.loadingEngine) {
      linesBadge = AkSpinner(
        size: 11,
        color: linesSelected ? c.accentFg : c.accent,
      );
    } else if (!fulltextStatus.hasNotice &&
        (fulltextStatus.matchedStories != null ||
            fulltextStatus.matchedExtra != null)) {
      final storyCount = fulltextStatus.matchedStories ?? 0;
      final extraCount = fulltextStatus.matchedExtra ?? 0;
      final badgeText = extraCount > 0 && storyCount == 0
          ? '$extraCount条'
          : (extraCount > 0 ? '$storyCount幕+$extraCount' : '$storyCount幕');
      linesBadge = Container(
        key: const Key('search-scope-lines-badge'),
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        decoration: BoxDecoration(
          color: linesSelected
              ? c.accentFg.withValues(alpha: 0.18)
              : c.accentSubtle,
          borderRadius: AkRadius.none,
        ),
        child: Text(
          badgeText,
          style: AkTypography.tacticalCode.copyWith(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            color: linesSelected ? c.accentFg : c.accent,
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          decoration: BoxDecoration(
            color: c.bgSurface,
            border: Border(bottom: BorderSide(color: c.borderSubtle)),
          ),
          child: AkSegmentedControl<StorySearchScope>(
            key: const Key('story-search-scope'),
            expand: true,
            selected: scope,
            onChanged: onScopeChanged,
            segments: [
              const AkSegment(
                key: Key('search-scope-catalog'),
                value: StorySearchScope.catalog,
                label: '剧情目录',
                icon: Icons.library_books_outlined,
              ),
              AkSegment(
                key: const Key('search-scope-lines'),
                value: StorySearchScope.lines,
                label: '全文检索',
                icon: Icons.manage_search,
                trailing: linesBadge,
              ),
            ],
          ),
        ),
        Expanded(
          child: IndexedStack(
            index: scope == StorySearchScope.catalog ? 0 : 1,
            children: [_buildCatalogScope(context), fulltextPanel],
          ),
        ),
      ],
    );
  }

  Widget _buildCatalogScope(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final trimmed = query.trim();
    final lineHits = fulltextStatus.matchedStories ?? 0;
    final hasLineHits = !fulltextStatus.hasNotice && lineHits > 0;

    if (catalogGroups.isEmpty) {
      if (trimmed.isEmpty && personName != null) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: AkEmpty(
              icon: Icons.person_search,
              title: '正在查看「$personName」的台词',
              message: '输入关键词可同时检索剧情目录，或直接切换回台词全文。',
              action: AkButton(
                key: const Key('search-cross-scope-cta'),
                variant: AkButtonVariant.primary,
                size: AkControlSize.sm,
                icon: Icons.manage_search,
                label: '查看台词全文',
                onPressed: () => onScopeChanged(StorySearchScope.lines),
              ),
            ),
          ),
        );
      }

      if (hasLineHits) {
        return Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.library_books_outlined,
                    size: 32,
                    color: c.fgMuted,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '没有名为「$trimmed」的剧情',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.md,
                      fontWeight: FontWeight.w700,
                      color: c.fg,
                    ),
                  ),
                  const SizedBox(height: 16),
                  _crossScopeCtaCard(
                    context,
                    query: trimmed,
                    matchedStories: lineHits,
                    prominent: true,
                  ),
                ],
              ),
            ),
          ),
        );
      }

      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: AkEmpty(
            icon: Icons.search_off,
            title: trimmed.isEmpty ? '没有匹配的剧情' : '没有找到「$trimmed」',
            message: fulltextStatus.searching || fulltextStatus.loadingEngine
                ? '正在检索台词全文…'
                : '建议：检查错别字 / 用更短的词 / 用空格拆分多词',
            action: Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                AkButton(
                  variant: AkButtonVariant.outline,
                  size: AkControlSize.sm,
                  label: '清空搜索',
                  onPressed: onClearSearch,
                ),
                if (fulltextStatus.hasNotice)
                  AkButton(
                    key: const Key('search-cross-scope-cta'),
                    variant: AkButtonVariant.ghost,
                    size: AkControlSize.sm,
                    label: '查看台词全文',
                    onPressed: () => onScopeChanged(StorySearchScope.lines),
                  ),
              ],
            ),
          ),
        ),
      );
    }

    return CustomScrollView(
      key: const PageStorageKey('search-catalog-results'),
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
            child: Text(
              '命中 ${catalogGroups.length} 个章节 · $catalogEntryCount 部剧情',
              style: TextStyle(color: c.fgMuted, fontSize: AkTypography.sm),
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
          sliver: SliverList.builder(
            itemCount: catalogGroups.length,
            itemBuilder: (context, index) =>
                catalogCardBuilder(catalogGroups[index]),
          ),
        ),
        if (hasLineHits && trimmed.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
              child: _crossScopeCtaCard(
                context,
                query: trimmed,
                matchedStories: lineHits,
                prominent: false,
              ),
            ),
          ),
        const SliverToBoxAdapter(
          child: SafeArea(
            top: false,
            left: false,
            right: false,
            child: SizedBox(height: 12),
          ),
        ),
      ],
    );
  }

  Widget _crossScopeCtaCard(
    BuildContext context, {
    required String query,
    required int matchedStories,
    required bool prominent,
  }) {
    final c = AkControlTheme.colorsOf(context);
    return Container(
      key: const Key('search-cross-scope-cta'),
      padding: EdgeInsets.all(prominent ? 16 : 12),
      decoration: BoxDecoration(
        color: prominent ? c.accentSubtle : c.bgSurface,
        border: Border.all(color: prominent ? c.accent : c.borderStrong),
        borderRadius: AkRadius.none,
      ),
      child: Row(
        children: [
          Icon(
            Icons.auto_awesome_outlined,
            size: prominent ? 20 : 16,
            color: c.accent,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!prominent)
                  Text(
                    '想找的是台词？',
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.xs,
                      fontWeight: FontWeight.w700,
                      color: c.fgSecondary,
                    ),
                  ),
                Text(
                  prominent
                      ? '「$query」在 $matchedStories 幕台词中出现过'
                      : '「$query」在 $matchedStories 幕台词中出现',
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: prominent ? AkTypography.md : AkTypography.sm,
                    fontWeight: prominent ? FontWeight.w700 : FontWeight.w500,
                    color: c.fg,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          AkButton(
            key: const Key('search-cross-scope-cta-button'),
            variant: prominent
                ? AkButtonVariant.primary
                : AkButtonVariant.outline,
            size: AkControlSize.sm,
            label: '查看台词命中 →',
            onPressed: () => onScopeChanged(StorySearchScope.lines),
          ),
        ],
      ),
    );
  }
}

/// 联想条目：剧情名候选。
class _StorySuggestion {
  const _StorySuggestion({required this.label, required this.subtitle});
  final String label;
  final String subtitle;
}

/// 搜索框下方的历史 + 联想浮层。
/// 使用 `TextFieldTapRegion` 包裹，点击条目时不会因输入框先失焦而吞掉点击事件。
class StorySearchSuggestionsOverlay extends StatelessWidget {
  const StorySearchSuggestionsOverlay({
    super.key,
    required this.query,
    required this.history,
    required this.groups,
    required this.speakers,
    required this.onSelectQuery,
    required this.onSelectSpeaker,
    required this.onRemoveHistory,
    required this.onClearHistory,
    required this.onDismiss,
  });

  final String query;
  final List<String> history;
  final List<StoryGroup> groups;
  final List<SpeakerEntry> speakers;
  final ValueChanged<String> onSelectQuery;
  final ValueChanged<SpeakerEntry> onSelectSpeaker;
  final ValueChanged<String> onRemoveHistory;
  final VoidCallback onClearHistory;
  final VoidCallback onDismiss;

  String _groupTypeLabel(String? entryType) => switch (entryType) {
    'MAINLINE' => '主线篇章',
    'ACTIVITY' => '支线活动',
    'MINI_ACTIVITY' => '微型故事集',
    'GAMEPLAY' => '玩法衍生',
    _ => '其他档案',
  };

  List<_StorySuggestion> _matchStories(String lowerQuery) {
    final results = <_StorySuggestion>[];
    final seen = <String>{};
    for (final group in groups) {
      if (results.length >= 5) break;
      if (group.name.toLowerCase().contains(lowerQuery) &&
          seen.add(group.name)) {
        results.add(
          _StorySuggestion(
            label: group.name,
            subtitle: _groupTypeLabel(group.entryType),
          ),
        );
      }
    }
    if (results.length < 5) {
      for (final group in groups) {
        if (results.length >= 5) break;
        for (final entry in group.entries) {
          if (results.length >= 5) break;
          if (entry.title.toLowerCase().contains(lowerQuery) &&
              seen.add(entry.title)) {
            results.add(
              _StorySuggestion(label: entry.title, subtitle: group.name),
            );
          }
        }
      }
    }
    return results;
  }

  List<SpeakerEntry> _matchSpeakers(String lowerQuery) {
    final results = <SpeakerEntry>[];
    final seenNames = <String>{};
    for (final speaker in speakers) {
      if (results.length >= 4) break;
      final name = speaker.rawName.trim();
      if (name.isEmpty) continue;
      if (name.toLowerCase().contains(lowerQuery) && seenNames.add(name)) {
        results.add(speaker);
      }
    }
    return results;
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final trimmed = query.trim();
    final lower = trimmed.toLowerCase();

    final matchedHistory = trimmed.isEmpty
        ? history
        : history
              .where((item) => item.toLowerCase().contains(lower))
              .take(3)
              .toList();
    final storySuggestions = trimmed.isEmpty
        ? const <_StorySuggestion>[]
        : _matchStories(lower);
    final speakerSuggestions = trimmed.isEmpty
        ? const <SpeakerEntry>[]
        : _matchSpeakers(lower);

    final showSamples = trimmed.isEmpty;
    final hasAnyContent =
        showSamples ||
        matchedHistory.isNotEmpty ||
        storySuggestions.isNotEmpty ||
        speakerSuggestions.isNotEmpty;

    if (!hasAnyContent) {
      return const SizedBox.shrink();
    }

    return Positioned.fill(
      child: Stack(
        children: [
          GestureDetector(
            key: const Key('search-suggestions-backdrop'),
            behavior: HitTestBehavior.translucent,
            onTap: onDismiss,
            child: Container(color: Colors.black.withValues(alpha: 0.25)),
          ),
          Positioned.fill(
            child: LayoutBuilder(
              builder: (context, constraints) => Align(
                alignment: Alignment.topCenter,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: TextFieldTapRegion(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: constraints.maxHeight.clamp(0.0, 360.0),
                      ),
                      child: Material(
                        color: c.bgSurface,
                        elevation: 6,
                        shape: Border.all(color: c.borderStrong),
                        child: SingleChildScrollView(
                          key: const Key('search-suggestions-panel'),
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (matchedHistory.isNotEmpty) ...[
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    12,
                                    2,
                                    8,
                                    4,
                                  ),
                                  child: Row(
                                    children: [
                                      Text(
                                        '历史搜索',
                                        style: TextStyle(
                                          fontFamily: AkTypography.sans,
                                          fontSize: AkTypography.xs,
                                          fontWeight: FontWeight.w700,
                                          color: c.fgMuted,
                                        ),
                                      ),
                                      const Spacer(),
                                      if (trimmed.isEmpty)
                                        AkButton(
                                          key: const Key(
                                            'search-history-clear',
                                          ),
                                          variant: AkButtonVariant.ghost,
                                          size: AkControlSize.xs,
                                          label: '清空',
                                          onPressed: onClearHistory,
                                        ),
                                    ],
                                  ),
                                ),
                                for (final item in matchedHistory)
                                  AkContextMenuRegion<String>(
                                    key: ValueKey(
                                      'search-history-context-$item',
                                    ),
                                    enableLongPress: true,
                                    itemBuilder: (context, _) => [
                                      AkMenuEntry.header(item),
                                      const AkMenuEntry(
                                        value: 'search',
                                        icon: Icons.search,
                                        label: '填入搜索',
                                      ),
                                      const AkMenuEntry(
                                        value: 'remove',
                                        icon: Icons.delete_outline,
                                        label: '移除此条历史',
                                      ),
                                      if (history.length > 1) ...[
                                        const AkMenuEntry.divider(),
                                        const AkMenuEntry(
                                          value: 'clear_all',
                                          icon: Icons.clear_all,
                                          danger: true,
                                          label: '清空全部历史',
                                        ),
                                      ],
                                    ],
                                    onSelected: (action) => switch (action) {
                                      'search' => onSelectQuery(item),
                                      'remove' => onRemoveHistory(item),
                                      'clear_all' => onClearHistory(),
                                      _ => null,
                                    },
                                    child: _SuggestionRow(
                                      key: ValueKey('search-history-$item'),
                                      icon: Icons.history,
                                      title: item,
                                      onTap: () => onSelectQuery(item),
                                      trailing: AkIconButton(
                                        size: AkControlSize.xs,
                                        tooltip: '移除历史',
                                        icon: Icons.close,
                                        onPressed: () => onRemoveHistory(item),
                                      ),
                                    ),
                                  ),
                              ],
                              if (showSamples) ...[
                                if (matchedHistory.isNotEmpty)
                                  Divider(height: 12, color: c.borderSubtle),
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    12,
                                    4,
                                    12,
                                    8,
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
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
                                          for (final sample
                                              in storySearchSampleQueries)
                                            AkButton(
                                              key: ValueKey(
                                                'search-sample-$sample',
                                              ),
                                              variant: AkButtonVariant.outline,
                                              size: AkControlSize.xs,
                                              label: sample,
                                              onPressed: () =>
                                                  onSelectQuery(sample),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                              if (storySuggestions.isNotEmpty ||
                                  speakerSuggestions.isNotEmpty) ...[
                                if (matchedHistory.isNotEmpty)
                                  Divider(height: 12, color: c.borderSubtle),
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    12,
                                    2,
                                    12,
                                    4,
                                  ),
                                  child: Text(
                                    '联想',
                                    style: TextStyle(
                                      fontFamily: AkTypography.sans,
                                      fontSize: AkTypography.xs,
                                      fontWeight: FontWeight.w700,
                                      color: c.fgMuted,
                                    ),
                                  ),
                                ),
                                for (final story in storySuggestions)
                                  _SuggestionRow(
                                    key: ValueKey(
                                      'search-suggest-story-${story.label}',
                                    ),
                                    icon: Icons.menu_book_outlined,
                                    title: '剧情 · ${story.label}',
                                    subtitle: story.subtitle,
                                    onTap: () => onSelectQuery(story.label),
                                  ),
                                for (final speaker in speakerSuggestions)
                                  _SuggestionRow(
                                    key: ValueKey(
                                      'search-suggest-speaker-${speaker.rawName}',
                                    ),
                                    icon: Icons.person_outline,
                                    title: '说话人 · ${speaker.rawName}',
                                    subtitle: '在台词全文中按说话人筛选',
                                    accentIcon: true,
                                    onTap: () => onSelectSpeaker(speaker),
                                  ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SuggestionRow extends StatelessWidget {
  const _SuggestionRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.accentIcon = false,
    this.trailing,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final bool accentIcon;
  final Widget? trailing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(icon, size: 16, color: accentIcon ? c.accent : c.fgMuted),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.sm,
                      color: c.fg,
                    ),
                  ),
                  if (subtitle != null && subtitle!.isNotEmpty)
                    Text(
                      subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.xs,
                        color: c.fgMuted,
                      ),
                    ),
                ],
              ),
            ),
            if (trailing != null)
              trailing!
            else
              Icon(Icons.north_west, size: 14, color: c.fgMuted),
          ],
        ),
      ),
    );
  }
}

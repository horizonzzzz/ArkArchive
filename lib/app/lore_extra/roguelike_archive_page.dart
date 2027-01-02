import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/character/character_archive_widgets.dart';
import 'package:arknights_story_player/app/collections/collections_model.dart';
import 'package:arknights_story_player/app/collections/collections_store.dart';
import 'package:arknights_story_player/app/collections/quote_editor_dialog.dart';
import 'package:arknights_story_player/app/lore_extra/roguelike_archive_data.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';

enum RoguelikeArchiveTab { relics, squads, endings }

class RoguelikeArchivePage extends StatefulWidget {
  const RoguelikeArchivePage({
    super.key,
    required this.repository,
    required this.store,
    this.collections,
    this.onOpenCharacter,
    this.onBack,
    this.initialTopicId,
    this.initialTab = RoguelikeArchiveTab.relics,
    this.highlightEntryId,
    this.embedded = false,
    this.headerTitleWidget,
    this.headerTrailing,
  });

  final RoguelikeRepository repository;
  final AssetStore store;
  final CollectionsStore? collections;
  final ValueChanged<String>? onOpenCharacter;
  final VoidCallback? onBack;
  final String? initialTopicId;
  final RoguelikeArchiveTab initialTab;
  final String? highlightEntryId;
  final bool embedded;
  final Widget? headerTitleWidget;
  final Widget? headerTrailing;

  @override
  State<RoguelikeArchivePage> createState() => _RoguelikeArchivePageState();
}

class _RoguelikeArchivePageState extends State<RoguelikeArchivePage> {
  late Future<RoguelikeIndex> _indexFuture = widget.repository.loadIndex();
  Future<RoguelikeTopicDetail>? _topicFuture;
  String _selectedTopicId = '';
  late RoguelikeArchiveTab _tab = widget.initialTab;
  String _query = '';
  final TextEditingController _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _ensureTopicSelected(RoguelikeIndex index) {
    if (_selectedTopicId.isNotEmpty || index.topics.isEmpty) return;
    final initial = widget.initialTopicId ?? '';
    if (initial.isNotEmpty && index.topics.any((t) => t.id == initial)) {
      _selectedTopicId = initial;
    } else {
      _selectedTopicId = index.topics.last.id;
    }
    _topicFuture = widget.repository.loadTopic(_selectedTopicId);
  }

  void _selectTopic(String topicId) {
    if (_selectedTopicId == topicId) return;
    setState(() {
      _selectedTopicId = topicId;
      _topicFuture = widget.repository.loadTopic(topicId);
    });
  }

  Future<void> _copyText(String source, String body) async {
    try {
      await Clipboard.setData(ClipboardData(text: '【$source】\n$body'));
      if (mounted) {
        AkToast.show(context, '已复制内容与出处', tone: AkToastTone.success);
      }
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '复制失败，请重试', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _bookmarkText({
    required String storyPath,
    required String chapterName,
    required String storyTitle,
    required String text,
  }) async {
    final collections = widget.collections;
    if (collections == null) return;
    final result = await showQuoteEditorDialog(
      context: context,
      sourceLabel: '$chapterName · $storyTitle',
      selectedLines: [QuoteLine(type: 'narration', text: text)],
      suggestedTags: collections.allTags,
      doctorName: widget.store.playbackSettings.effectiveDoctorName,
    );
    if (result == null || !mounted) return;
    try {
      await collections.saveQuote(
        storyPath: storyPath,
        chapterName: chapterName,
        storyTitle: storyTitle,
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

  Future<void> _zoomRelicIcon(RoguelikeRelic relic) async {
    if (relic.iconUrl.isEmpty) return;
    await showAkDialog<void>(
      context: context,
      barrierColor: AkSemantic.hudOverlay.bgOverlay,
      builder: (context) => AkHudScope(
        child: Dialog.fullscreen(
          backgroundColor: AkEditorStageTokens.stageBackdrop,
          child: Scaffold(
            backgroundColor: AkEditorStageTokens.stageBackdrop,
            appBar: AkAppBar(title: relic.name),
            body: InteractiveViewer(
              minScale: 1,
              maxScale: 4,
              child: Center(
                child: SizedBox(
                  width: 320,
                  height: 320,
                  child: CharacterPortrait(
                    store: widget.store,
                    url: relic.iconUrl,
                    name: relic.name,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _rarityLabel(String raw) => switch (raw.toUpperCase()) {
    'SUPER_RARE' => '珍奇',
    'RARE' => '稀有',
    'NORMAL' => '普通',
    _ => '',
  };

  Widget _relicsView(RoguelikeTopicDetail topic) {
    final c = AkControlTheme.colorsOf(context);
    final q = _query.trim().toLowerCase();
    final items = topic.relics.where((r) {
      if (q.isEmpty) return true;
      return r.name.toLowerCase().contains(q) ||
          r.description.toLowerCase().contains(q) ||
          r.usage.toLowerCase().contains(q) ||
          r.orderId.toLowerCase().contains(q);
    }).toList();

    if (items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('没有匹配的收藏品。', style: TextStyle(color: c.fgMuted)),
        ),
      );
    }

    return ListView.separated(
      key: PageStorageKey('roguelike-relics-${topic.id}'),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
      itemCount: items.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final relic = items[index];
        final highlighted =
            widget.highlightEntryId != null &&
            widget.highlightEntryId == relic.id;
        final rarityText = _rarityLabel(relic.rarity);
        final sourceLabel = '${topic.name} · 收藏品「${relic.name}」';
        final fullText = [
          if (relic.description.isNotEmpty) relic.description,
          if (relic.usage.isNotEmpty) '效果：${relic.usage}',
        ].join('\n');
        return AkPanel(
          key: ValueKey('roguelike-relic-${relic.id}'),
          borderColor: highlighted ? c.accent : null,
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              GestureDetector(
                onTap: relic.iconUrl.isEmpty
                    ? null
                    : () => unawaited(_zoomRelicIcon(relic)),
                child: Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    color: c.bgSurface2,
                    border: Border.all(color: c.borderSubtle),
                  ),
                  child: relic.iconUrl.isEmpty
                      ? Icon(
                          Icons.inventory_2_outlined,
                          size: 26,
                          color: c.fgMuted,
                        )
                      : CharacterPortrait(
                          store: widget.store,
                          url: relic.iconUrl,
                          name: relic.name,
                          fit: BoxFit.contain,
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (relic.orderId.isNotEmpty)
                          AkTag('#${relic.orderId}', tone: AkTagTone.subtle),
                        Text(
                          relic.name,
                          style: TextStyle(
                            fontSize: AkTypography.base,
                            fontWeight: FontWeight.w700,
                            color: c.fg,
                          ),
                        ),
                        if (rarityText.isNotEmpty)
                          AkTag(rarityText, tone: AkTagTone.outline),
                      ],
                    ),
                    if (relic.description.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      SelectableText(
                        relic.description,
                        style: TextStyle(
                          fontSize: AkTypography.md,
                          height: AkTypography.lhBody,
                          color: c.fg,
                        ),
                      ),
                    ],
                    if (relic.usage.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: c.bgSurface2,
                          border: Border(
                            left: BorderSide(color: c.accent, width: 2),
                          ),
                        ),
                        child: SelectableText(
                          relic.usage,
                          style: TextStyle(
                            fontSize: AkTypography.sm,
                            height: 1.5,
                            color: c.fgSecondary,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      alignment: WrapAlignment.end,
                      children: [
                        AkButton(
                          variant: AkButtonVariant.ghost,
                          size: AkControlSize.xs,
                          icon: Icons.copy_outlined,
                          label: '复制出处',
                          onPressed: () =>
                              unawaited(_copyText(sourceLabel, fullText)),
                        ),
                        if (widget.collections != null &&
                            relic.description.isNotEmpty)
                          AkButton(
                            variant: AkButtonVariant.ghost,
                            size: AkControlSize.xs,
                            icon: Icons.bookmark_add_outlined,
                            label: '收藏摘录',
                            onPressed: () => unawaited(
                              _bookmarkText(
                                storyPath:
                                    'roguelike://${topic.id}/relic/${relic.id}',
                                chapterName: '${topic.name} · 收藏品',
                                storyTitle: relic.name,
                                text: relic.description,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _squadsView(RoguelikeTopicDetail topic) {
    final c = AkControlTheme.colorsOf(context);
    final q = _query.trim().toLowerCase();
    final items = topic.squads.where((s) {
      if (q.isEmpty) return true;
      if (s.name.toLowerCase().contains(q) ||
          s.description.toLowerCase().contains(q)) {
        return true;
      }
      if (s.members.any((m) => m.name.toLowerCase().contains(q))) return true;
      for (final chat in s.chats) {
        if (chat.desc.toLowerCase().contains(q)) return true;
        if (chat.lines.any(
          (l) =>
              l.text.toLowerCase().contains(q) ||
              l.speaker.toLowerCase().contains(q),
        )) {
          return true;
        }
      }
      return false;
    }).toList();

    if (items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('没有匹配的月度小队谈话。', style: TextStyle(color: c.fgMuted)),
        ),
      );
    }

    return ListView.separated(
      key: PageStorageKey('roguelike-squads-${topic.id}'),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
      itemCount: items.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final squad = items[index];
        final highlighted =
            widget.highlightEntryId != null &&
            widget.highlightEntryId == squad.id;
        final subtitleParts = <String>[
          if (squad.dateLabel.isNotEmpty) squad.dateLabel,
          if (squad.members.isNotEmpty)
            squad.members.map((m) => m.name).join(' / '),
        ];
        return AkAccordion(
          key: ValueKey('roguelike-squad-${topic.id}-${squad.id}'),
          initiallyExpanded: highlighted || index == 0,
          title: squad.name,
          subtitle: subtitleParts.join(' · '),
          children: [
            if (squad.members.isNotEmpty) ...[
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final member in squad.members)
                    AkChip(
                      label: member.name,
                      selected: false,
                      onTap:
                          widget.onOpenCharacter != null &&
                              member.personId.isNotEmpty
                          ? () => widget.onOpenCharacter!(member.personId)
                          : null,
                    ),
                ],
              ),
              const SizedBox(height: 10),
            ],
            if (squad.description.isNotEmpty) ...[
              SelectableText(
                squad.description,
                style: TextStyle(
                  fontSize: AkTypography.md,
                  height: AkTypography.lhBody,
                  color: c.fgSecondary,
                ),
              ),
              const SizedBox(height: 12),
            ],
            for (var i = 0; i < squad.chats.length; i++) ...[
              if (i > 0) const SizedBox(height: 12),
              _chatSection(topic, squad, squad.chats[i], i + 1),
            ],
          ],
        );
      },
    );
  }

  Widget _chatSection(
    RoguelikeTopicDetail topic,
    RoguelikeMonthlySquad squad,
    RoguelikeMonthlyChat chat,
    int order,
  ) {
    final c = AkControlTheme.colorsOf(context);
    final floorTitle = chat.floor > 0 ? '第 ${chat.floor} 层谈话' : '谈话 #$order';
    final body = chat.lines
        .map((l) => l.speaker.isEmpty ? l.text : '${l.speaker}：${l.text}')
        .join('\n');
    return AkPanel(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              AkTag(floorTitle, tone: AkTagTone.accentSoft),
              if (chat.desc.isNotEmpty) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    chat.desc,
                    style: TextStyle(
                      fontSize: AkTypography.sm,
                      color: c.fgSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (chat.lines.isEmpty) ...[
            const SizedBox(height: 8),
            Text(
              '本段谈话暂无已收录正文。',
              style: TextStyle(fontSize: AkTypography.sm, color: c.fgMuted),
            ),
          ] else ...[
            const SizedBox(height: 8),
            for (final line in chat.lines)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: line.kind == 'section'
                    ? Text(
                        line.text,
                        style: TextStyle(
                          fontSize: AkTypography.sm,
                          fontWeight: FontWeight.w700,
                          color: c.accent,
                        ),
                      )
                    : SelectableText(
                        line.speaker.isEmpty
                            ? line.text
                            : '${line.speaker}：${line.text}',
                        style: TextStyle(
                          fontSize: AkTypography.md,
                          height: 1.6,
                          color: c.fg,
                        ),
                      ),
              ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: AkButton(
                variant: AkButtonVariant.ghost,
                size: AkControlSize.xs,
                icon: Icons.copy_outlined,
                label: '复制谈话',
                onPressed: () => unawaited(
                  _copyText('${topic.name} · ${squad.name} · $floorTitle', body),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _endingsView(RoguelikeTopicDetail topic) {
    final c = AkControlTheme.colorsOf(context);
    final q = _query.trim().toLowerCase();
    final items = topic.endings.where((e) {
      if (q.isEmpty) return true;
      return e.name.toLowerCase().contains(q) ||
          e.description.toLowerCase().contains(q) ||
          e.changeDesc.toLowerCase().contains(q) ||
          e.entries.any(
            (entry) =>
                entry.title.toLowerCase().contains(q) ||
                entry.text.toLowerCase().contains(q),
          );
    }).toList();

    if (items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('没有匹配的结局记录。', style: TextStyle(color: c.fgMuted)),
        ),
      );
    }

    return ListView.separated(
      key: PageStorageKey('roguelike-endings-${topic.id}'),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
      itemCount: items.length,
      separatorBuilder: (_, _) => const SizedBox(height: 12),
      itemBuilder: (context, index) {
        final ending = items[index];
        final highlighted =
            widget.highlightEntryId != null &&
            widget.highlightEntryId == ending.id;
        final sourceLabel = '${topic.name} · 结局「${ending.name}」';
        final fullText = [
          if (ending.description.isNotEmpty) ending.description,
          if (ending.changeDesc.isNotEmpty) ending.changeDesc,
        ].join('\n\n');
        return AkPanel(
          key: ValueKey('roguelike-ending-${ending.id}'),
          borderColor: highlighted ? c.accent : null,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  AkTag('结局 ${index + 1}', tone: AkTagTone.accentSoft),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      ending.name,
                      style: TextStyle(
                        fontSize: AkTypography.lg,
                        fontWeight: FontWeight.w700,
                        color: c.fg,
                      ),
                    ),
                  ),
                ],
              ),
              if (ending.description.isNotEmpty) ...[
                const SizedBox(height: 10),
                SelectableText(
                  ending.description,
                  style: TextStyle(
                    fontSize: AkTypography.md,
                    height: AkTypography.lhBody,
                    color: c.fg,
                  ),
                ),
              ],
              if (ending.changeDesc.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: c.bgSurface2,
                    border: Border(left: BorderSide(color: c.accent, width: 2)),
                  ),
                  child: SelectableText(
                    ending.changeDesc,
                    style: TextStyle(
                      fontSize: AkTypography.sm,
                      height: 1.55,
                      color: c.fgSecondary,
                    ),
                  ),
                ),
              ],
              if (ending.entries.isNotEmpty) ...[
                const SizedBox(height: 10),
                for (final entry in ending.entries)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: AkAccordion(
                      key: ValueKey('ending-entry-${entry.id}'),
                      initiallyExpanded: highlighted,
                      title: entry.title.isEmpty ? '结局记录' : entry.title,
                      children: [
                        SelectableText(
                          entry.text,
                          style: TextStyle(
                            fontSize: AkTypography.md,
                            height: AkTypography.lhBody,
                            color: c.fg,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                alignment: WrapAlignment.end,
                children: [
                  if (fullText.isNotEmpty)
                    AkButton(
                      variant: AkButtonVariant.ghost,
                      size: AkControlSize.xs,
                      icon: Icons.copy_outlined,
                      label: '复制结局文案',
                      onPressed: () =>
                          unawaited(_copyText(sourceLabel, fullText)),
                    ),
                  if (widget.collections != null &&
                      ending.description.isNotEmpty)
                    AkButton(
                      variant: AkButtonVariant.ghost,
                      size: AkControlSize.xs,
                      icon: Icons.bookmark_add_outlined,
                      label: '收藏摘录',
                      onPressed: () => unawaited(
                        _bookmarkText(
                          storyPath:
                              'roguelike://${topic.id}/ending/${ending.id}',
                          chapterName: '${topic.name} · 结局记录',
                          storyTitle: ending.name,
                          text: ending.description,
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildTabBar(RoguelikeTopicDetail? detail) => AkTabs(
    selectedIndex: _tab.index,
    onSelected: (i) => setState(() => _tab = RoguelikeArchiveTab.values[i]),
    items: [
      AkTabItem(
        key: const Key('roguelike-tab-relics'),
        label: '收藏品',
        badge: detail == null || detail.relics.isEmpty
            ? null
            : '${detail.relics.length}',
      ),
      AkTabItem(
        key: const Key('roguelike-tab-squads'),
        label: '月度小队谈话',
        badge: detail == null || detail.squads.isEmpty
            ? null
            : '${detail.squads.length}',
      ),
      AkTabItem(
        key: const Key('roguelike-tab-endings'),
        label: '结局记录',
        badge: detail == null || detail.endings.isEmpty
            ? null
            : '${detail.endings.length}',
      ),
    ],
  );

  Widget _buildEmbedded(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return FutureBuilder<RoguelikeIndex>(
      future: _indexFuture,
      builder: (context, snapshot) {
        final index = snapshot.data;
        if (index != null && index.topics.isNotEmpty) {
          _ensureTopicSelected(index);
        }
        return FutureBuilder<RoguelikeTopicDetail>(
          future: _topicFuture,
          builder: (context, detailSnap) {
            final detail = detailSnap.data;
            final currentSummary = index?.topics
                .where((t) => t.id == _selectedTopicId)
                .firstOrNull;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AkPageHeader(
                  key: const Key('roguelike-header'),
                  title: '集成战略',
                  titleWidget: widget.headerTitleWidget,
                  trailing: widget.headerTrailing,
                  bottom: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AkInput(
                        key: const Key('roguelike-search-input'),
                        controller: _searchController,
                        prefixIcon: Icons.search,
                        hintText: '筛选收藏品、谈话或结局文案',
                        onChanged: (value) => setState(() => _query = value),
                      ),
                      const SizedBox(height: 8),
                      _buildTabBar(detail),
                    ],
                  ),
                ),
                Expanded(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1080),
                      child: snapshot.hasError
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: AkEmpty(
                                  icon: Icons.folder_off_outlined,
                                  title: '集成战略档案暂时无法读取',
                                  message: '请重试；若仍失败，请确认应用内置资源完整。',
                                  action: AkButton(
                                    variant: AkButtonVariant.primary,
                                    size: AkControlSize.sm,
                                    label: '重试',
                                    onPressed: () => setState(() {
                                      _indexFuture = widget.repository
                                          .loadIndex(reload: true);
                                    }),
                                  ),
                                ),
                              ),
                            )
                          : index == null
                          ? const Center(child: AkSpinner(size: 28))
                          : index.topics.isEmpty
                          ? const Center(
                              child: AkEmpty(
                                icon: Icons.explore_off_outlined,
                                title: '暂无集成战略档案数据',
                                message: '后续更新数据后将在此展示各期收藏品、月度小队谈话与结局记录。',
                              ),
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    20,
                                    12,
                                    20,
                                    6,
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      AkSelect<String>(
                                        key: const Key(
                                          'roguelike-topic-select',
                                        ),
                                        value: _selectedTopicId,
                                        expand: true,
                                        mobileSheetTitle: '选择集成战略主题',
                                        items: [
                                          for (final t in index.topics)
                                            AkMenuEntry(
                                              value: t.id,
                                              label: t.name,
                                            ),
                                        ],
                                        onChanged: (id) {
                                          if (id != null) _selectTopic(id);
                                        },
                                      ),
                                      if (currentSummary != null &&
                                          currentSummary
                                              .lineText
                                              .isNotEmpty) ...[
                                        const SizedBox(height: 8),
                                        Text(
                                          currentSummary.lineText,
                                          style: TextStyle(
                                            fontSize: AkTypography.sm,
                                            color: c.fgMuted,
                                            height: 1.5,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                Expanded(
                                  child: detailSnap.hasError
                                      ? Center(
                                          child: AkEmpty(
                                            icon: Icons.error_outline,
                                            title: '主题档案读取失败',
                                            message: '请重试加载当前主题。',
                                            action: AkButton(
                                              variant: AkButtonVariant.primary,
                                              size: AkControlSize.sm,
                                              label: '重试',
                                              onPressed: () => setState(() {
                                                _topicFuture = widget.repository
                                                    .loadTopic(
                                                      _selectedTopicId,
                                                      reload: true,
                                                    );
                                              }),
                                            ),
                                          ),
                                        )
                                      : detail == null
                                      ? const Center(child: AkSpinner(size: 28))
                                      : switch (_tab) {
                                          RoguelikeArchiveTab.relics =>
                                            _relicsView(detail),
                                          RoguelikeArchiveTab.squads =>
                                            _squadsView(detail),
                                          RoguelikeArchiveTab.endings =>
                                            _endingsView(detail),
                                        },
                                ),
                              ],
                            ),
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.embedded) return _buildEmbedded(context);
    final c = AkControlTheme.colorsOf(context);
    return Scaffold(
      appBar: AkAppBar(
        title: '集成战略档案',
        leading: widget.onBack != null
            ? AkIconButton(
                size: AkControlSize.sm,
                tooltip: '返回',
                icon: Icons.arrow_back,
                onPressed: widget.onBack,
              )
            : null,
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1080),
            child: FutureBuilder<RoguelikeIndex>(
              future: _indexFuture,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: AkEmpty(
                        icon: Icons.folder_off_outlined,
                        title: '集成战略档案暂时无法读取',
                        message: '请重试；若仍失败，请确认应用内置资源完整。',
                        action: AkButton(
                          variant: AkButtonVariant.primary,
                          size: AkControlSize.sm,
                          label: '重试',
                          onPressed: () => setState(() {
                            _indexFuture = widget.repository.loadIndex(
                              reload: true,
                            );
                          }),
                        ),
                      ),
                    ),
                  );
                }
                final index = snapshot.data;
                if (index == null) {
                  return const Center(child: AkSpinner(size: 28));
                }
                if (index.topics.isEmpty) {
                  return const Center(
                    child: AkEmpty(
                      icon: Icons.explore_off_outlined,
                      title: '暂无集成战略档案数据',
                      message: '后续更新数据后将在此展示各期收藏品、月度小队谈话与结局记录。',
                    ),
                  );
                }
                _ensureTopicSelected(index);
                final currentSummary = index.topics
                    .where((t) => t.id == _selectedTopicId)
                    .firstOrNull;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          AkSelect<String>(
                            key: const Key('roguelike-topic-select'),
                            value: _selectedTopicId,
                            expand: true,
                            mobileSheetTitle: '选择集成战略主题',
                            items: [
                              for (final t in index.topics)
                                AkMenuEntry(value: t.id, label: t.name),
                            ],
                            onChanged: (id) {
                              if (id != null) _selectTopic(id);
                            },
                          ),
                          if (currentSummary != null &&
                              currentSummary.lineText.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Text(
                              currentSummary.lineText,
                              style: TextStyle(
                                fontSize: AkTypography.sm,
                                color: c.fgMuted,
                                height: 1.5,
                              ),
                            ),
                          ],
                          const SizedBox(height: 10),
                          AkInput(
                            key: const Key('roguelike-search-input'),
                            controller: _searchController,
                            prefixIcon: Icons.search,
                            hintText: '筛选收藏品、谈话或结局文案',
                            onChanged: (value) =>
                                setState(() => _query = value),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: FutureBuilder<RoguelikeTopicDetail>(
                        future: _topicFuture,
                        builder: (context, detailSnap) {
                          if (detailSnap.hasError) {
                            return Center(
                              child: AkEmpty(
                                icon: Icons.error_outline,
                                title: '主题档案读取失败',
                                message: '请重试加载当前主题。',
                                action: AkButton(
                                  variant: AkButtonVariant.primary,
                                  size: AkControlSize.sm,
                                  label: '重试',
                                  onPressed: () => setState(() {
                                    _topicFuture = widget.repository.loadTopic(
                                      _selectedTopicId,
                                      reload: true,
                                    );
                                  }),
                                ),
                              ),
                            );
                          }
                          final detail = detailSnap.data;
                          if (detail == null) {
                            return const Center(child: AkSpinner(size: 28));
                          }
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                ),
                                child: AkTabs(
                                  selectedIndex: _tab.index,
                                  onSelected: (i) => setState(
                                    () => _tab = RoguelikeArchiveTab.values[i],
                                  ),
                                  items: [
                                    AkTabItem(
                                      key: const Key('roguelike-tab-relics'),
                                      label: '收藏品',
                                      badge: detail.relics.isEmpty
                                          ? null
                                          : '${detail.relics.length}',
                                    ),
                                    AkTabItem(
                                      key: const Key('roguelike-tab-squads'),
                                      label: '月度小队谈话',
                                      badge: detail.squads.isEmpty
                                          ? null
                                          : '${detail.squads.length}',
                                    ),
                                    AkTabItem(
                                      key: const Key('roguelike-tab-endings'),
                                      label: '结局记录',
                                      badge: detail.endings.isEmpty
                                          ? null
                                          : '${detail.endings.length}',
                                    ),
                                  ],
                                ),
                              ),
                              Expanded(
                                child: switch (_tab) {
                                  RoguelikeArchiveTab.relics =>
                                    _relicsView(detail),
                                  RoguelikeArchiveTab.squads =>
                                    _squadsView(detail),
                                  RoguelikeArchiveTab.endings =>
                                    _endingsView(detail),
                                },
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

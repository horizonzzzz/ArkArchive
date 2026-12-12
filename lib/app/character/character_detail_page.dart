import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/collections/collections_store.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/character/character_archive_widgets.dart';

class CharacterDetailPage extends StatefulWidget {
  const CharacterDetailPage({
    super.key,
    required this.person,
    required this.index,
    required this.repository,
    required this.store,
    this.collections,
    this.onReplay,
    this.onSearchAllLines,
  });
  final CharacterSummary person;
  final CharacterIndex index;
  final CharacterRepository repository;
  final AssetStore store;
  final CollectionsStore? collections;
  final CharacterReplay? onReplay;
  final ValueChanged<CharacterSummary>? onSearchAllLines;
  @override
  State<CharacterDetailPage> createState() => _CharacterDetailPageState();
}

class _CharacterDetailPageState extends State<CharacterDetailPage> {
  late Future<CharacterDetail> _future = widget.repository.loadDetail(
    widget.person,
  );
  late String _form = widget.person.forms.firstOrNull?.id ?? '';
  final _expandedChapters = <String>{};
  bool _opening = false;
  String _chapterQuery = '';
  int _artIndex = 0;
  int _tabIndex = 0;

  Future<void> _replay(CharacterStory story, CharacterSnippet snippet) async {
    if (_opening || widget.onReplay == null) return;
    setState(() => _opening = true);
    try {
      await widget.onReplay!(story, snippet);
    } on Object {
      if (mounted) {
        AkToast.show(
          context,
          '无法打开这段剧情，请检查网络后重试。',
          tone: AkToastTone.danger,
        );
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Widget _identity() {
    final c = AkControlTheme.colorsOf(context);
    final form = widget.person.forms.where((f) => f.id == _form).firstOrNull;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.person.forms.length > 1) ...[
            Text(
              '人物形态',
              style: TextStyle(
                fontSize: AkTypography.sm,
                fontWeight: FontWeight.w600,
                color: c.fgSecondary,
              ),
            ),
            const SizedBox(height: 4),
            AkSelect<String>(
              value: _form,
              expand: true,
              mobileSheetTitle: '人物形态',
              items: [
                for (final f in widget.person.forms)
                  AkMenuEntry(
                    value: f.id,
                    label: '${f.name} · ${f.profession}',
                  ),
              ],
              onChanged: (id) {
                if (id != null) {
                  setState(() {
                    _form = id;
                    _artIndex = 0;
                  });
                }
              },
            ),
            const SizedBox(height: 8),
          ],
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              AkTag(
                form == null ? '剧情角色' : '${form.profession} · ${form.rarity} 星',
                tone: AkTagTone.accentSoft,
              ),
              if (widget.person.faction.isNotEmpty)
                AkTag(widget.person.faction, tone: AkTagTone.outline),
              AkTag(
                '已识别 ${widget.person.storyCount} 幕 · ${widget.person.lineCount} 句',
                tone: AkTagTone.subtle,
              ),
            ],
          ),
        ],
      ),
    );
  }

  List<CharacterArtwork> _arts(CharacterDetail detail) => detail.artwork
      .where(
        (art) =>
            art.kind != 'avatar' && (art.formId.isEmpty || art.formId == _form),
      )
      .toList();

  Widget _portrait(String url, {double height = 320}) => SizedBox(
    height: height,
    child: CharacterPortrait(
      store: widget.store,
      url: url,
      name: widget.person.name,
    ),
  );

  Widget _profile(CharacterDetail detail) {
    final c = AkControlTheme.colorsOf(context);
    final profile = detail.profile.where((p) => p.appliesTo(_form)).toList();
    final arts = _arts(detail);
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
      children: [
        _portrait(arts.firstOrNull?.url ?? widget.person.portraitUrl),
        if (widget.person.appellation.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(
              widget.person.appellation,
              textAlign: TextAlign.center,
              style: TextStyle(color: c.fgMuted, fontSize: AkTypography.sm),
            ),
          ),
        if (widget.person.aliases.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: SelectableText(
              '其他称呼：${widget.person.aliases.join('、')}',
              style: TextStyle(color: c.fgSecondary, fontSize: AkTypography.md),
            ),
          ),
        if (profile.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              '此形态暂无可展示的档案资料。',
              style: TextStyle(color: c.fgMuted),
            ),
          ),
        for (final section in profile)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: AkAccordion(
              key: ValueKey('${_form}_${detail.profile.indexOf(section)}'),
              initiallyExpanded: true,
              title: section.title.isEmpty ? '档案资料' : section.title,
              children: [
                SelectableText(
                  characterPlainText(section.text),
                  style: TextStyle(
                    height: AkTypography.lhBody,
                    color: c.fg,
                    fontSize: AkTypography.md,
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 16),
        Text(
          '资料来源：PRTS Wiki / 游戏公开数据。文本随应用更新；出场记录只包含已识别台词。',
          style: TextStyle(
            color: c.fgMuted,
            fontSize: AkTypography.sm,
            height: 1.5,
          ),
        ),
      ],
    );
  }

  Future<void> _zoom(String url) async => showAkDialog<void>(
    context: context,
    barrierColor: AkSemantic.hudOverlay.bgOverlay,
    builder: (context) => AkHudScope(
      child: Dialog.fullscreen(
        backgroundColor: AkEditorStageTokens.stageBackdrop,
        child: Scaffold(
          backgroundColor: AkEditorStageTokens.stageBackdrop,
          appBar: AkAppBar(title: widget.person.name),
          body: InteractiveViewer(
            minScale: 1,
            maxScale: 4,
            child: SizedBox.expand(
              child: CharacterPortrait(
                store: widget.store,
                url: url,
                name: widget.person.name,
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _gallery(CharacterDetail detail) {
    final c = AkControlTheme.colorsOf(context);
    final arts = _arts(detail);
    if (arts.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            '暂无通过校验的立绘。图片缺失不影响档案阅读。',
            textAlign: TextAlign.center,
            style: TextStyle(color: c.fgMuted),
          ),
        ),
      );
    }
    final selected = arts[_artIndex.clamp(0, arts.length - 1)];
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 32),
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (var i = 0; i < arts.length; i++)
              AkChip(
                label:
                    '${arts[i].label}${arts[i].kind == 'avg' ? ' ${i + 1}' : ''}',
                selected: arts[i] == selected,
                onTap: () => setState(() => _artIndex = i),
              ),
          ],
        ),
        const SizedBox(height: 14),
        _portrait(selected.url, height: 440),
        const SizedBox(height: 12),
        Center(
          child: AkButton(
            variant: AkButtonVariant.outline,
            size: AkControlSize.sm,
            onPressed: () => _zoom(selected.url),
            icon: Icons.zoom_in,
            label: '放大查看',
          ),
        ),
        const SizedBox(height: 10),
        Text(
          '图片按需联网，已加载图片会进入共享缓存。',
          textAlign: TextAlign.center,
          style: TextStyle(color: c.fgMuted, fontSize: AkTypography.sm),
        ),
      ],
    );
  }

  Widget _appearance(CharacterAppearance appearance, CharacterStory story) {
    final c = AkControlTheme.colorsOf(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AkPanel(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              story.title.isEmpty ? story.path : story.title,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: c.fg,
                fontSize: AkTypography.base,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '已识别 ${appearance.lineCount} 句',
              style: TextStyle(color: c.fgMuted, fontSize: AkTypography.sm),
            ),
            for (final snippet in appearance.snippets)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      snippet.speaker,
                      style: TextStyle(
                        color: c.fgMuted,
                        fontSize: AkTypography.sm,
                      ),
                    ),
                    const SizedBox(height: 4),
                    SelectableText(
                      characterPlainText(snippet.text),
                      style: TextStyle(
                        height: 1.6,
                        color: c.fg,
                        fontSize: AkTypography.md,
                      ),
                    ),
                    if (widget.onReplay != null)
                      Align(
                        alignment: Alignment.centerRight,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: AkButton(
                            variant: AkButtonVariant.ghost,
                            size: AkControlSize.xs,
                            onPressed: _opening
                                ? null
                                : () => _replay(story, snippet),
                            icon: Icons.play_circle_outline,
                            label: '回放此处',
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

  Widget _appearances(CharacterDetail detail) {
    final c = AkControlTheme.colorsOf(context);
    final query = _chapterQuery.trim().toLowerCase();
    final groups = <String, List<CharacterAppearance>>{};
    for (final appearance in detail.appearances) {
      final story = widget.index.stories[appearance.story];
      if (story == null ||
          !'${story.chapter} ${story.title}'.toLowerCase().contains(query)) {
        continue;
      }
      groups.putIfAbsent(story.chapter, () => []).add(appearance);
    }
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: AkInput(
                        prefixIcon: Icons.search,
                        hintText: '筛选篇章或剧情标题',
                        onChanged: (value) =>
                            setState(() => _chapterQuery = value),
                      ),
                    ),
                    if (widget.onSearchAllLines != null &&
                        detail.appearances.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      AkButton(
                        key: const Key('character-search-all-lines'),
                        variant: AkButtonVariant.outline,
                        size: AkControlSize.sm,
                        icon: Icons.manage_search,
                        label: '全部台词',
                        onPressed: () {
                          Navigator.of(context).pop();
                          widget.onSearchAllLines!(widget.person);
                        },
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 12),
                if (detail.appearances.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 28),
                    child: Text(
                      '暂无已识别的出场记录；这不代表人物从未登场。',
                      style: TextStyle(color: c.fgMuted),
                    ),
                  ),
                if (detail.appearances.isNotEmpty && groups.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 28),
                    child: Text(
                      '没有匹配的篇章。',
                      style: TextStyle(color: c.fgMuted),
                    ),
                  ),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
          sliver: SliverList.builder(
            itemCount: groups.length,
            itemBuilder: (context, index) {
              final chapter = groups.keys.elementAt(index);
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: AkAccordion(
                  key: ValueKey('${widget.person.id}:$chapter'),
                  initiallyExpanded: _expandedChapters.contains(chapter),
                  onExpansionChanged: (open) => setState(() {
                    if (open) {
                      _expandedChapters.add(chapter);
                    } else {
                      _expandedChapters.remove(chapter);
                    }
                  }),
                  title: chapter.isEmpty ? '其他篇章' : chapter,
                  subtitle: '${groups[chapter]!.length} 幕已识别出场',
                  children: [
                    for (final appearance in groups[chapter]!)
                      _appearance(
                        appearance,
                        widget.index.stories[appearance.story]!,
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final collections = widget.collections;
    return Scaffold(
      appBar: AkAppBar(
        title: widget.person.name,
        actions: [
          if (collections != null)
            AnimatedBuilder(
              animation: collections,
              builder: (context, _) {
                final favorited = collections.isCharacterFavorited(
                  widget.person.id,
                );
                return AkIconButton(
                  key: const Key('character-favorite-btn'),
                  size: AkControlSize.sm,
                  tooltip: favorited ? '取消收藏人物' : '收藏人物',
                  selected: favorited,
                  icon: favorited ? Icons.bookmark : Icons.bookmark_border,
                  onPressed: () async {
                    try {
                      final added = await collections.toggleCharacter(
                        widget.person,
                      );
                      if (context.mounted) {
                        AkToast.show(
                          context,
                          added
                              ? '已收藏「${widget.person.name}」'
                              : '已取消收藏「${widget.person.name}」',
                          tone: AkToastTone.info,
                        );
                      }
                    } catch (_) {
                      if (context.mounted) {
                        AkToast.show(
                          context,
                          '收藏保存失败，请检查存储权限或稍后重试',
                          tone: AkToastTone.danger,
                        );
                      }
                    }
                  },
                );
              },
            ),
        ],
      ),
      body: SafeArea(
      top: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1080),
          child: FutureBuilder<CharacterDetail>(
            future: _future,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return CharacterLoadError(
                  onRetry: () => setState(() {
                    _future = widget.repository.loadDetail(
                      widget.person,
                      reload: true,
                    );
                  }),
                );
              }
              final detail = snapshot.data;
              if (detail == null) {
                return const Center(child: AkSpinner(size: 28));
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _identity(),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: AkTabs(
                      selectedIndex: _tabIndex,
                      onSelected: (i) => setState(() => _tabIndex = i),
                      items: const [
                        AkTabItem(label: '档案'),
                        AkTabItem(label: '立绘'),
                        AkTabItem(label: '出场'),
                      ],
                    ),
                  ),
                  Expanded(
                    child: switch (_tabIndex) {
                      0 => _profile(detail),
                      1 => _gallery(detail),
                      _ => _appearances(detail),
                    },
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

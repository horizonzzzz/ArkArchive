import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/collections/collections_store.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/character/character_archive_widgets.dart';
import 'package:arknights_story_player/app/character/character_detail_page.dart';

class CharacterArchivePage extends StatefulWidget {
  const CharacterArchivePage({
    super.key,
    required this.store,
    this.collections,
    this.onOpenCollections,
    this.repository,
    this.active = true,
    this.onBrowse,
    this.onReplay,
    this.onSearchAllLines,
  });
  final AssetStore store;
  final CollectionsStore? collections;
  final VoidCallback? onOpenCollections;
  final CharacterRepository? repository;
  final bool active;
  final VoidCallback? onBrowse;
  final CharacterReplay? onReplay;
  final ValueChanged<CharacterSummary>? onSearchAllLines;
  @override
  State<CharacterArchivePage> createState() => _CharacterArchivePageState();
}

class _CharacterArchivePageState extends State<CharacterArchivePage> {
  late final _repository = widget.repository ?? CharacterRepository();
  final _search = TextEditingController();
  final _scroll = ScrollController();
  Future<CharacterIndex>? _future;
  String _kind = '', _profession = '', _faction = '';
  int? _rarity;
  CharacterOrder _order = CharacterOrder.appearances;

  @override
  void initState() {
    super.initState();
    widget.collections?.addListener(_onCollectionsChanged);
    if (widget.active) _future = _repository.loadIndex();
  }

  @override
  void didUpdateWidget(CharacterArchivePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.collections != widget.collections) {
      oldWidget.collections?.removeListener(_onCollectionsChanged);
      widget.collections?.addListener(_onCollectionsChanged);
    }
    if (widget.active && _future == null) _future = _repository.loadIndex();
  }

  @override
  void dispose() {
    widget.collections?.removeListener(_onCollectionsChanged);
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onCollectionsChanged() {
    if (mounted) setState(() {});
  }

  void _change(VoidCallback change) {
    setState(change);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  int get _filterCount =>
      (_profession.isNotEmpty ? 1 : 0) +
      (_faction.isNotEmpty ? 1 : 0) +
      (_rarity != null ? 1 : 0);

  void _clearFilters() => _change(() {
    _kind = '';
    _profession = '';
    _faction = '';
    _rarity = null;
  });

  Future<void> _selectKind(String value) async {
    if (value == _kind) return;
    if (value != 'operator' && _filterCount > 0) {
      final confirmed = await showAkDialog<bool>(
        context: context,
        builder: (context) => AkDialog(
          size: AkDialogSize.sm,
          title: '切换人物类型？',
          content: const Text('切换后将清除职业、阵营和星级筛选条件。'),
          actions: [
            AkButton(
              variant: AkButtonVariant.ghost,
              size: AkControlSize.sm,
              onPressed: () => Navigator.pop(context, false),
              label: '取消',
            ),
            AkButton(
              variant: AkButtonVariant.primary,
              size: AkControlSize.sm,
              onPressed: () => Navigator.pop(context, true),
              label: '切换',
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    _change(() {
      _kind = value;
      if (value != 'operator') {
        _profession = '';
        _faction = '';
        _rarity = null;
      }
    });
  }

  Future<void> _filters(CharacterIndex index) async {
    var profession = _profession, faction = _faction;
    var rarity = _rarity;
    final factions =
        index.people
            .where((p) => p.isOperator)
            .map((p) => p.faction)
            .where((s) => s.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    final classes =
        index.people
            .expand((p) => p.forms)
            .map((p) => p.profession)
            .where((s) => s.isNotEmpty)
            .toSet()
            .toList()
          ..sort();

    Widget buildBody(
      BuildContext ctx,
      void Function(VoidCallback) update, {
      required bool showActions,
    }) {
      final c = AkControlTheme.colorsOf(ctx);
      return SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '职业（包含各形态）',
              style: TextStyle(
                fontSize: AkTypography.sm,
                fontWeight: FontWeight.w600,
                color: c.fgSecondary,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final cls in ['', ...classes])
                  AkChip(
                    label: cls.isEmpty ? '全部职业' : cls,
                    selected: profession == cls,
                    onTap: () => update(() => profession = cls),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              '阵营',
              style: TextStyle(
                fontSize: AkTypography.sm,
                fontWeight: FontWeight.w600,
                color: c.fgSecondary,
              ),
            ),
            const SizedBox(height: 6),
            AkSelect<String>(
              key: ValueKey(faction),
              value: faction,
              expand: true,
              mobileSheetTitle: '选择阵营',
              items: [
                const AkMenuEntry(value: '', label: '全部阵营'),
                ...factions.map((f) => AkMenuEntry(value: f, label: f)),
              ],
              onChanged: (v) => update(() => faction = v ?? ''),
            ),
            const SizedBox(height: 14),
            Text(
              '星级（包含各形态）',
              style: TextStyle(
                fontSize: AkTypography.sm,
                fontWeight: FontWeight.w600,
                color: c.fgSecondary,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (var i = 0; i <= 6; i++)
                  AkChip(
                    label: i == 0 ? '全部星级' : '$i 星',
                    selected: (rarity ?? 0) == i,
                    onTap: () => update(() => rarity = i == 0 ? null : i),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '职业和星级须由同一形态满足。',
              style: TextStyle(fontSize: AkTypography.sm, color: c.fgMuted),
            ),
            if (showActions) ...[
              const SizedBox(height: 18),
              Row(
                children: [
                  AkButton(
                    variant: AkButtonVariant.ghost,
                    size: AkControlSize.md,
                    onPressed: () => update(() {
                      profession = '';
                      faction = '';
                      rarity = null;
                    }),
                    label: '重置筛选',
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: AkButton(
                      variant: AkButtonVariant.primary,
                      size: AkControlSize.md,
                      expand: true,
                      onPressed: () => Navigator.pop(ctx, true),
                      label: '应用筛选',
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      );
    }

    final desktop =
        MediaQuery.sizeOf(context).width >= AkSizing.compactBreakpoint;
    final bool? applied;
    if (desktop) {
      applied = await showAkDialog<bool>(
        context: context,
        builder: (dialogCtx) => StatefulBuilder(
          builder: (ctx, update) => AkDialog(
            title: '筛选干员',
            size: AkDialogSize.md,
            content: buildBody(ctx, update, showActions: false),
            actions: [
              AkButton(
                variant: AkButtonVariant.ghost,
                size: AkControlSize.sm,
                onPressed: () => update(() {
                  profession = '';
                  faction = '';
                  rarity = null;
                }),
                label: '重置筛选',
              ),
              AkButton(
                variant: AkButtonVariant.primary,
                size: AkControlSize.sm,
                onPressed: () => Navigator.pop(ctx, true),
                label: '应用筛选',
              ),
            ],
          ),
        ),
      );
    } else {
      applied = await showAkBottomSheet<bool>(
        context: context,
        builder: (sheetCtx) => StatefulBuilder(
          builder: (ctx, update) => AkBottomSheet(
            title: '筛选干员',
            padding: EdgeInsets.fromLTRB(
              16,
              14,
              16,
              16 + MediaQuery.viewInsetsOf(ctx).bottom,
            ),
            child: buildBody(ctx, update, showActions: true),
          ),
        ),
      );
    }

    if (applied == true && mounted) {
      _change(() {
        _profession = profession;
        _faction = faction;
        _rarity = rarity;
        if (profession.isNotEmpty || faction.isNotEmpty || rarity != null) {
          _kind = 'operator';
        }
      });
    }
  }

  Future<void> _open(CharacterIndex index, CharacterSummary person) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CharacterDetailPage(
          person: person,
          index: index,
          repository: _repository,
          store: widget.store,
          collections: widget.collections,
          onReplay: widget.onReplay,
          onSearchAllLines: widget.onSearchAllLines,
        ),
      ),
    );
  }

  Widget _header(CharacterIndex index) {
    final orderLabel = switch (_order) {
      CharacterOrder.appearances => '出场次数',
      CharacterOrder.firstAppearance => '首次出场',
      CharacterOrder.name => '人物名字',
      CharacterOrder.rarity => '星级',
    };
    const kinds = [('', '全部'), ('operator', '干员'), ('npc', '剧情角色')];
    final kindIndex = kinds.indexWhere((k) => k.$1 == _kind).clamp(0, 2);

    return AkPageHeader(
      key: const Key('character-header'),
      title: '人物档案',
      subtitle: '收录 ${index.people.length} 位人物',
      trailing: widget.onOpenCollections == null
          ? null
          : AkIconButton(
              size: AkControlSize.sm,
              tooltip: '个人收藏与摘录',
              onPressed: widget.onOpenCollections,
              icon: Icons.bookmarks_outlined,
            ),
      maxWidth: 1440,
      bottom: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AkSearch(
            controller: _search,
            hintText: '搜索人物、代号或英文名',
            onChanged: (_) => _change(() {}),
            onClear: () => _change(() {}),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: AkTabs(
                  selectedIndex: kindIndex,
                  onSelected: (i) => _selectKind(kinds[i].$1),
                  items: [
                    for (final (_, label) in kinds) AkTabItem(label: label),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Stack(
                clipBehavior: Clip.none,
                children: [
                  AkIconButton(
                    size: AkControlSize.sm,
                    tooltip: _filterCount == 0 ? '筛选' : '筛选：已选 $_filterCount 项',
                    selected: _filterCount > 0,
                    onPressed: () => _filters(index),
                    icon: Icons.filter_alt_outlined,
                  ),
                  if (_filterCount > 0)
                    Positioned(
                      right: -4,
                      top: -4,
                      child: AkBadge(label: '$_filterCount'),
                    ),
                ],
              ),
              const SizedBox(width: 4),
              AkMenuButton<CharacterOrder>(
                tooltip: '排序：$orderLabel',
                mobileSheetTitle: '排序方式',
                icon: Icons.sort,
                onSelected: (value) => _change(() => _order = value),
                itemBuilder: (_) => [
                  for (final (value, label) in [
                    (CharacterOrder.appearances, '出场次数'),
                    (CharacterOrder.firstAppearance, '首次出场'),
                    (CharacterOrder.name, '人物名字'),
                    (CharacterOrder.rarity, '星级'),
                  ])
                    AkMenuEntry(
                      value: value,
                      label: label,
                      selected: _order == value,
                    ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _toggleFavorite(CharacterSummary person) async {
    final collections = widget.collections;
    if (collections == null) return;
    try {
      final added = await collections.toggleCharacter(person);
      if (mounted) {
        AkToast.show(
          context,
          added ? '已收藏「${person.name}」' : '已取消收藏「${person.name}」',
          tone: AkToastTone.info,
        );
      }
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '收藏保存失败，请检查存储权限或稍后重试', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _copyName(String name) async {
    try {
      await Clipboard.setData(ClipboardData(text: name));
      if (mounted) {
        AkToast.show(context, '已复制人物名', tone: AkToastTone.success);
      }
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '复制失败，请重试', tone: AkToastTone.danger);
      }
    }
  }

  Widget _card(CharacterIndex index, CharacterSummary person) {
    final c = AkControlTheme.colorsOf(context);
    final favorited =
        widget.collections?.isCharacterFavorited(person.id) ?? false;
    return AkContextMenuRegion<String>(
      key: ValueKey('character-card-context-${person.id}'),
      enableLongPress: true,
      mobileSheetTitle: person.name,
      itemBuilder: (context, _) => [
        AkMenuEntry.header(person.name),
        const AkMenuEntry(
          value: 'open',
          icon: Icons.person_outline,
          label: '查看档案详情',
        ),
        if (widget.collections != null)
          AkMenuEntry(
            value: 'favorite',
            icon: favorited
                ? Icons.bookmark_remove_outlined
                : Icons.bookmark_add_outlined,
            label: favorited ? '取消收藏人物' : '收藏人物',
          ),
        if (widget.onSearchAllLines != null && person.lineCount > 0)
          const AkMenuEntry(
            value: 'search_lines',
            icon: Icons.manage_search,
            label: '搜索全部台词',
          ),
        const AkMenuEntry.divider(),
        if (person.isOperator && person.faction.isNotEmpty)
          AkMenuEntry(
            value: 'filter_faction',
            icon: Icons.filter_alt_outlined,
            label: '按阵营「${person.faction}」筛选',
          ),
        const AkMenuEntry(
          value: 'copy_name',
          icon: Icons.copy_outlined,
          label: '复制人物名',
        ),
      ],
      onSelected: (action) => switch (action) {
        'open' => unawaited(_open(index, person)),
        'favorite' => unawaited(_toggleFavorite(person)),
        'search_lines' => widget.onSearchAllLines?.call(person),
        'filter_faction' => _change(() {
          _kind = 'operator';
          _faction = person.faction;
        }),
        'copy_name' => unawaited(_copyName(person.name)),
        _ => null,
      },
      child: AkCard(
        padding: EdgeInsets.zero,
        onTap: () => _open(index, person),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  CharacterPortrait(
                    store: widget.store,
                    url: person.thumbnailUrl,
                    name: person.name,
                    fit: BoxFit.cover,
                  ),
                  if (favorited)
                    Positioned(
                      right: 6,
                      top: 6,
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        color: c.bgOverlay,
                        child: Icon(Icons.bookmark, size: 15, color: c.accent),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    person.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AkTypography.lg,
                      fontWeight: FontWeight.w700,
                      color: c.fg,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    person.isOperator
                        ? '${person.profession} · ${person.rarity} 星'
                        : '剧情角色',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: c.fgMuted,
                      fontSize: AkTypography.sm,
                    ),
                  ),
                  if (person.faction.isNotEmpty)
                    Text(
                      person.faction,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: c.fgMuted,
                        fontSize: AkTypography.sm,
                      ),
                    ),
                  const SizedBox(height: 6),
                  Text(
                    '${person.storyCount} 幕 · ${person.lineCount} 句',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AkTypography.sm,
                      color: c.fgSecondary,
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

  @override
  Widget build(BuildContext context) {
    if (_future == null) return const SizedBox.shrink();
    return FutureBuilder<CharacterIndex>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return CharacterLoadError(
            onRetry: () => setState(() {
              _future = _repository.loadIndex(reload: true);
            }),
            onBrowse: widget.onBrowse,
          );
        }
        final index = snapshot.data;
        if (index == null) {
          return ListView(
            padding: const EdgeInsets.all(20),
            children: [
              const AkHeading('人物档案', subtitle: '正在读取本地档案…'),
              const SizedBox(height: 20),
              for (var i = 0; i < 6; i++)
                const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: AkSkeleton(height: 64),
                ),
            ],
          );
        }
        final people = index.search(
          query: _search.text,
          kind: _kind,
          profession: _profession,
          faction: _faction,
          rarity: _rarity,
          order: _order,
        );
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1440),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
                final width = constraints.maxWidth - 40;
                final columns = width < 600 && scale <= 1.5
                    ? 2
                    : (width / (210 * scale.clamp(1, 1.6))).floor().clamp(1, 6);
                final date =
                    index.generatedAt?.toIso8601String().split('T').first ??
                    '随应用更新';
                return Column(
                  children: [
                    _header(index),
                    Expanded(
                      child: CustomScrollView(
                        controller: _scroll,
                        key: const PageStorageKey('character-archive-list'),
                        slivers: [
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                              child: Text(
                                '显示 ${people.length} 位 · 出场统计仅包含已识别台词 · 数据 $date',
                                style: TextStyle(
                                  color: AkControlTheme.colorsOf(context)
                                      .fgMuted,
                                  fontSize: AkTypography.sm,
                                ),
                              ),
                            ),
                          ),
                          if (people.isEmpty)
                            SliverFillRemaining(
                              hasScrollBody: false,
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text(
                                      '没有找到匹配的人物',
                                      style: TextStyle(
                                        fontSize: AkTypography.xl,
                                        color: AkControlTheme.colorsOf(context)
                                            .fg,
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    Wrap(
                                      spacing: 8,
                                      children: [
                                        if (_filterCount > 0 ||
                                            _kind.isNotEmpty)
                                          AkButton(
                                            variant: AkButtonVariant.outline,
                                            size: AkControlSize.sm,
                                            onPressed: _clearFilters,
                                            label: '清除筛选',
                                          ),
                                        if (_search.text.isNotEmpty)
                                          AkButton(
                                            variant: AkButtonVariant.ghost,
                                            size: AkControlSize.sm,
                                            onPressed: () =>
                                                _change(_search.clear),
                                            label: '清除搜索',
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            )
                          else
                            SliverPadding(
                              padding: const EdgeInsets.fromLTRB(
                                20,
                                20,
                                20,
                                104,
                              ),
                              sliver: SliverGrid(
                                gridDelegate:
                                    SliverGridDelegateWithFixedCrossAxisCount(
                                      crossAxisCount: columns,
                                      mainAxisSpacing: 12,
                                      crossAxisSpacing: 12,
                                      mainAxisExtent: 160 + 100 * scale,
                                    ),
                                delegate: SliverChildBuilderDelegate(
                                  (context, i) => _card(index, people[i]),
                                  childCount: people.length,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }
}

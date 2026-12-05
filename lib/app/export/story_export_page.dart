import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'package:arknights_story_player/story_player/data/asset_package.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/export_target.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_player/data/preview_cache.dart';
import 'package:arknights_story_player/story_player/data/story_repository.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/app/export/audio_preview.dart';
import 'package:arknights_story_player/app/export/export_job.dart';

/// 素材导出对话框：加载清单 → 浏览/预览/勾选 → 导出 → 进度与结果。
/// 导出任务由宿主创建并持有，对话框关闭后任务继续在后台执行。
class StoryExportDialog extends StatefulWidget {
  const StoryExportDialog({
    super.key,
    required this.repository,
    required this.entry,
    required this.group,
    required this.parentPath,
    required this.cached,
    required this.appVersion,
    required this.onStartExport,
    this.existingJob,
  });

  final StoryRepository repository;
  final StoryEntry entry;
  final StoryGroup? group;
  final String parentPath;
  final bool cached;
  final String? appVersion;

  /// 由宿主创建导出任务并立即执行；返回共享任务实例用于界面监听。
  final ExportJob Function(
    AssetPackage package,
    List<AssetItem> items,
    String parentPath,
  )
  onStartExport;
  final ExportJob? existingJob;

  @override
  State<StoryExportDialog> createState() => _StoryExportDialogState();
}

class _StoryExportDialogState extends State<StoryExportDialog> {
  AssetPackage? _package;
  String? _loadError;
  PreviewCache? _previews;
  late final AudioPreviewController _audio;
  final Set<String> _selected = {};
  final Map<Uri, int?> _fileSizes = {};
  late String _parentPath;
  int _category = 0;
  int _imageFilter = 0;
  int _audioFilter = 0;
  ExportJob? _job;
  bool _opening = false;

  /// 平台展示能力（目的地文案、目录选择、完成动作）由导出目标提供，
  /// 界面不散落平台判断；任务视图内再以 job.target 为准。
  final _target = ExportTarget();

  static const _imageCategories = [
    (Icons.image_outlined, '图片'),
    (Icons.person_outline, '立绘'),
    (Icons.music_note_outlined, '音频'),
    (Icons.description_outlined, '脚本'),
  ];

  static const _imageKinds = {
    AssetKind.background,
    AssetKind.cg,
    AssetKind.cutin,
    AssetKind.other,
  };

  AssetStore get _store => widget.repository.store;

  @override
  void initState() {
    super.initState();
    _parentPath = widget.parentPath;
    _audio = AudioPreviewController(
      resolveSource: (uri) => _store.playableUri(uri, story: widget.entry.path),
    );
    final existing = widget.existingJob;
    if (existing != null) {
      _package = existing.package;
      _job = existing;
      _selected.addAll(existing.items.map((item) => item.id));
      _previews = PreviewCache(
        (uri) => _store.loadTransient(uri, story: widget.entry.path),
      );
      _measureSizes();
    } else {
      _load();
    }
  }

  @override
  void dispose() {
    _audio.dispose();
    _previews?.clear();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final package = await widget.repository.packageEntry(
        widget.entry,
        group: widget.group,
      );
      if (!mounted) return;
      setState(() {
        _package = package;
        _selected.addAll(package.items.map((item) => item.id));
        _previews = PreviewCache(
          (uri) => _store.loadTransient(uri, story: widget.entry.path),
        );
        _loadError = null;
      });
      _measureSizes();
    } catch (error) {
      if (mounted) setState(() => _loadError = '$error');
    }
  }

  Future<void> _measureSizes() async {
    final package = _package;
    if (package == null) return;
    for (final item in package.items) {
      for (final file in item.files) {
        if (_fileSizes.containsKey(file.uri)) continue;
        final size = await _store.cachedSize(
          file.uri,
          story: package.storyPath,
        );
        if (!mounted) return;
        setState(() => _fileSizes[file.uri] = size);
      }
    }
  }

  // ---------- 选择与统计 ----------

  bool _isSelected(AssetItem item) => _selected.contains(item.id);

  void _toggleItem(AssetItem item) => setState(() {
    if (!_selected.remove(item.id)) {
      _selected.add(item.id);
    }
  });

  int get _selectedFileCount => {
    for (final item in _package!.items)
      if (_isSelected(item))
        for (final file in item.files) '${file.uri}|${file.exportPath}',
  }.length;

  /// 已选条目的已知字节数；按来源 URI 去重，同一文件被多个条目引用
  /// 只计一次（导出也只下载一次）。返回 null 表示存在尚未统计的文件。
  (int, bool) get _selectedBytes {
    var bytes = 0;
    var unknown = false;
    final seen = <Uri>{};
    for (final item in _package!.items) {
      if (!_isSelected(item)) continue;
      for (final file in item.files) {
        if (!seen.add(file.uri)) continue;
        final size = _fileSizes[file.uri];
        if (size == null) {
          unknown = true;
        } else {
          bytes += size;
        }
      }
    }
    return (bytes, unknown);
  }

  void _selectAll() => setState(() {
    _selected
      ..clear()
      ..addAll(_package!.items.map((item) => item.id));
  });

  // ---------- 分类与筛选 ----------

  List<AssetItem> _categoryItems(int category) => switch (category) {
    // 视频与音频同属「音频」分类页（试听类媒体）。
    2 => _package!.itemsOfKinds({
      AssetKind.music,
      AssetKind.sfx,
      AssetKind.video,
    }),
    0 => _package!.itemsOfKinds(_imageKinds),
    1 => _package!.itemsOfKinds({AssetKind.character}),
    _ => _package!.itemsOfKinds({AssetKind.script}),
  };

  List<AssetItem> _filteredItems() {
    final items = _categoryItems(_category);
    if (_category == 0 && _imageFilter > 0) {
      final kind = _imageKinds.elementAt(_imageFilter - 1);
      return items.where((item) => item.kind == kind).toList();
    }
    if (_category == 2 && _audioFilter > 0) {
      final kind = _audioFilter == 1 ? AssetKind.music : AssetKind.sfx;
      return items.where((item) => item.kind == kind).toList();
    }
    return items;
  }

  // ---------- 布局 ----------

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 700;
        final job = _job;
        final content = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _header(context, compact),
            Expanded(
              child: job == null
                  ? _browseBody(context, compact)
                  : _jobBody(context, job),
            ),
            if (job == null && _package != null) _footer(context, compact),
          ],
        );
        final colors = AkControlTheme.colorsOf(context);
        return compact
            ? Dialog.fullscreen(
                backgroundColor: colors.bgSurface,
                child: SafeArea(child: content),
              )
            : Dialog(
                backgroundColor: colors.bgSurface,
                insetPadding: const EdgeInsets.symmetric(horizontal: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: AkRadius.none,
                  side: BorderSide(color: colors.borderStrong),
                ),
                clipBehavior: Clip.antiAlias,
                child: SizedBox(
                  width: 880,
                  height: (constraints.maxHeight * .8).clamp(0.0, 760.0),
                  child: content,
                ),
              );
      },
    );
  }

  Widget _header(BuildContext context, bool compact) {
    final package = _package;
    final colors = AkControlTheme.colorsOf(context);
    final status = widget.cached ? '已离线' : '未缓存';
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.bgSurface2,
        border: Border(
          left: BorderSide(color: colors.accent, width: AkSpacing.barW),
          bottom: BorderSide(color: colors.border),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 10 : 14,
          vertical: 8,
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '导出《${widget.entry.title}》素材',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: compact ? AkTypography.base : AkTypography.lg,
                      fontWeight: FontWeight.w700,
                      color: colors.fg,
                    ),
                  ),
                  if (!compact && package != null)
                    Text(
                      '${widget.group?.name ?? '剧情素材'} · ${package.items.length} 项 / ${package.fileCount} 个文件 · '
                      '${widget.cached ? '已离线缓存，无需联网' : '未缓存，预览与导出将从网络加载'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AkTypography.sm,
                        color: colors.fgMuted,
                      ),
                    ),
                ],
              ),
            ),
            if (compact && package != null) ...[
              AkTag(
                status,
                tone: widget.cached
                    ? AkTagTone.successSoft
                    : AkTagTone.subtle,
              ),
              const SizedBox(width: 4),
            ],
            if (compact &&
                _job == null &&
                package != null &&
                _target.supportsDirectorySelection)
              AkIconButton(
                size: AkControlSize.sm,
                tooltip: '更改保存目录：$_destination',
                onPressed: _pickDirectory,
                icon: Icons.folder_outlined,
              ),
            AkIconButton(
              size: AkControlSize.sm,
              tooltip: '素材版权',
              onPressed: () => showAkDialog<void>(
                context: context,
                builder: (context) => AkDialog(
                  size: AkDialogSize.sm,
                  title: '素材版权',
                  content: const Text('素材版权归鹰角网络所有，仅供个人收藏与学习使用，请勿用于商业用途。'),
                  actions: [
                    AkButton(
                      variant: AkButtonVariant.primary,
                      size: AkControlSize.sm,
                      onPressed: () => Navigator.pop(context),
                      label: '知道了',
                    ),
                  ],
                ),
              ),
              icon: Icons.info_outline,
            ),
            AkIconButton(
              size: AkControlSize.sm,
              tooltip: '关闭',
              onPressed: () => Navigator.pop(context),
              icon: Icons.close,
            ),
          ],
        ),
      ),
    );
  }

  Widget _browseBody(BuildContext context, bool compact) {
    final colors = AkControlTheme.colorsOf(context);
    final package = _package;
    if (_loadError != null) {
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              '无法读取素材清单：$_loadError',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: AkTypography.md,
                color: colors.fgSecondary,
                height: 1.6,
              ),
            ),
          ),
          AkButton(
            variant: AkButtonVariant.outline,
            size: AkControlSize.sm,
            onPressed: _load,
            icon: Icons.refresh,
            label: '重试',
          ),
        ],
      );
    }
    if (package == null) {
      return const Center(child: AkSpinner(size: 26));
    }
    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _categoryBar(context),
          Expanded(child: _itemsPanel(context, compact)),
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(width: 180, child: _navPanel(context)),
        const AkDivider(vertical: true),
        Expanded(child: _itemsPanel(context, compact)),
      ],
    );
  }

  Widget _categoryBar(BuildContext context) => SizedBox(
    height: 36,
    child: Row(
      children: [
        for (var i = 0; i < _imageCategories.length; i++)
          Expanded(child: _categorySegment(context, i, sidebar: false)),
      ],
    ),
  );

  Widget _navPanel(BuildContext context) {
    return Column(
      children: [
        for (var i = 0; i < _imageCategories.length; i++)
          _categorySegment(context, i, sidebar: true),
        const Spacer(),
        Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              Expanded(
                child: AkButton(
                  variant: AkButtonVariant.ghost,
                  size: AkControlSize.sm,
                  expand: true,
                  onPressed: _selected.length == _package!.items.length
                      ? null
                      : _selectAll,
                  label: '全选',
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: AkButton(
                  variant: AkButtonVariant.ghost,
                  size: AkControlSize.sm,
                  expand: true,
                  onPressed: _selected.isEmpty
                      ? null
                      : () => setState(_selected.clear),
                  label: '清空',
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _categorySegment(
    BuildContext context,
    int index, {
    required bool sidebar,
  }) {
    final (icon, label) = _imageCategories[index];
    final selected = _category == index;
    final colors = AkControlTheme.colorsOf(context);
    return _segment(
      context,
      selected: selected,
      sidebar: sidebar,
      tab: !sidebar,
      onTap: () {
        if (selected) return;
        setState(() {
          _category = index;
          _imageFilter = 0;
          _audioFilter = 0;
        });
      },
      child: Row(
        mainAxisSize: sidebar ? MainAxisSize.max : MainAxisSize.min,
        children: [
          if (sidebar) ...[
            Icon(
              icon,
              size: 16,
              color: selected ? colors.accent : colors.fgMuted,
            ),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          if (sidebar) const Spacer() else const SizedBox(width: 4),
          _count(context, _categoryItems(index).length, selected: selected),
        ],
      ),
    );
  }

  Widget _segment(
    BuildContext context, {
    required bool selected,
    required VoidCallback onTap,
    required Widget child,
    bool sidebar = false,
    bool tab = false,
  }) {
    final colors = AkControlTheme.colorsOf(context);
    final line = selected ? colors.accent : Colors.transparent;
    final border = sidebar
        ? Border(left: BorderSide(color: line, width: 3))
        : tab
        ? Border(bottom: BorderSide(color: line, width: 2))
        : Border.all(color: selected ? line : colors.borderSubtle);
    return Semantics(
      button: true,
      selected: selected,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            height: sidebar
                ? 40
                : tab
                ? 36
                : 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? colors.accentSubtle : Colors.transparent,
              border: border,
              borderRadius: AkRadius.none,
            ),
            padding: EdgeInsets.symmetric(
              horizontal: sidebar
                  ? 12
                  : tab
                  ? 2
                  : 8,
            ),
            child: DefaultTextStyle.merge(
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: AkTypography.sm,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? colors.fg : colors.fgSecondary,
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }

  Widget _count(BuildContext context, int count, {bool selected = false}) {
    final colors = AkControlTheme.colorsOf(context);
    return Text(
      '$count',
      style: TextStyle(
        fontFamily: AkTypography.bender,
        fontSize: AkTypography.sm,
        color: selected ? colors.accent : colors.fgMuted,
      ),
    );
  }

  Widget _itemsPanel(BuildContext context, bool compact) {
    final items = _filteredItems();
    final categoryItems = _categoryItems(_category);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _filterBar(context, categoryItems, compact),
        Expanded(
          child: items.isEmpty
              ? Center(
                  child: Text(
                    '该剧情没有此类素材',
                    style: TextStyle(
                      fontSize: AkTypography.md,
                      color: AkControlTheme.colorsOf(context).fgMuted,
                    ),
                  ),
                )
              : switch (_category) {
                  2 => _audioList(context, items),
                  3 => _scriptRow(context, items.single),
                  _ => _assetGrid(context, items, compact),
                },
        ),
      ],
    );
  }

  Widget _filterBar(BuildContext context, List<AssetItem> items, bool compact) {
    final colors = AkControlTheme.colorsOf(context);
    final kinds = switch (_category) {
      0 => _imageKinds,
      2 => {AssetKind.music, AssetKind.sfx},
      _ => <AssetKind>{},
    };
    final filters = [
      ('全部', items.length),
      for (final kind in kinds)
        (
          kind == AssetKind.music
              ? 'BGM'
              : kind == AssetKind.sfx
              ? '音效'
              : _kindLabel(kind),
          items.where((item) => item.kind == kind).length,
        ),
    ];
    final active = _category == 0
        ? _imageFilter
        : _category == 2
        ? _audioFilter
        : 0;
    void select(int index) => setState(() {
      if (_category == 0) {
        _imageFilter = index;
      } else {
        _audioFilter = index;
      }
    });
    Widget label(int index, {bool dropdown = false}) {
      final (name, count) = filters[index];
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(dropdown ? '类型：$name' : name),
          const SizedBox(width: 4),
          _count(context, count, selected: index == active),
          if (dropdown) const Icon(Icons.arrow_drop_down, size: 16),
        ],
      );
    }

    return Container(
      height: compact ? 34 : 36,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.borderSubtle)),
      ),
      child: Row(
        children: [
          Expanded(
            child: kinds.isEmpty
                ? const SizedBox.shrink()
                : compact
                ? Align(
                    alignment: Alignment.centerLeft,
                    child: AkMenuButton<int>(
                      tooltip: '筛选素材类型',
                      mobileSheetTitle: '筛选素材类型',
                      onSelected: select,
                      itemBuilder: (context) => [
                        for (var i = 0; i < filters.length; i++)
                          AkMenuEntry(
                            value: i,
                            label: filters[i].$1,
                            selected: i == active,
                          ),
                      ],
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: colors.bgSurface2,
                          border: Border.all(color: colors.borderStrong),
                          borderRadius: AkRadius.none,
                        ),
                        child: DefaultTextStyle.merge(
                          style: TextStyle(
                            fontFamily: AkTypography.sans,
                            fontSize: AkTypography.sm,
                            color: colors.fg,
                          ),
                          child: label(active, dropdown: true),
                        ),
                      ),
                    ),
                  )
                : SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (var i = 0; i < filters.length; i++) ...[
                          if (i > 0) const SizedBox(width: 4),
                          _segment(
                            context,
                            selected: active == i,
                            onTap: () => select(i),
                            child: label(i),
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
          const SizedBox(width: 8),
          Text.rich(
            TextSpan(
              children: [
                const TextSpan(text: '分类已选 '),
                TextSpan(
                  text: '${items.where(_isSelected).length}/${items.length}',
                  style: const TextStyle(fontFamily: AkTypography.bender),
                ),
              ],
            ),
            style: TextStyle(fontSize: AkTypography.sm, color: colors.fgMuted),
          ),
        ],
      ),
    );
  }

  Widget _assetGrid(BuildContext context, List<AssetItem> items, bool compact) {
    return GridView.builder(
      padding: const EdgeInsets.all(12),
      // 窄屏：两列固定行高，宽度随对话框伸缩；比例换算在窄列下
      // 会把固定 96 高的缩略图压出溢出。宽屏保持原自适应网格。
      gridDelegate: compact
          ? const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisExtent: 172,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
            )
          : const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 176,
              childAspectRatio: 0.92,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
            ),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        return _AssetTile(
          item: item,
          selected: _isSelected(item),
          bytes: _itemBytes(item),
          previews: _previews!,
          onToggle: () => _toggleItem(item),
          onOpen: () => _openViewer(context, items, index),
        );
      },
    );
  }

  int? _itemBytes(AssetItem item) {
    var bytes = 0;
    for (final file in item.files) {
      final size = _fileSizes[file.uri];
      if (size == null) return null;
      bytes += size;
    }
    return bytes;
  }

  Widget _audioList(BuildContext context, List<AssetItem> items) {
    return Scrollbar(
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        itemCount: items.length,
        itemBuilder: (context, index) {
          final item = items[index];
          return _AudioTile(
            item: item,
            selected: _isSelected(item),
            bytes: _itemBytes(item),
            audio: _audio,
            onToggle: () => _toggleItem(item),
          );
        },
      ),
    );
  }

  Widget _scriptRow(BuildContext context, AssetItem item) {
    final colors = AkControlTheme.colorsOf(context);
    final bytes = _itemBytes(item);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: AkPanel(
        padding: EdgeInsets.zero,
        child: AkListItem(
          leading: Icon(Icons.description_outlined, color: colors.fgMuted),
          title: Text(item.title),
          subtitle: Text(
            '原始剧情脚本${bytes == null ? '' : ' · ${_formatBytes(bytes)}'}',
          ),
          trailing: AkCheckbox(
            value: _isSelected(item),
            onChanged: (_) => _toggleItem(item),
          ),
          onTap: () => _toggleItem(item),
        ),
      ),
    );
  }

  Future<void> _openViewer(
    BuildContext context,
    List<AssetItem> items,
    int index,
  ) async {
    await showAkDialog<void>(
      context: context,
      barrierColor: AkSemantic.hudOverlay.bgOverlay,
      builder: (context) => _AssetImageViewer(
        items: items,
        initialIndex: index,
        previews: _previews!,
        bytes: (item) => _itemBytes(item),
        isSelected: _isSelected,
        onSelect: (item, value) => setState(() {
          if (value) {
            _selected.add(item.id);
          } else {
            _selected.remove(item.id);
          }
        }),
      ),
    );
  }

  // ---------- 导出任务视图 ----------

  Widget _jobBody(BuildContext context, ExportJob job) {
    return AnimatedBuilder(
      animation: job,
      builder: (context, _) {
        switch (job.status) {
          case ExportJobStatus.running:
            return _jobRunning(context, job);
          case ExportJobStatus.completed:
            return _jobCompleted(context, job);
          case ExportJobStatus.failed:
            return _jobFailed(context, job);
          case ExportJobStatus.cancelled:
            return _jobCancelled(context);
        }
      },
    );
  }

  Widget _jobRunning(BuildContext context, ExportJob job) {
    final c = AkControlTheme.colorsOf(context);
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            '正在导出素材…',
            style: TextStyle(
              fontSize: AkTypography.body,
              fontWeight: FontWeight.w600,
              color: c.fg,
            ),
          ),
          const SizedBox(height: 20),
          AkProgress(
            value: job.total == 0 ? 0 : job.progress,
            height: 4,
          ),
          const SizedBox(height: 12),
          Text(
            '${job.done} / ${job.total} 个文件 · ${_formatBytes(job.bytes)}',
            style: TextStyle(fontSize: AkTypography.sm, color: c.fgMuted),
          ),
          const SizedBox(height: 24),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AkButton(
                variant: AkButtonVariant.outline,
                size: AkControlSize.sm,
                onPressed: () => Navigator.pop(context),
                label: '后台继续',
              ),
              const SizedBox(width: 10),
              AkButton(
                variant: AkButtonVariant.ghost,
                size: AkControlSize.sm,
                onPressed: () => job.control.cancel(),
                label: '取消导出',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _jobCompleted(BuildContext context, ExportJob job) {
    final c = AkControlTheme.colorsOf(context);
    final result = job.result!;
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.check_circle_outline, size: 22, color: c.success),
              const SizedBox(width: 8),
              Text(
                result.completed
                    ? '素材已导出'
                    : '导出完成，${result.failures.length} 个文件失败',
                style: TextStyle(
                  fontSize: AkTypography.body,
                  fontWeight: FontWeight.w600,
                  color: c.fg,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            '${result.fileCount} 个文件 · ${_formatBytes(result.totalBytes)}\n${result.rootPath}',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: AkTypography.sm,
              color: c.fgMuted,
              height: 1.6,
            ),
          ),
          if (result.failures.isNotEmpty) ...[
            const SizedBox(height: 16),
            Flexible(
              child: Container(
                constraints: const BoxConstraints(maxHeight: 120),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: c.bgSurface2,
                  border: Border.all(color: c.borderSubtle),
                ),
                child: ListView(
                  children: [
                    for (final failure in result.failures.take(12))
                      Text(
                        failure.toString(),
                        style: TextStyle(
                          fontSize: AkTypography.overline,
                          color: c.danger,
                          height: 1.5,
                        ),
                      ),
                    if (result.failures.length > 12)
                      Text(
                        '……等 ${result.failures.length} 个文件失败，详见 manifest.json',
                        style: TextStyle(
                          fontSize: AkTypography.overline,
                          color: c.danger,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 24),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AkButton(
                variant: AkButtonVariant.primary,
                size: AkControlSize.md,
                loading: _opening,
                onPressed: _opening ? null : () => _openExportResult(job),
                icon: job.target.supportsDirectorySelection
                    ? Icons.folder_open
                    : Icons.share_outlined,
                label: job.target.openActionLabel,
              ),
              const SizedBox(width: 10),
              AkButton(
                variant: AkButtonVariant.ghost,
                size: AkControlSize.md,
                onPressed: () => Navigator.pop(context),
                label: '关闭',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _jobFailed(BuildContext context, ExportJob job) {
    final c = AkControlTheme.colorsOf(context);
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            '导出失败',
            style: TextStyle(
              fontSize: AkTypography.body,
              fontWeight: FontWeight.w600,
              color: c.fg,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            job.error ?? '未知错误',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: AkTypography.sm,
              color: c.danger,
              height: 1.6,
            ),
          ),
          const SizedBox(height: 24),
          AkButton(
            variant: AkButtonVariant.ghost,
            size: AkControlSize.sm,
            onPressed: () => Navigator.pop(context),
            label: '关闭',
          ),
        ],
      ),
    );
  }

  Widget _jobCancelled(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            '已取消导出',
            style: TextStyle(
              fontSize: AkTypography.body,
              fontWeight: FontWeight.w600,
              color: c.fg,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '未完成的文件已清理。',
            style: TextStyle(fontSize: AkTypography.sm, color: c.fgMuted),
          ),
          const SizedBox(height: 24),
          AkButton(
            variant: AkButtonVariant.ghost,
            size: AkControlSize.sm,
            onPressed: () => Navigator.pop(context),
            label: '关闭',
          ),
        ],
      ),
    );
  }

  Future<void> _openExportResult(ExportJob job) async {
    setState(() => _opening = true);
    try {
      await job.target.openResult();
    } catch (error) {
      if (mounted) {
        AkToast.show(
          context,
          job.target.supportsDirectorySelection
              ? '无法打开导出目录：$error'
              : '无法打开分享面板：$error',
          tone: AkToastTone.danger,
        );
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  // ---------- 底栏 ----------

  String get _destination => _target.destinationSummary(
    _parentPath,
    exportDirectoryName(
      groupName: widget.group?.name ?? '',
      title: widget.entry.title,
    ),
  );

  Widget _footer(BuildContext context, bool compact) {
    final colors = AkControlTheme.colorsOf(context);
    final canPickDirectory = _target.supportsDirectorySelection;
    final total = _package!.items.length;
    final allSelected = total > 0 && _selected.length == total;
    final summary = _selectionSummary();
    final button = AkButton(
      variant: AkButtonVariant.primary,
      size: compact && !canPickDirectory ? AkControlSize.sm : AkControlSize.md,
      onPressed:
          _selected.isNotEmpty && (!canPickDirectory || _parentPath.isNotEmpty)
          ? _startExport
          : null,
      label: _exportButtonLabel(),
    );
    void toggle() {
      if (allSelected) {
        setState(_selected.clear);
      } else {
        _selectAll();
      }
    }

    return Container(
      height: compact ? 54 : 50,
      padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 12),
      decoration: BoxDecoration(
        color: colors.bgSurface2,
        border: Border(top: BorderSide(color: colors.border)),
      ),
      child: Row(
        children: [
          if (compact)
            Row(
              children: [
                AkCheckbox(
                  value: _selected.isEmpty
                      ? false
                      : allSelected
                      ? true
                      : null,
                  tristate: true,
                  onChanged: total == 0 ? null : (_) => toggle(),
                  semanticLabel: allSelected ? '清空选择' : '全选素材',
                ),
                const SizedBox(width: 4),
                ExcludeSemantics(
                  child: GestureDetector(
                    onTap: total == 0 ? null : toggle,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Text(
                        '全选',
                        style: TextStyle(
                          fontSize: AkTypography.sm,
                          color: colors.fg,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            )
          else ...[
            Icon(
              canPickDirectory
                  ? Icons.folder_outlined
                  : Icons.folder_zip_outlined,
              size: 16,
              color: colors.fgMuted,
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 2,
              child: Tooltip(
                message: _destination,
                child: Text(
                  _destination,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AkTypography.sm,
                    color: colors.fgSecondary,
                  ),
                ),
              ),
            ),
            if (canPickDirectory)
              AkButton(
                variant: AkButtonVariant.ghost,
                size: AkControlSize.xs,
                onPressed: _pickDirectory,
                label: '更改',
              ),
          ],
          const SizedBox(width: 8),
          Expanded(
            child: Tooltip(
              message: summary,
              child: Text(
                compact ? _compactSelectionSummary() : summary,
                maxLines: compact ? 2 : 1,
                textAlign: compact ? TextAlign.start : TextAlign.end,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AkTypography.bender,
                  fontFamilyFallback: const [AkTypography.sans],
                  fontSize: AkTypography.sm,
                  color: colors.fgMuted,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          if (compact && !canPickDirectory)
            Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                button,
                Tooltip(
                  message: _destination,
                  child: Text(
                    '打包 zip 后系统分享',
                    style: TextStyle(fontSize: 10, color: colors.fgSubtle),
                  ),
                ),
              ],
            )
          else
            button,
        ],
      ),
    );
  }

  String _compactSelectionSummary() {
    if (_selected.isEmpty) return '未选择素材';
    final (bytes, unknown) = _selectedBytes;
    final count = '已选 ${_selected.length} 项';
    if (unknown && bytes == 0) return count;
    return '$count\n${unknown ? '已统计 ' : ''}${_formatBytes(bytes)}';
  }

  String _selectionSummary() {
    final (bytes, unknown) = _selectedBytes;
    final files = _selectedFileCount;
    if (_selected.isEmpty) return '未选择素材';
    final known = unknown
        ? bytes > 0
              ? '已选 ${_selected.length} 项 · 已统计 ${_formatBytes(bytes)}'
              : '已选 ${_selected.length} 项'
        : '已选 ${_selected.length} 项 · ${_formatBytes(bytes)}';
    return '$known / $files 个文件';
  }

  String _exportButtonLabel() => '导出素材 (${_selected.length})';

  Future<void> _pickDirectory() async {
    final path = await getDirectoryPath(
      confirmButtonText: '选择此目录',
      initialDirectory: _parentPath.isEmpty ? null : _parentPath,
    );
    if (mounted && path != null) setState(() => _parentPath = path);
  }

  void _startExport() {
    final package = _package!;
    final items = [
      for (final item in package.items)
        if (_isSelected(item)) item,
    ];
    final job = widget.onStartExport(package, items, _parentPath);
    setState(() => _job = job);
  }
}

// ---------- 缩略图卡片 ----------

class _AssetTile extends StatefulWidget {
  const _AssetTile({
    required this.item,
    required this.selected,
    required this.bytes,
    required this.previews,
    required this.onToggle,
    required this.onOpen,
  });

  final AssetItem item;
  final bool selected;
  final int? bytes;
  final PreviewCache previews;
  final VoidCallback onToggle;
  final VoidCallback onOpen;

  @override
  State<_AssetTile> createState() => _AssetTileState();
}

class _AssetTileState extends State<_AssetTile> {
  Uint8List? _bytes;
  Object? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_AssetTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.preview != widget.item.preview) {
      _bytes = null;
      _error = null;
      _load();
    }
  }

  /// 加载在 build 外完成并回写状态；预览字节有 LRU 缓存，滚动回来不重下。
  void _load() {
    if (_loading) return;
    _loading = true;
    widget.previews
        .load(widget.item.preview)
        .then((bytes) {
          if (!mounted) return;
          setState(() {
            _bytes = bytes;
            _error = null;
            _loading = false;
          });
        })
        .catchError((Object error) {
          if (!mounted) return;
          setState(() {
            _error = error;
            _loading = false;
          });
        });
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final colors = AkControlTheme.colorsOf(context);
    return AkCard(
      selected: widget.selected,
      padding: EdgeInsets.zero,
      onTap: widget.onOpen,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 96,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Positioned.fill(
                  child: Container(
                    color: colors.bgSurface2,
                    child: _thumbnail(context),
                  ),
                ),
                if (item.kind == AssetKind.character && item.files.length > 1)
                  Positioned(
                    left: 4,
                    bottom: 4,
                    child: AkTag(
                      '差分 ${item.files.length - 1}',
                      tone: AkTagTone.subtle,
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AkTypography.sm,
                      color: colors.fg,
                      height: 1.2,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                AkCheckbox(
                  value: widget.selected,
                  onChanged: (_) => widget.onToggle(),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
            child: Text(
              widget.bytes == null ? '大小待统计' : _formatBytes(widget.bytes!),
              style: TextStyle(
                fontSize: AkTypography.overline,
                color: colors.fgMuted,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _thumbnail(BuildContext context) {
    final colors = AkControlTheme.colorsOf(context);
    if (_error != null) {
      return Center(
        child: AkButton(
          variant: AkButtonVariant.ghost,
          size: AkControlSize.xs,
          onPressed: () => setState(() {
            _error = null;
            _bytes = null;
            _load();
          }),
          icon: Icons.refresh,
          label: '加载失败，重试',
        ),
      );
    }
    final bytes = _bytes;
    if (bytes != null) {
      return Image.memory(
        bytes,
        cacheWidth: 320,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => Icon(
          Icons.broken_image_outlined,
          size: 26,
          color: colors.fgSubtle,
        ),
      );
    }
    if (!_loading) _load();
    return Center(child: AkSpinner(size: 18, color: colors.fgMuted));
  }
}

// ---------- 音频行 ----------

class _AudioTile extends StatelessWidget {
  const _AudioTile({
    required this.item,
    required this.selected,
    required this.bytes,
    required this.audio,
    required this.onToggle,
  });

  final AssetItem item;
  final bool selected;
  final int? bytes;
  final AudioPreviewController audio;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final colors = AkControlTheme.colorsOf(context);
    final isVideo = item.kind == AssetKind.video;
    return AnimatedBuilder(
      animation: audio,
      builder: (context, _) {
        final playing = audio.isPlaying(item.id);
        final ended = audio.playingId == item.id && audio.ended;
        final error = audio.errorOf(item.id);
        return AkListItem(
          dense: true,
          showBottomBorder: true,
          leading: AkIconButton(
            size: AkControlSize.sm,
            tooltip: isVideo ? '视频素材不支持试听' : (playing ? '停止试听' : '试听 30 秒'),
            onPressed: isVideo
                ? null
                : () => audio.toggle(item.id, item.preview),
            icon: isVideo
                ? Icons.movie_outlined
                : playing
                ? Icons.stop_circle_outlined
                : Icons.play_circle_outline,
            color: playing ? colors.accent : colors.fgSecondary,
          ),
          title: Text(
            item.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: playing
              ? Row(
                  children: [
                    Expanded(
                      child: AkProgress(
                        value:
                            (audio.position.inMilliseconds /
                                    AudioPreviewController.limit.inMilliseconds)
                                .clamp(0.0, 1.0),
                        height: 2,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${_clock(audio.position)} / 0:30',
                      style: TextStyle(
                        fontSize: AkTypography.overline,
                        color: colors.fgMuted,
                      ),
                    ),
                  ],
                )
              : Text(
                  ended
                      ? '试听结束，点击重新播放'
                      : error != null
                      ? '无法试听'
                      : [
                          _kindLabel(item.kind),
                          if (item.files.length > 1)
                            '含 ${item.files.length} 个文件',
                          if (bytes != null) _formatBytes(bytes!),
                        ].join(' · '),
                ),
          trailing: AkCheckbox(value: selected, onChanged: (_) => onToggle()),
          onTap: isVideo ? null : () => audio.toggle(item.id, item.preview),
        );
      },
    );
  }

  static String _clock(Duration duration) {
    final seconds = duration.inSeconds;
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }
}

// ---------- 大图预览 ----------

class _AssetImageViewer extends StatefulWidget {
  const _AssetImageViewer({
    required this.items,
    required this.initialIndex,
    required this.previews,
    required this.bytes,
    required this.isSelected,
    required this.onSelect,
  });

  final List<AssetItem> items;
  final int initialIndex;
  final PreviewCache previews;
  final int? Function(AssetItem item) bytes;
  final bool Function(AssetItem item) isSelected;
  final void Function(AssetItem item, bool value) onSelect;

  @override
  State<_AssetImageViewer> createState() => _AssetImageViewerState();
}

class _AssetImageViewerState extends State<_AssetImageViewer> {
  late final PageController _controller;
  late int _index;
  late final FocusNode _focusNode;

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex;
    _controller = PageController(initialPage: widget.initialIndex);
    _focusNode = FocusNode();
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.items[_index];
    const hud = AkSemantic.hudOverlay;
    return AkHudScope(
      child: KeyboardListener(
        autofocus: true,
        focusNode: _focusNode,
        onKeyEvent: (event) {
          if (event is KeyDownEvent) {
            if (event.logicalKey == LogicalKeyboardKey.arrowLeft) _move(-1);
            if (event.logicalKey == LogicalKeyboardKey.arrowRight) _move(1);
          }
        },
        child: Dialog(
          backgroundColor: hud.bgSurface,
          shape: RoundedRectangleBorder(
            borderRadius: AkRadius.none,
            side: BorderSide(color: hud.border),
          ),
          insetPadding: const EdgeInsets.all(24),
          child: SizedBox(
            width: double.infinity,
            height: double.infinity,
            child: Stack(
              children: [
                PageView.builder(
                  controller: _controller,
                  itemCount: widget.items.length,
                  onPageChanged: (index) => setState(() => _index = index),
                  itemBuilder: (context, index) => _ViewerImage(
                    item: widget.items[index],
                    previews: widget.previews,
                  ),
                ),
                if (widget.items.length > 1) ...[
                  Positioned(
                    left: 8,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: AkIconButton(
                        size: AkControlSize.lg,
                        tooltip: '上一项',
                        onPressed: () => _move(-1),
                        icon: Icons.chevron_left,
                        iconSize: 26,
                      ),
                    ),
                  ),
                  Positioned(
                    right: 8,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: AkIconButton(
                        size: AkControlSize.lg,
                        tooltip: '下一项',
                        onPressed: () => _move(1),
                        icon: Icons.chevron_right,
                        iconSize: 26,
                      ),
                    ),
                  ),
                ],
                Positioned(
                  top: 8,
                  right: 8,
                  child: AkIconButton(
                    size: AkControlSize.md,
                    tooltip: '关闭预览',
                    onPressed: () => Navigator.pop(context),
                    icon: Icons.close,
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Container(
                    decoration: BoxDecoration(
                      color: hud.bgCanvas,
                      border: Border(top: BorderSide(color: hud.borderSubtle)),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                item.title,
                                style: TextStyle(
                                  color: hud.fg,
                                  fontSize: AkTypography.md,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                [
                                  '${_index + 1} / ${widget.items.length}',
                                  if (widget.bytes(item) case final bytes?)
                                    _formatBytes(bytes),
                                  item.files.first.uri.host,
                                ].join(' · '),
                                style: TextStyle(
                                  color: hud.fgMuted,
                                  fontSize: AkTypography.overline,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Row(
                          children: [
                            Text(
                              '包含在导出中',
                              style: TextStyle(
                                color: hud.fg,
                                fontSize: AkTypography.sm,
                              ),
                            ),
                            const SizedBox(width: 8),
                            AkCheckbox(
                              value: widget.isSelected(item),
                              onChanged: (value) {
                                widget.onSelect(item, value ?? false);
                                setState(() {});
                              },
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _move(int delta) {
    final target = (_index + delta).clamp(0, widget.items.length - 1);
    _controller.animateToPage(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }
}

class _ViewerImage extends StatefulWidget {
  const _ViewerImage({required this.item, required this.previews});

  final AssetItem item;
  final PreviewCache previews;

  @override
  State<_ViewerImage> createState() => _ViewerImageState();
}

class _ViewerImageState extends State<_ViewerImage> {
  Uint8List? _bytes;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final bytes = await widget.previews.load(widget.item.preview);
      if (!mounted) return;
      setState(() {
        _bytes = bytes;
        _error = null;
      });
    } catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    if (bytes != null) {
      return InteractiveViewer(
        maxScale: 6,
        child: Center(
          child: Image.memory(
            bytes,
            fit: BoxFit.contain,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => const Icon(
              Icons.broken_image_outlined,
              size: 48,
              color: Colors.white38,
            ),
          ),
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: AkButton(
          variant: AkButtonVariant.outline,
          size: AkControlSize.sm,
          onPressed: () => setState(() {
            _error = null;
            _load();
          }),
          icon: Icons.refresh,
          label: '加载失败，点击重试',
        ),
      );
    }
    return const Center(child: AkSpinner(size: 26));
  }
}

// ---------- 公共 ----------

String _kindLabel(AssetKind kind) => switch (kind) {
  AssetKind.background => '背景',
  AssetKind.cg => 'CG',
  AssetKind.cutin => '切入图',
  AssetKind.other => '道具图',
  AssetKind.character => '立绘',
  AssetKind.music => 'BGM',
  AssetKind.sfx => '音效',
  AssetKind.script => '脚本',
  AssetKind.video => '视频',
};

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
  return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}

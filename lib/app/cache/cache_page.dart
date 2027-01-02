import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/data/story_repository.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/app/cache/cache_job.dart';

class CachePage extends StatefulWidget {
  const CachePage({
    super.key,
    this.groups = const [],
    this.active = true,
    this.onBack,
    required this.cached,
    this.loading = false,
    this.progressPaths = const <String>{},
    this.completedPaths = const <String>{},
    required this.onBrowse,
    required this.onRetry,
    required this.onOpen,
    this.onOpenWithMode,
    this.onDerive,
    this.onExport,
    this.supportsExport = false,
    required this.jobs,
    required this.onToggleJob,
    required this.onRemoveJob,
    this.onToggleDerive,
    this.onToggleAllJobs,
    this.onCancelAllJobs,
    required this.onDeleteCached,
    required this.deleting,
    required this.caching,
    required this.done,
    required this.total,
    this.exporting = false,
    this.message,
    this.comicPagesBytes = 0,
    this.msrCachedCount = 0,
    this.msrCachedBytes = 0,
    this.onClearComicPages,
    this.onClearMsrAudio,
  });
  final List<StoryGroup> groups;
  final bool active;
  final VoidCallback? onBack;
  final List<StoryEntry> cached;
  final bool loading;

  /// 存有观看进度的条目路径，行内以「继续观看」标识提示。
  final Set<String> progressPaths;
  final Set<String> completedPaths;
  final VoidCallback onBrowse;
  final ValueChanged<CacheJob> onRetry;
  final ValueChanged<StoryEntry> onOpen;
  final void Function(StoryEntry entry, StoryOpenMode mode)? onOpenWithMode;
  final ValueChanged<StoryEntry>? onDerive;
  final ValueChanged<StoryEntry>? onExport;
  final bool supportsExport;
  final Map<String, CacheJob> jobs;
  final ValueChanged<CacheJob> onToggleJob;
  final ValueChanged<CacheJob> onRemoveJob;
  final ValueChanged<CacheJob>? onToggleDerive;
  final VoidCallback? onToggleAllJobs;
  final VoidCallback? onCancelAllJobs;
  final ValueChanged<List<StoryEntry>> onDeleteCached;
  final bool deleting;
  final bool caching;

  /// 有导出任务在后台读取缓存：删除类操作需等待其完成。
  final bool exporting;
  final int done;
  final int total;
  final String? message;
  final int comicPagesBytes;
  final int msrCachedCount;
  final int msrCachedBytes;
  final VoidCallback? onClearComicPages;
  final VoidCallback? onClearMsrAudio;

  @override
  State<CachePage> createState() => _CachePageState();
}

class _CachePageState extends State<CachePage> {
  bool _managing = false;
  final _selectedOffline = <String>{};
  StoryGroup? _activity;

  void _leaveActivity() => setState(() {
    _activity = null;
    _managing = false;
    _selectedOffline.clear();
  });

  @override
  void didUpdateWidget(covariant CachePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _selectedOffline.retainAll(widget.cached.map((entry) => entry.path));
  }

  @override
  Widget build(BuildContext context) {
    final cachedPaths = widget.cached.map((entry) => entry.path).toSet();
    final pending = widget.jobs.values
        .where(
          (job) =>
              job.status != CacheJobStatus.completed &&
              job.status != CacheJobStatus.cancelled &&
              !cachedPaths.contains(job.entry.path),
        )
        .toList();
    final offlineGroups = <StoryGroup>[];
    final ungrouped = {for (final entry in widget.cached) entry.path: entry};
    for (final group in widget.groups) {
      final entries = <StoryEntry>[
        for (final entry in group.entries) ?ungrouped.remove(entry.path),
      ];
      if (entries.isNotEmpty) {
        offlineGroups.add(
          StoryGroup(group.name, entries, entryType: group.entryType),
        );
      }
    }
    if (ungrouped.isNotEmpty) {
      offlineGroups.add(StoryGroup('其他离线剧情', ungrouped.values.toList()));
    }
    final entries = _activity == null
        ? widget.cached
        : offlineGroups
                  .where(
                    (group) =>
                        group.name == _activity!.name &&
                        group.entryType == _activity!.entryType,
                  )
                  .firstOrNull
                  ?.entries ??
              const <StoryEntry>[];
    final progress = widget.jobs.values.fold<double>(
      0,
      (sum, job) =>
          sum +
          (job.status == CacheJobStatus.completed
              ? 1
              : job.total == 0
              ? 0
              : job.done / job.total),
    );
    return PopScope(
      canPop: !widget.active || (_activity == null && widget.onBack == null),
      onPopInvokedWithResult: (didPop, result) {
        if (didPop || !widget.active) return;
        if (_activity != null) {
          _leaveActivity();
        } else {
          widget.onBack?.call();
        }
      },
      child: AkPageTransition(
        transitionKey: (_activity?.name, _activity?.entryType),
        depth: _activity == null ? 0 : 1,
        child: Column(
          children: [
            AkPageHeader(
              key: const Key('cache-header'),
              title: _activity?.name ?? '离线与缓存',
              subtitle: _activity == null
                  ? '${widget.cached.length} 幕已缓存${pending.isEmpty ? '' : ' · ${pending.length} 项下载任务'}'
                  : '已缓存 ${entries.length} 幕',
              leading: _activity == null
                  ? widget.onBack == null
                        ? null
                        : AkIconButton(
                            tooltip: '返回',
                            size: AkControlSize.sm,
                            onPressed: widget.onBack,
                            icon: Icons.arrow_back,
                          )
                  : AkIconButton(
                      tooltip: '返回离线与缓存',
                      size: AkControlSize.sm,
                      onPressed: _leaveActivity,
                      icon: Icons.arrow_back,
                    ),
              trailing: _activity == null || entries.isEmpty
                  ? null
                  : AkButton(
                      variant: AkButtonVariant.ghost,
                      size: AkControlSize.sm,
                      onPressed: widget.deleting
                          ? null
                          : () => setState(() {
                              _managing = !_managing;
                              _selectedOffline.clear();
                            }),
                      label: _managing ? '取消选择' : '批量管理',
                    ),
              bottom: _managing && entries.isNotEmpty
                  ? Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      children: [
                        AkButton(
                          variant: AkButtonVariant.ghost,
                          size: AkControlSize.sm,
                          onPressed: widget.deleting
                              ? null
                              : () => setState(() {
                                  if (_selectedOffline.length ==
                                      entries.length) {
                                    _selectedOffline.clear();
                                  } else {
                                    _selectedOffline.addAll(
                                      entries.map((entry) => entry.path),
                                    );
                                  }
                                }),
                          label: _selectedOffline.length == entries.length
                              ? '取消全选'
                              : '全选',
                        ),
                        AkButton(
                          variant: AkButtonVariant.danger,
                          size: AkControlSize.sm,
                          stripes: true,
                          onPressed:
                              widget.deleting ||
                                  widget.exporting ||
                                  _selectedOffline.isEmpty
                              ? null
                              : () => widget.onDeleteCached(
                                  entries
                                      .where(
                                        (entry) => _selectedOffline.contains(
                                          entry.path,
                                        ),
                                      )
                                      .toList(),
                                ),
                          icon: Icons.delete_outline,
                          label: '删除选中 (${_selectedOffline.length})',
                        ),
                      ],
                    )
                  : null,
            ),
            Expanded(
              child: CustomScrollView(
                key: PageStorageKey('offline-${_activity?.name ?? 'groups'}'),
                slivers: [
                  if (_activity == null &&
                      (widget.caching || widget.message?.isNotEmpty == true))
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (widget.caching) ...[
                              AkProgress(
                                value: widget.total == 0
                                    ? null
                                    : (progress / widget.total).clamp(0, 1),
                                semanticsLabel: '缓存总进度',
                              ),
                              const SizedBox(height: 8),
                              Text(
                                '已处理 ${widget.done} / ${widget.total} 幕',
                                style: TextStyle(
                                  fontSize: AkTypography.sm,
                                  color: AkControlTheme.colorsOf(context)
                                      .fgMuted,
                                ),
                              ),
                            ],
                            if (widget.message?.isNotEmpty == true)
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: SelectableText(
                                  widget.message!,
                                  style: TextStyle(
                                    fontSize: AkTypography.sm,
                                    color: AkControlTheme.colorsOf(context)
                                        .fgSecondary,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  if (_activity == null &&
                      (widget.comicPagesBytes > 0 ||
                          widget.msrCachedCount > 0 ||
                          widget.msrCachedBytes > 0))
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                        child: _mediaCacheSection(context),
                      ),
                    ),
                  if (_activity == null && pending.isNotEmpty)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                      sliver: SliverList.builder(
                        itemCount:
                            pending.length + (pending.length >= 2 ? 1 : 0),
                        itemBuilder: (context, index) {
                          if (pending.length >= 2 && index == 0) {
                            return _batchQueueBar(pending);
                          }
                          final jobIndex = pending.length >= 2
                              ? index - 1
                              : index;
                          return _jobTile(pending[jobIndex], pending);
                        },
                      ),
                    ),
                  if (entries.isEmpty && (_activity != null || pending.isEmpty))
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: AkEmpty(
                        icon: Icons.download_for_offline_outlined,
                        title: widget.loading ? '正在读取离线档案' : '暂无离线档案',
                        message: widget.loading
                            ? '正在读取本地缓存记录。'
                            : _activity == null
                            ? '在剧情馆进入篇章，选择需要离线阅读的剧情。'
                            : '这个篇章的缓存已全部删除。',
                        action: _activity != null
                            ? null
                            : AkButton(
                                variant: AkButtonVariant.outline,
                                onPressed: widget.onBrowse,
                                icon: Icons.library_books_outlined,
                                label: '前往剧情馆',
                              ),
                      ),
                    )
                  else
                    SliverPadding(
                      padding: const EdgeInsets.all(20),
                      sliver: SliverList.builder(
                        itemCount: _activity == null
                            ? offlineGroups.length
                            : entries.length,
                        itemBuilder: (context, index) => _activity == null
                            ? _groupTile(offlineGroups[index])
                            : _offlineTile(entries[index]),
                      ),
                    ),
                  const SliverToBoxAdapter(
                    child: SafeArea(
                      top: false,
                      left: false,
                      right: false,
                      child: SizedBox.shrink(),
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

  String _formatMediaBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Widget _mediaCacheSection(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return AkPanel(
      key: const Key('cache-media-section'),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '衍生馆藏缓存',
            style: TextStyle(
              fontSize: AkTypography.sm,
              fontWeight: FontWeight.w700,
              color: c.fg,
            ),
          ),
          const SizedBox(height: 8),
          if (widget.comicPagesBytes > 0)
            Row(
              children: [
                Icon(Icons.auto_stories_outlined, size: 16, color: c.fgMuted),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '泰拉记事社漫画页面缓存（${_formatMediaBytes(widget.comicPagesBytes)}）',
                    style: TextStyle(
                      fontSize: AkTypography.sm,
                      color: c.fgSecondary,
                    ),
                  ),
                ),
                if (widget.onClearComicPages != null)
                  AkButton(
                    key: const Key('cache-clear-comic-btn'),
                    variant: AkButtonVariant.ghost,
                    size: AkControlSize.xs,
                    label: '清理',
                    onPressed: widget.deleting || widget.exporting
                        ? null
                        : widget.onClearComicPages,
                  ),
              ],
            ),
          if (widget.comicPagesBytes > 0 &&
              (widget.msrCachedCount > 0 || widget.msrCachedBytes > 0))
            const SizedBox(height: 6),
          if (widget.msrCachedCount > 0 || widget.msrCachedBytes > 0)
            Row(
              children: [
                Icon(Icons.album_outlined, size: 16, color: c.fgMuted),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '塞壬唱片离线曲目（${widget.msrCachedCount} 首 · ${_formatMediaBytes(widget.msrCachedBytes)}）',
                    style: TextStyle(
                      fontSize: AkTypography.sm,
                      color: c.fgSecondary,
                    ),
                  ),
                ),
                if (widget.onClearMsrAudio != null)
                  AkButton(
                    key: const Key('cache-clear-msr-btn'),
                    variant: AkButtonVariant.ghost,
                    size: AkControlSize.xs,
                    label: '清理',
                    onPressed: widget.deleting || widget.exporting
                        ? null
                        : widget.onClearMsrAudio,
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _batchQueueBar(List<CacheJob> pending) {
    final c = AkControlTheme.colorsOf(context);
    final activeJobs = pending
        .where(
          (job) =>
              job.status == CacheJobStatus.waiting ||
              job.status == CacheJobStatus.downloading ||
              job.status == CacheJobStatus.paused,
        )
        .toList();
    final allPaused =
        activeJobs.isNotEmpty && activeJobs.every((job) => job.control.paused);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Text(
            '下载队列（${pending.length}）',
            style: TextStyle(
              fontSize: AkTypography.sm,
              fontWeight: FontWeight.w600,
              color: c.fgSecondary,
            ),
          ),
          const Spacer(),
          if (activeJobs.isNotEmpty && widget.onToggleAllJobs != null) ...[
            AkButton(
              key: const Key('cache-toggle-all'),
              variant: AkButtonVariant.outline,
              size: AkControlSize.xs,
              icon: allPaused ? Icons.play_arrow : Icons.pause,
              label: allPaused ? '全部恢复' : '全部暂停',
              onPressed: widget.onToggleAllJobs,
            ),
            const SizedBox(width: 6),
          ],
          if (widget.onCancelAllJobs != null)
            AkButton(
              key: const Key('cache-cancel-all'),
              variant: AkButtonVariant.ghost,
              size: AkControlSize.xs,
              icon: Icons.close,
              label: activeJobs.isEmpty ? '清空失败项' : '取消全部',
              onPressed: widget.onCancelAllJobs,
            ),
        ],
      ),
    );
  }

  Widget _groupTile(StoryGroup group) {
    final c = AkControlTheme.colorsOf(context);
    void openGroup() => setState(() {
      _activity = group;
      _managing = false;
      _selectedOffline.clear();
    });
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AkContextMenuRegion<String>(
        key: ValueKey('offline-group-context-${group.name}'),
        enableLongPress: true,
        mobileSheetTitle: group.name,
        itemBuilder: (context, _) => [
          AkMenuEntry.header(group.name),
          const AkMenuEntry(
            value: 'open',
            icon: Icons.folder_open_outlined,
            label: '查看已缓存幕次',
          ),
          const AkMenuEntry.divider(),
          AkMenuEntry(
            value: 'delete_group',
            icon: Icons.delete_outline,
            danger: true,
            enabled: !widget.deleting && !widget.exporting,
            label: '删除本章全部缓存（${group.entries.length} 幕）',
          ),
        ],
        onSelected: (action) => switch (action) {
          'open' => openGroup(),
          'delete_group' => widget.onDeleteCached(group.entries),
          _ => null,
        },
        child: AkPanel(
          padding: EdgeInsets.zero,
          child: AkListItem(
            key: ValueKey('offline-${group.name}'),
            title: Text(group.name),
            subtitle: Text('已缓存 ${group.entries.length} 幕'),
            trailing: Icon(Icons.chevron_right, size: 18, color: c.fgMuted),
            onTap: openGroup,
          ),
        ),
      ),
    );
  }

  Widget _jobTile(CacheJob job, List<CacheJob> pending) {
    final c = AkControlTheme.colorsOf(context);
    final entry = job.entry;
    final active =
        job.status == CacheJobStatus.waiting ||
        job.status == CacheJobStatus.downloading ||
        job.status == CacheJobStatus.paused;
    final activeJobs = pending
        .where(
          (item) =>
              item.status == CacheJobStatus.waiting ||
              item.status == CacheJobStatus.downloading ||
              item.status == CacheJobStatus.paused,
        )
        .toList();
    final allPaused =
        activeJobs.isNotEmpty &&
        activeJobs.every((item) => item.control.paused);
    final status = switch (job.status) {
      CacheJobStatus.waiting => '等待中',
      CacheJobStatus.paused => '已暂停',
      CacheJobStatus.failed => '下载失败：${job.error ?? '请重试'}',
      _ => job.total == 0 ? '准备中' : '${job.done} / ${job.total}',
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AkContextMenuRegion<String>(
        key: ValueKey('cache-job-context-${entry.path}'),
        enableLongPress: true,
        mobileSheetTitle: entry.title,
        itemBuilder: (context, _) => [
          AkMenuEntry.header(entry.title),
          if (active)
            AkMenuEntry(
              value: 'toggle',
              icon: job.control.paused ? Icons.play_arrow : Icons.pause,
              label: job.control.paused ? '恢复下载' : '暂停下载',
            ),
          if (active && widget.onToggleDerive != null)
            AkMenuEntry(
              value: 'toggle_derive',
              icon: Icons.edit_note,
              label: job.deriveOnComplete && job.autoOpenOnDerive
                  ? '取消完成后自动派生'
                  : '完成后自动打开派生',
            ),
          if (job.status == CacheJobStatus.failed)
            const AkMenuEntry(
              value: 'retry',
              icon: Icons.refresh,
              label: '重试下载',
            ),
          const AkMenuEntry(
            value: 'remove',
            icon: Icons.close,
            danger: true,
            label: '取消并移除任务',
          ),
          if (pending.length >= 2 &&
              ((activeJobs.isNotEmpty && widget.onToggleAllJobs != null) ||
                  widget.onCancelAllJobs != null)) ...[
            const AkMenuEntry.divider(),
            if (activeJobs.isNotEmpty && widget.onToggleAllJobs != null)
              AkMenuEntry(
                value: 'toggle_all',
                icon: allPaused ? Icons.play_arrow : Icons.pause,
                label: allPaused ? '全部恢复' : '全部暂停',
              ),
            if (widget.onCancelAllJobs != null)
              AkMenuEntry(
                value: 'cancel_all',
                icon: Icons.clear_all,
                danger: true,
                label: activeJobs.isEmpty ? '清空失败项' : '取消全部',
              ),
          ],
        ],
        onSelected: (action) => switch (action) {
          'toggle' => widget.onToggleJob(job),
          'toggle_derive' => widget.onToggleDerive?.call(job),
          'retry' => widget.onRetry(job),
          'remove' => widget.onRemoveJob(job),
          'toggle_all' => widget.onToggleAllJobs?.call(),
          'cancel_all' => widget.onCancelAllJobs?.call(),
          _ => null,
        },
        child: AkPanel(
          padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          entry.title,
                          style: TextStyle(
                            fontSize: AkTypography.base,
                            color: c.fg,
                            height: 1.45,
                          ),
                        ),
                        if (job.deriveOnComplete)
                          AkTag(
                            job.autoOpenOnDerive ? '完成后自动派生' : '完成后可派生',
                            key: ValueKey('cache-derive-tag-${entry.path}'),
                            tone: AkTagTone.accentSoft,
                          ),
                      ],
                    ),
                  ),
                  if (active)
                    AkIconButton(
                      size: AkControlSize.sm,
                      tooltip:
                          '${job.control.paused ? '恢复' : '暂停'} ${entry.title}',
                      onPressed: () => widget.onToggleJob(job),
                      icon: job.control.paused ? Icons.play_arrow : Icons.pause,
                    ),
                  if (job.status == CacheJobStatus.failed)
                    AkIconButton(
                      size: AkControlSize.sm,
                      tooltip: '重试失败任务',
                      onPressed: () => widget.onRetry(job),
                      icon: Icons.refresh,
                    ),
                  AkIconButton(
                    size: AkControlSize.sm,
                    tooltip: '删除任务 ${entry.title}',
                    onPressed: () => widget.onRemoveJob(job),
                    icon: Icons.close,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              AkProgress(
                value: job.total == 0
                    ? (job.status == CacheJobStatus.downloading ? null : 0)
                    : (job.done / job.total).clamp(0, 1),
                semanticsLabel: '${entry.title} 缓存进度',
              ),
              const SizedBox(height: 6),
              AnimatedDefaultTextStyle(
                duration: AkMotion.duration(context, AkMotion.fast),
                style: DefaultTextStyle.of(context).style.copyWith(
                  fontSize: AkTypography.sm,
                  color: job.status == CacheJobStatus.failed
                      ? c.danger
                      : c.fgMuted,
                ),
                child: Text(status),
              ),
              if (active && job.deriveOnComplete && widget.onToggleDerive != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: AkCheckbox(
                    key: ValueKey('cache-auto-derive-${entry.path}'),
                    value: job.autoOpenOnDerive,
                    label: '完成后自动打开派生',
                    onChanged: (_) => widget.onToggleDerive?.call(job),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  List<AkMenuEntry<String>> _offlineEntryMenuEntries(
    StoryEntry entry, {
    required bool includeHeader,
  }) => [
    if (includeHeader) AkMenuEntry.header(entry.title),
    if (widget.onOpenWithMode != null) ...[
      AkMenuEntry(
        value: 'play_theater',
        icon: Icons.play_arrow,
        enabled: !widget.deleting,
        label: '剧场播放',
      ),
      AkMenuEntry(
        value: 'read_script',
        icon: Icons.menu_book_outlined,
        enabled: !widget.deleting,
        label: '剧本阅读',
      ),
    ] else
      AkMenuEntry(
        value: 'open',
        icon: Icons.play_arrow,
        enabled: !widget.deleting,
        label: '打开剧情',
      ),
    if (!_managing)
      AkMenuEntry(
        value: 'multiselect',
        icon: Icons.checklist_outlined,
        enabled: !widget.deleting && !widget.exporting,
        label: '多选管理',
      ),
    if (widget.onDerive != null)
      AkMenuEntry(
        value: 'derive',
        icon: Icons.edit_note,
        enabled: !widget.deleting,
        label: '派生到创作',
      ),
    if (widget.supportsExport && widget.onExport != null)
      AkMenuEntry(
        value: 'export',
        icon: Icons.collections_outlined,
        enabled: !widget.deleting,
        label: '导出素材…',
      ),
    const AkMenuEntry.divider(),
    AkMenuEntry(
      value: 'delete',
      icon: Icons.delete_outline,
      danger: true,
      enabled: !widget.deleting && !widget.exporting,
      label: '删除此幕缓存',
    ),
  ];

  void _handleOfflineEntryAction(StoryEntry entry, String action) {
    switch (action) {
      case 'open':
        widget.onOpen(entry);
      case 'play_theater':
        widget.onOpenWithMode?.call(entry, StoryOpenMode.theater);
      case 'read_script':
        widget.onOpenWithMode?.call(entry, StoryOpenMode.script);
      case 'multiselect':
        setState(() {
          _managing = true;
          _selectedOffline.add(entry.path);
        });
      case 'derive':
        widget.onDerive?.call(entry);
      case 'export':
        widget.onExport?.call(entry);
      case 'delete':
        widget.onDeleteCached([entry]);
    }
  }

  Widget _offlineTile(StoryEntry entry) {
    final c = AkControlTheme.colorsOf(context);
    final selected = _selectedOffline.contains(entry.path);
    void toggleSelection() => setState(() {
      if (selected) {
        _selectedOffline.remove(entry.path);
      } else {
        _selectedOffline.add(entry.path);
      }
    });
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AkContextMenuRegion<String>(
        key: ValueKey('offline-entry-context-${entry.path}'),
        enableLongPress: true,
        mobileSheetTitle: entry.title,
        itemBuilder: (context, _) =>
            _offlineEntryMenuEntries(entry, includeHeader: true),
        onSelected: (action) => _handleOfflineEntryAction(entry, action),
        child: AkPanel(
          padding: EdgeInsets.zero,
          child: AkListItem(
            key: ValueKey('offline-entry-${entry.path}'),
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
            leading: _managing
                ? AkCheckbox(
                    value: selected,
                    semanticLabel: '选择离线剧情 ${entry.title}',
                    onChanged: widget.deleting || widget.exporting
                        ? null
                        : (_) => toggleSelection(),
                  )
                : null,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.progressPaths.contains(entry.path)) ...[
                  AkTag(
                    '继续观看',
                    key: ValueKey('continue-${entry.path}'),
                    tone: AkTagTone.warningSoft,
                  ),
                  const SizedBox(height: 6),
                ] else if (widget.completedPaths.contains(entry.path)) ...[
                  AkTag(
                    '已看完',
                    key: ValueKey('completed-${entry.path}'),
                    tone: AkTagTone.successSoft,
                  ),
                  const SizedBox(height: 6),
                ],
                Text(
                  entry.title,
                  style: TextStyle(
                    fontSize: AkTypography.base,
                    color: c.fg,
                    height: 1.45,
                  ),
                ),
              ],
            ),
            trailing: _managing
                ? null
                : AkMenuButton<String>(
                    size: AkControlSize.sm,
                    tooltip: '${entry.title}的更多操作',
                    mobileSheetTitle: entry.title,
                    itemBuilder: (context) =>
                        _offlineEntryMenuEntries(entry, includeHeader: false),
                    onSelected: (action) =>
                        _handleOfflineEntryAction(entry, action),
                  ),
            onTap: _managing
                ? (widget.deleting || widget.exporting ? null : toggleSelection)
                : (widget.deleting ? null : () => widget.onOpen(entry)),
          ),
        ),
      ),
    );
  }
}

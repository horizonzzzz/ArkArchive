// ignore_for_file: invalid_use_of_protected_member

part of '../story_editor_page.dart';

extension _StoryEditorPageWidgets on _StoryEditorPageState {
  /// 桌面端顶部面包屑（P1-4：作品 / 幕 / 分镜 / 指令 逐级可点 + Alt+←/→ 历史按钮）。
  Widget _breadcrumbBar() {
    final scheme = Theme.of(context).colorScheme;
    final style = Theme.of(context).textTheme.labelSmall;
    return Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: '后退（Alt+←）',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
            iconSize: 16,
            onPressed: _navBack.isEmpty ? null : () => _stepNavHistory(-1),
            icon: const Icon(Icons.arrow_back),
          ),
          IconButton(
            tooltip: '前进（Alt+→）',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
            iconSize: 16,
            onPressed: _navForward.isEmpty ? null : () => _stepNavHistory(1),
            icon: const Icon(Icons.arrow_forward),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  InkWell(
                    onTap: () =>
                        setState(() => _workspace = _EditorWorkspace.board),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(project.title, style: style),
                    ),
                  ),
                  Text(' / ', style: style),
                  InkWell(
                    onTap: () => _navigateTo(
                      _scene,
                      0,
                      commandIndex: -1,
                      workspace: _EditorWorkspace.stage,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(scene.title, style: style),
                    ),
                  ),
                  Text(' / ', style: style),
                  InkWell(
                    onTap: () => _navigateTo(
                      _scene,
                      _beat,
                      commandIndex: -1,
                      workspace: _EditorWorkspace.stage,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(beat.title, style: style),
                    ),
                  ),
                  if (_command >= 0) ...[
                    Text(' / ', style: style),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        '指令 ${_command + 1}',
                        style: style?.copyWith(
                          color: scheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          Text(
            '共 ${project.beatCount} 镜 · 约 ${formatEstimatedDuration(project.estimatedSeconds)}',
            style: style?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  /// 常驻传输条（P0-2）：宽屏单行；窄屏紧凑双行避免位置标签截断。
  Widget _transportBar({bool compact = false}) {
    final length = _beatLength;
    final disabled = _busy || length == 0;
    final stops = _stopIndexes();
    final stopAt = stops.where((s) => s <= _command).length;
    final position = _command < 0
        ? '分镜末态 · $length 条指令'
        : stops.isEmpty
        ? '指令 ${_command + 1} / $length'
        : '指令 ${_command + 1} / $length · 第 $stopAt / ${stops.length} 句';
    final firstBtn = IconButton(
      tooltip: '分镜开头（Home）',
      visualDensity: VisualDensity.compact,
      onPressed: disabled ? null : () => _selectCommand(0),
      icon: const Icon(Icons.first_page),
    );
    final prevBtn = IconButton(
      tooltip: '上一句（←）',
      visualDensity: VisualDensity.compact,
      onPressed: disabled ? null : () => _stepStop(-1),
      icon: const Icon(Icons.skip_previous),
    );
    final playBtn = IconButton(
      tooltip: _playing ? '暂停（空格）' : '播放（空格）',
      visualDensity: VisualDensity.compact,
      onPressed: disabled ? null : _togglePlay,
      icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
    );
    final nextBtn = IconButton(
      tooltip: '下一句（→）',
      visualDensity: VisualDensity.compact,
      onPressed: disabled ? null : () => _stepStop(1),
      icon: const Icon(Icons.skip_next),
    );
    final endBtn = IconButton(
      tooltip: '分镜末态（End）',
      visualDensity: VisualDensity.compact,
      onPressed: disabled ? null : () => _selectCommand(length - 1),
      icon: const Icon(Icons.last_page),
    );
    final loopBtn = IconButton(
      tooltip: '循环本段',
      visualDensity: VisualDensity.compact,
      isSelected: _loop,
      onPressed: () => setState(() => _loop = !_loop),
      icon: const Icon(Icons.repeat),
    );
    final speedBtn = OutlinedButton(
      onPressed: disabled
          ? null
          : () => setState(
              () => _speed = _speed == 1
                  ? 2
                  : _speed == 2
                  ? 4
                  : 1,
            ),
      style: OutlinedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        minimumSize: const Size(40, 32),
        padding: const EdgeInsets.symmetric(horizontal: 8),
      ),
      child: Text('$_speed×'),
    );
    final fullBtn = IconButton(
      tooltip: '全屏试播（含音频，从当前分镜开始）',
      visualDensity: VisualDensity.compact,
      onPressed: _busy ? null : () => _preview(_PreviewMode.fromBeat),
      icon: const Icon(Icons.fullscreen),
    );
    if (compact) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(8, 2, 8, 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                firstBtn,
                prevBtn,
                playBtn,
                nextBtn,
                endBtn,
                const Spacer(),
                loopBtn,
                speedBtn,
                fullBtn,
              ],
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      position,
                      style: Theme.of(context).textTheme.labelSmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (_command >= 0)
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        minimumSize: const Size(0, 26),
                      ),
                      onPressed: _openMobileInspectorSheet,
                      icon: const Icon(Icons.tune, size: 15),
                      label: const Text('属性抽屉'),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    }
    return SizedBox(
      height: 44,
      child: Row(
        children: [
          const SizedBox(width: 8),
          firstBtn,
          prevBtn,
          playBtn,
          nextBtn,
          endBtn,
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                position,
                style: Theme.of(context).textTheme.labelSmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          loopBtn,
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: speedBtn,
          ),
          fullBtn,
          const SizedBox(width: 8),
        ],
      ),
    );
  }

  /// 移动端底部检查器抽屉（peek / half / full 可拖拽抽屉）。
  Future<void> _openMobileInspectorSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.55,
        minChildSize: 0.3,
        maxChildSize: 0.92,
        builder: (_, scrollController) => Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 16),
          child: Column(
            children: [
              Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 10),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.outlineVariant,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Expanded(
                child: ListView(
                  controller: scrollController,
                  children: [_buildInspectorWidget()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Map<String, int> _assetUsage(EditorProject value) {
    final usage = {for (final key in value.assets.keys) key: 0};
    for (final scene in value.scenes) {
      for (final beat in scene.beats) {
        for (final entry in beat.commands) {
          for (final argument in entry.args.values) {
            if (usage.containsKey(argument)) {
              usage[argument] = usage[argument]! + 1;
            }
          }
        }
      }
    }
    return usage;
  }

  Future<void> _assets() async {
    var current = project;
    await showDialog<void>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, setDialogState) {
          final usage = _assetUsage(current);
          final unused = usage.values.where((count) => count == 0).length;
          final totalBytes = current.assets.values.fold<int>(
            0,
            (sum, asset) => sum + asset.bytes.length,
          );
          return AlertDialog(
            title: const Text('作品素材'),
            content: SizedBox(
              width: math.min(560, MediaQuery.sizeOf(context).width - 48),
              height: math.min(520, MediaQuery.sizeOf(context).height - 160),
              child: current.assets.isEmpty
                  ? const Center(child: Text('还没有作品素材'))
                  : ListView(
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(
                            '${current.assets.length} 项 · ${(totalBytes / 1024 / 1024).toStringAsFixed(1)} MB',
                          ),
                        ),
                        for (final asset in current.assets.values)
                          ListTile(
                            leading: Icon(
                              asset.isImage
                                  ? Icons.image_outlined
                                  : Icons.audiotrack_outlined,
                            ),
                            title: Text(asset.name),
                            subtitle: Text(
                              '${usage[asset.key]} 处引用 · ${(asset.bytes.length / 1024 / 1024).toStringAsFixed(1)} MB',
                            ),
                          ),
                      ],
                    ),
            ),
            actions: [
              TextButton(
                onPressed: unused == 0
                    ? null
                    : () {
                        final next = current.copyWith(
                          assets: {
                            for (final entry in current.assets.entries)
                              if (usage[entry.key] != 0) entry.key: entry.value,
                          },
                        );
                        current = next;
                        _change(next);
                        setDialogState(() {});
                      },
                child: Text('清理未引用${unused == 0 ? '' : '（$unused）'}'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('完成'),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _toolbar({required bool wide, required bool compact}) {
    final scheme = Theme.of(context).colorScheme;
    Widget tabButton(
      _EditorWorkspace target,
      String label,
      IconData icon, {
      bool compactTab = false,
    }) {
      final active = _workspace == target;
      return InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: () => _selectWorkspace(target),
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: compactTab ? 7 : 10,
            vertical: compactTab ? 5 : 6,
          ),
          decoration: BoxDecoration(
            color: active
                ? scheme.primaryContainer.withValues(alpha: .7)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: active ? scheme.primary : scheme.outlineVariant,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: compactTab ? 14 : 15,
                color: active ? scheme.primary : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 3),
              Text(
                label,
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: active ? scheme.primary : scheme.onSurface,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Row(
      children: [
        if (_failedSave != null)
          IconButton(
            tooltip: '保存失败，点击重试',
            onPressed: _retrySave,
            icon: const Icon(Icons.error_outline, color: Colors.red),
          ),
        if (!compact)
          IconButton(
            tooltip: '本地作品',
            onPressed: _busy ? null : _returnToWorks,
            icon: const Icon(Icons.folder_open),
          ),
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: _busy
                  ? null
                  : () async {
                      final original = project;
                      final title = await _title('作品名称', original.title);
                      if (mounted &&
                          title != null &&
                          identical(project, original) &&
                          title != project.title) {
                        _change(project.copyWith(title: title));
                      }
                    },
              child: compact
                  ? Text(
                      project.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          project.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(_status, style: Theme.of(context).textTheme.labelSmall),
                      ],
                    ),
            ),
          ),
        ),
        if (wide) ...[
          tabButton(
            _EditorWorkspace.stage,
            '演出台',
            Icons.movie_creation_outlined,
          ),
          const SizedBox(width: 6),
          tabButton(_EditorWorkspace.board, '编排台', Icons.grid_view_outlined),
          const SizedBox(width: 6),
          tabButton(_EditorWorkspace.script, '剧本台', Icons.table_rows_outlined),
          const SizedBox(width: 10),
          IconButton(
            tooltip: '全局搜索',
            onPressed: _busy ? null : _openGlobalSearch,
            icon: const Icon(Icons.search),
          ),
          IconButton(
            tooltip: '命令面板（Ctrl+K）',
            onPressed: _busy ? null : _openCommandPalette,
            icon: const Icon(Icons.bolt),
          ),
        ] else ...[
          // 移动端轻量化：仅保留演出台与分镜切换，不上桌面式剧本表格。
          tabButton(
            _EditorWorkspace.stage,
            compact ? '演出' : '演出台',
            Icons.movie_creation_outlined,
            compactTab: compact,
          ),
          const SizedBox(width: 4),
          tabButton(
            _EditorWorkspace.board,
            compact ? '分镜' : '分镜切换',
            Icons.view_carousel_outlined,
            compactTab: compact,
          ),
          if (!compact) ...[
            const SizedBox(width: 4),
            tabButton(
              _EditorWorkspace.script,
              '剧本台',
              Icons.table_rows_outlined,
            ),
          ],
          if (!compact)
            IconButton(
            tooltip: '全局搜索',
            visualDensity: VisualDensity.compact,
            padding: compact ? EdgeInsets.zero : null,
            constraints: compact
                ? const BoxConstraints(minWidth: 32, minHeight: 32)
                : null,
            onPressed: _busy ? null : _openGlobalSearch,
            icon: const Icon(Icons.search, size: 19),
          ),
        ],
        IconButton(
          tooltip: '撤销',
          visualDensity: compact
              ? VisualDensity.compact
              : VisualDensity.standard,
          padding: compact ? EdgeInsets.zero : null,
          constraints: compact
              ? const BoxConstraints(minWidth: 44, minHeight: 44)
              : null,
          onPressed: _busy || _undo.isEmpty
              ? null
              : () => _history(redo: false),
          icon: const Icon(Icons.undo),
        ),
        IconButton(
          tooltip: '重做',
          visualDensity: compact
              ? VisualDensity.compact
              : VisualDensity.standard,
          padding: compact ? EdgeInsets.zero : null,
          constraints: compact
              ? const BoxConstraints(minWidth: 44, minHeight: 44)
              : null,
          onPressed: _busy || _redo.isEmpty ? null : () => _history(redo: true),
          icon: const Icon(Icons.redo),
        ),
        if (compact)
          IconButton(
            tooltip: '全屏试播',
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            onPressed: _busy ? null : () => _preview(_lastPreviewMode),
            icon: const Icon(Icons.play_arrow),
          )
        else
          FilledButton.tonalIcon(
            onPressed: _busy ? null : () => _preview(_lastPreviewMode),
            icon: const Icon(Icons.play_arrow),
            label: const Text('全屏试播'),
          ),
        if (!compact)
          PopupMenuButton<_PreviewMode>(
            tooltip: '选择试播范围',
            enabled: !_busy,
            icon: const Icon(Icons.arrow_drop_down),
            onSelected: (mode) => setState(() => _lastPreviewMode = mode),
            itemBuilder: (_) => const [
              ArchivePopupMenuItem(
                value: _PreviewMode.beat,
                child: Text('仅当前分镜'),
              ),
              ArchivePopupMenuItem(
                value: _PreviewMode.fromBeat,
                child: Text('从当前分镜开始'),
              ),
              ArchivePopupMenuItem(
                value: _PreviewMode.full,
                child: Text('从头播放'),
              ),
            ],
          ),
        PopupMenuButton<String>(
          tooltip: '作品操作',
          enabled: !_busy,
          onSelected: (action) async {
            switch (action) {
              case 'works':
                _returnToWorks();
              case 'search':
                _openGlobalSearch();
              case 'play':
                if (widget.onPlayProject != null) {
                  await widget.onPlayProject!(project);
                }
              case 'range_beat':
                setState(() => _lastPreviewMode = _PreviewMode.beat);
              case 'range_from':
                setState(() => _lastPreviewMode = _PreviewMode.fromBeat);
              case 'range_full':
                setState(() => _lastPreviewMode = _PreviewMode.full);
              case 'assets':
                await _assets();
              case 'export':
                await _export(scriptOnly: false);
              case 'duplicate':
                await _duplicateProject();
              case 'script':
                await _export(scriptOnly: true);
              case 'export_txt':
                await _exportScriptFormat('txt');
              case 'export_csv':
                await _exportScriptFormat('csv');
              case 'export_srt':
                await _exportScriptFormat('srt');
              case 'delete':
                await _deleteProject();
              case 'check':
                final issues = _validateNow(project);
                await _issues(
                  issues.isEmpty ? [const EditorIssue('没有发现结构问题。')] : issues,
                  title: '作品检查',
                ).then((outcome) {
                  if (outcome.goto != null) _gotoIssue(outcome.goto!);
                });
            }
          },
          itemBuilder: (_) => [
            if (compact) ...[
              const ArchivePopupMenuItem(value: 'works', child: Text('返回本地作品')),
              const ArchivePopupMenuItem(value: 'search', child: Text('全局搜索')),
            ],
            ArchivePopupMenuItem(
              value: 'play',
              enabled: widget.onPlayProject != null,
              child: const Text('播放作品'),
            ),
            const ArchivePopupMenuItem(value: 'assets', child: Text('作品素材管理')),
            if (compact) ...[
              const ArchivePopupMenuItem(
                value: 'range_beat',
                child: Text('试播范围：仅当前分镜'),
              ),
              const ArchivePopupMenuItem(
                value: 'range_from',
                child: Text('试播范围：从当前分镜开始'),
              ),
              const ArchivePopupMenuItem(
                value: 'range_full',
                child: Text('试播范围：从头播放'),
              ),
            ],
            const ArchivePopupMenuItem(
              value: 'export',
              child: Text('导出作品（含上传素材）'),
            ),
            const ArchivePopupMenuItem(value: 'script', child: Text('导出纯脚本')),
            const ArchivePopupMenuItem(
              value: 'export_txt',
              child: Text('导出台本 TXT'),
            ),
            const ArchivePopupMenuItem(
              value: 'export_csv',
              child: Text('导出台本 CSV'),
            ),
            const ArchivePopupMenuItem(
              value: 'export_srt',
              child: Text('导出字幕 SRT'),
            ),
            const ArchivePopupMenuItem(value: 'duplicate', child: Text('复制作品')),
            const ArchivePopupMenuItem(value: 'check', child: Text('检查作品')),
            const ArchivePopupMenuItem(value: 'delete', child: Text('删除作品')),
          ],
        ),
      ],
    );
  }

  Widget _sceneBar() => Row(
    children: [
      Expanded(
        child: Padding(
          padding: const EdgeInsets.only(left: 10),
          child: DropdownButton<int>(
            isExpanded: true,
            value: _scene,
            onChanged: (i) {
              if (i != null) _selectBeat(0, sceneIndex: i);
            },
            items: [
              for (final (i, value) in project.scenes.indexed)
                DropdownMenuItem(
                  value: i,
                  child: Text(
                    value.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          ),
        ),
      ),
      PopupMenuButton<String>(
        tooltip: '幕操作',
        onSelected: _sceneAction,
        itemBuilder: (_) => [
          const ArchivePopupMenuItem(value: 'add', child: Text('新建幕')),
          const ArchivePopupMenuItem(value: 'rename', child: Text('重命名幕')),
          ..._reorderMenu(_scene, project.scenes.length),
          ArchivePopupMenuItem(
            value: 'delete',
            enabled: project.scenes.length > 1,
            child: const Text('删除幕'),
          ),
        ],
      ),
    ],
  );

  List<PopupMenuEntry<String>> _reorderMenu(int index, int count) => [
    ArchivePopupMenuItem(
      value: 'up',
      enabled: index > 0,
      child: const Text('向前移动'),
    ),
    ArchivePopupMenuItem(
      value: 'down',
      enabled: index + 1 < count,
      child: const Text('向后移动'),
    ),
  ];

  Widget _outline({required bool vertical, bool showScene = true}) {
    if (!vertical) {
      String beatLabel(int index) {
        final title = scene.beats[index].title.trim();
        return '${index + 1}. ${title.isEmpty ? '未命名分镜' : title}';
      }

      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<int>(
            isExpanded: true,
            value: _beat,
            onChanged: (index) {
              if (index != null) _selectBeat(index);
            },
            items: [
              for (final (index, _) in scene.beats.indexed)
                DropdownMenuItem(
                  value: index,
                  child: Text(
                    beatLabel(index),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          ),
        ),
      );
    }

    final list = ListView.builder(
      key: PageStorageKey(('beats', project.id, _scene, vertical)),
      itemCount: scene.beats.length,
      itemBuilder: (_, i) {
        final label = scene.beats[i].title.trim();
        return ListTile(
          dense: true,
          selected: i == _beat,
          leading: Text('${i + 1}'),
          title: Text(
            label.isEmpty ? '未命名分镜' : label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => _selectBeat(i),
        );
      },
    );
    return Column(
      children: [
        if (showScene) _sceneBar(),
        Expanded(child: list),
      ],
    );
  }

  Widget _commandHeader() {
    final multiCount = _selectedCommands.length;
    final hasClip = _sharedCommandClipboard.isNotEmpty;
    return Row(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(left: 12),
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    beat.title,
                    style: Theme.of(context).textTheme.titleSmall,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    multiCount > 1 ? '已选 $multiCount 条' : 'Shift 连选 · Ctrl 增减',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: multiCount > 1
                          ? Theme.of(context).colorScheme.primary
                          : Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (hasClip)
          IconButton(
            tooltip: '粘贴剪贴板（${_sharedCommandClipboard.length} 条，Ctrl+V）',
            visualDensity: VisualDensity.compact,
            onPressed: _pasteClipboardCommands,
            icon: const Icon(Icons.content_paste, size: 18),
          ),
        PopupMenuButton<String>(
          tooltip: '选择与批量',
          icon: const Icon(Icons.checklist, size: 20),
          onSelected: (action) {
            switch (action) {
              case 'all':
                _selectAllCommands();
              case 'invert':
                _invertCommandSelection();
              case 'copy':
                _copySelectedCommands();
              case 'paste':
                _pasteClipboardCommands();
              case 'clear':
                _clearMultiSelection();
            }
          },
          itemBuilder: (_) => [
            ArchivePopupMenuItem(
              value: 'all',
              enabled: beat.commands.isNotEmpty,
              child: const Text('全选指令（Ctrl+A）'),
            ),
            ArchivePopupMenuItem(
              value: 'invert',
              enabled: beat.commands.isNotEmpty,
              child: const Text('反选指令'),
            ),
            ArchivePopupMenuItem(
              value: 'copy',
              enabled: _selectedCommands.isNotEmpty || _command >= 0,
              child: const Text('复制所选（Ctrl+C）'),
            ),
            ArchivePopupMenuItem(
              value: 'paste',
              enabled: _sharedCommandClipboard.isNotEmpty,
              child: Text('粘贴到播放头后（${_sharedCommandClipboard.length}）'),
            ),
            if (_selectedCommands.length > 1)
              const ArchivePopupMenuItem(value: 'clear', child: Text('取消多选')),
          ],
        ),
        IconButton(
          tooltip: '添加分镜',
          onPressed: () => _beatAction('add'),
          icon: const Icon(Icons.post_add),
        ),
        PopupMenuButton<String>(
          tooltip: '分镜操作',
          onSelected: _beatAction,
          itemBuilder: (_) => [
            const ArchivePopupMenuItem(value: 'rename', child: Text('重命名分镜')),
            const ArchivePopupMenuItem(value: 'duplicate', child: Text('复制分镜')),
            const ArchivePopupMenuItem(value: 'mark', child: Text('标记与备注')),
            ..._reorderMenu(_beat, scene.beats.length),
            ArchivePopupMenuItem(
              value: 'delete',
              enabled: scene.beats.length > 1,
              child: const Text('删除分镜'),
            ),
          ],
        ),
        IconButton(
          tooltip: '添加演出指令',
          onPressed: () => _showCommandChooser(),
          icon: const Icon(Icons.add),
        ),
      ],
    );
  }

  /// P0-3 多选批量操作条（桌面端含批量改说话人；移动端仅轻量复制/删除/取消）。
  Widget _batchBar({bool compact = false}) {
    final scheme = Theme.of(context).colorScheme;
    final count = _selectedCommands.length;
    return Container(
      key: const ValueKey('editor-batch-bar'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: .35),
        border: Border(
          top: BorderSide(color: scheme.primary.withValues(alpha: .4)),
          bottom: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            '已选 $count 条',
            style: Theme.of(context).textTheme.labelMedium
                ?.copyWith(color: scheme.primary, fontWeight: FontWeight.w600),
          ),
          if (!compact) ...[
            SizedBox(
              width: 150,
              child: TextField(
                key: const ValueKey('batch-speaker-input'),
                controller: _batchSpeakerController,
                decoration: const InputDecoration(
                  hintText: '批量修改说话人…',
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (v) => _applyBatchSpeaker(v),
              ),
            ),
            FilledButton.tonal(
              onPressed: () => _applyBatchSpeaker(_batchSpeakerController.text),
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('应用'),
            ),
          ],
          OutlinedButton.icon(
            onPressed: _copySelectedCommands,
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
            ),
            icon: const Icon(Icons.copy, size: 15),
            label: const Text('复制'),
          ),
          OutlinedButton.icon(
            onPressed: _duplicateSelectedCommands,
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
            ),
            icon: const Icon(Icons.copy_all, size: 15),
            label: const Text('创建副本'),
          ),
          OutlinedButton.icon(
            onPressed: _deleteSelectedCommands,
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              foregroundColor: scheme.error,
            ),
            icon: const Icon(Icons.delete_outline, size: 15),
            label: const Text('删除'),
          ),
          TextButton(
            onPressed: _clearMultiSelection,
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            child: const Text('取消选择'),
          ),
        ],
      ),
    );
  }

  void _reorderCommands(int oldIndex, int newIndex) {
    // material_ui 的 onReorderItem 已按「移除旧项后的位置」调整 newIndex，
    // 直接按新位置插入即可。
    final commands = [...beat.commands];
    final moved = commands.removeAt(oldIndex);
    commands.insert(newIndex.clamp(0, commands.length), moved);
    _change(
      _withCommands(commands),
      selected: newIndex.clamp(0, commands.length - 1),
    );
  }

  String _commandSummary(EditCommand entry) {
    if (entry.raw != null) return entry.raw!;
    final value = entry.value;
    return switch (entry.tag) {
      'dialogue' || 'dialog' =>
        value('text').isEmpty
            ? '清除对白框'
            : '对白：${value('text').replaceAll('\n', ' ')}',
      'aside' || 'subtitle' =>
        value('text').isEmpty
            ? '清除文字'
            : '文字：${value('text').replaceAll('\n', ' ')}',
      'background' => '背景：${value('image')}',
      'image' => 'CG：${value('image')}',
      'charslot' => '人物：${value('name')}（${value('slot')}）',
      'character' =>
        '立绘：${value('name')}${value('name2').isEmpty ? '' : ' / ${value('name2')}'}',
      'playmusic' => '播放音乐：${value('key')}',
      'playsound' => '播放音效：${value('key')}',
      'delay' =>
        '等待：${value('time').isEmpty ? value('duration') : value('time')} 秒',
      'bgeffect' || 'effect' => '特效：${value('name')}',
      _ => entry.tag,
    };
  }

  Widget _commands({required bool inlineInspector}) => Column(
    children: [
      _commandHeader(),
      if (_selectedCommands.length > 1) _batchBar(compact: inlineInspector),
      Expanded(
        // 窄屏与宽屏统一支持拖动重排（P0-6 窄屏拖动修复）。
        child: ReorderableListView(
          buildDefaultDragHandles: false,
          onReorderItem: _reorderCommands,
          children: _commandRows(inlineInspector: inlineInspector),
        ),
      ),
    ],
  );

  Future<void> _showCommandContextMenu(int index, Offset globalPosition) async {
    if (!_selectedCommands.contains(index)) {
      _selectCommand(index);
    }
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        globalPosition.dx,
        globalPosition.dy,
        globalPosition.dx + 1,
        globalPosition.dy + 1,
      ),
      items: [
        const ArchivePopupMenuItem(value: 'copy', child: Text('复制（Ctrl+C）')),
        const ArchivePopupMenuItem(value: 'cut', child: Text('剪切（Ctrl+X）')),
        ArchivePopupMenuItem(
          value: 'paste',
          enabled: _sharedCommandClipboard.isNotEmpty,
          child: const Text('粘贴到此处后（Ctrl+V）'),
        ),
        const ArchivePopupMenuItem(
          value: 'duplicate',
          child: Text('创建副本（Ctrl+D）'),
        ),
        const ArchivePopupMenuItem(value: 'insert', child: Text('在此之后插入指令')),
        const ArchivePopupMenuItem(
          value: 'toggle_multi',
          child: Text('加入/移出多选'),
        ),
        const PopupMenuDivider(),
        const ArchivePopupMenuItem(value: 'delete', child: Text('删除（Delete）')),
      ],
    );
    if (action == null) return;
    switch (action) {
      case 'copy':
        _copySelectedCommands();
      case 'cut':
        _copySelectedCommands(cut: true);
      case 'paste':
        _pasteClipboardCommands();
      case 'duplicate':
        _duplicateSelectedCommands();
      case 'insert':
        await _showCommandChooser(insertAt: index + 1);
      case 'toggle_multi':
        _toggleMultiCommand(index);
      case 'delete':
        _deleteSelectedCommands();
    }
  }

  /// 窄屏指令行与内联检查器合并为单个可重排 item，
  /// 避免检查器成为独立拖动单位导致索引错位。
  List<Widget> _commandRows({required bool inlineInspector}) {
    final scheme = Theme.of(context).colorScheme;
    final multiMode = _selectedCommands.length > 1;
    return [
      if (beat.commands.isEmpty)
        Padding(
          key: const ValueKey('empty-command'),
          padding: const EdgeInsets.all(20),
          child: Column(
            children: [
              const Icon(Icons.movie_outlined, size: 36),
              const SizedBox(height: 8),
              const Text('从背景、对白或其他演出指令开始这一幕。'),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: () => _addCommandAt('dialogue', null),
                    icon: const Icon(Icons.chat_bubble_outline),
                    label: const Text('写第一句对白'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => _addCommandAt('background', null),
                    icon: const Icon(Icons.image_outlined),
                    label: const Text('选一张背景图'),
                  ),
                  TextButton.icon(
                    onPressed: _showCommandChooser,
                    icon: const Icon(Icons.add),
                    label: const Text('添加其他指令'),
                  ),
                ],
              ),
            ],
          ),
        ),
      for (final (i, entry) in beat.commands.indexed)
        Column(
          // 行身份按位置而非指令对象标识：每次输入都会创建新的指令对象，
          // 用 ObjectKey(entry) 会让内联检查器随整行被替换，输入一次即丢焦点。
          key: ValueKey('command-$i'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            GestureDetector(
              onSecondaryTapDown: (d) =>
                  _showCommandContextMenu(i, d.globalPosition),
              child: Material(
                color: _selectedCommands.contains(i) && i != _command
                    ? scheme.primaryContainer.withValues(alpha: .28)
                    : Colors.transparent,
                child: ListTile(
                  dense: true,
                  selected: i == _command,
                  leading: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (multiMode)
                        Checkbox(
                          visualDensity: VisualDensity.compact,
                          value: _selectedCommands.contains(i),
                          onChanged: (_) => _toggleMultiCommand(i),
                        ),
                      ReorderableDragStartListener(
                        index: i,
                        child: Icon(
                          Icons.drag_handle,
                          color: scheme.onSurfaceVariant.withValues(alpha: .55),
                        ),
                      ),
                    ],
                  ),
                  title: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onLongPress: () => _toggleMultiCommand(i),
                    child: Text(
                      rawTagNames[entry.tag] ??
                          editorFields[entry.tag]?.$1 ??
                          '原始指令',
                    ),
                  ),
                  subtitle: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onLongPress: () => _toggleMultiCommand(i),
                    child: Text(
                      entry.raw ?? _commandSummary(entry),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  onTap: () => _onTapCommandRow(i),
                  trailing: PopupMenuButton<String>(
                    tooltip: '指令操作 ${i + 1}',
                    onSelected: (action) => _commandAction(i, action),
                    itemBuilder: (_) => [
                      const ArchivePopupMenuItem(
                        value: 'duplicate',
                        child: Text('复制指令'),
                      ),
                      const ArchivePopupMenuItem(
                        value: 'insert',
                        child: Text('在此之后插入'),
                      ),
                      ..._reorderMenu(i, beat.commands.length),
                      const ArchivePopupMenuItem(
                        value: 'delete',
                        child: Text('删除指令'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (inlineInspector && i == _command)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: _buildInspectorWidget(),
              ),
          ],
        ),
    ];
  }

  Widget _buildInspectorWidget() {
    return EditorInspector(
      project: project,
      commands: beat.commands,
      activeIndex: _command,
      selectedIndices: _selectedCommands,
      formVersion: _formVersion,
      focusField: _typing,
      onUpdateCommand: (values, {String? typing}) =>
          _updateCommand(values, typing: typing),
      onUpdateMany: (indices, values) => _updateManyCommands(indices, values),
      onReplaceSource: (updated) {
        if (_command < 0 || _command >= beat.commands.length) return;
        final next = [...beat.commands];
        next[_command] = updated;
        _change(_withCommands(next), selected: _command, typing: 'source');
      },
      onPickMedia: _pick,
      onFocusTypingEnd: (fieldKey) {
        if (_typing == fieldKey) setState(() => _typing = null);
      },

      onContinueDialogue: _continueDialogue,
      onResetCommand: _resetCurrentCommand,
    );
  }
}

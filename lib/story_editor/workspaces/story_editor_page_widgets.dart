// ignore_for_file: invalid_use_of_protected_member

part of '../story_editor_page.dart';

extension _StoryEditorPageWidgets on _StoryEditorPageState {
  /// 桌面端顶部面包屑（P1-4：作品 / 幕 / 分镜 / 指令 逐级可点 + Alt+←/→ 历史按钮）。
  Widget _breadcrumbBar() {
    final c = AkControlTheme.colorsOf(context);
    return Container(
      height: 30,
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border(top: BorderSide(color: c.borderSubtle)),
      ),
      child: Row(
        children: [
          const SizedBox(width: 6),
          AkIconButton(
            tooltip: '后退（Alt+←）',
            size: AkControlSize.xs,
            icon: Icons.arrow_back,
            onPressed: _navBack.isEmpty ? null : () => _stepNavHistory(-1),
          ),
          AkIconButton(
            tooltip: '前进（Alt+→）',
            size: AkControlSize.xs,
            icon: Icons.arrow_forward,
            onPressed: _navForward.isEmpty ? null : () => _stepNavHistory(1),
          ),
          Expanded(
            child: AkBreadcrumbBar(
              items: [
                (
                  label: project.title,
                  onTap: () => _selectWorkspace(_EditorWorkspace.board),
                ),
                (
                  label: scene.title,
                  onTap: () => _navigateTo(
                    _scene,
                    0,
                    commandIndex: -1,
                    workspace: _EditorWorkspace.stage,
                  ),
                ),
                (
                  label: beat.title,
                  onTap: () => _navigateTo(
                    _scene,
                    _beat,
                    commandIndex: -1,
                    workspace: _EditorWorkspace.stage,
                  ),
                ),
                if (_command >= 0) (label: '指令 ${_command + 1}', onTap: null),
              ],
              trailing: Text(
                '共 ${project.beatCount} 镜 · 约 ${formatEstimatedDuration(project.estimatedSeconds)}',
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.overline,
                  color: c.fgMuted,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 常驻传输条（P0-2）：宽屏单行；窄屏紧凑双行避免位置标签截断。
  Widget _transportBar() {
    final c = AkControlTheme.colorsOf(context);
    final length = _beatLength;
    final disabled = _busy || length == 0;
    final stops = _stopIndexes();
    final stopAt = stops.where((s) => s <= _command).length;
    final position = _command < 0
        ? '分镜末态 · $length 条指令'
        : stops.isEmpty
        ? '指令 ${_command + 1} / $length'
        : '指令 ${_command + 1} / $length · 第 $stopAt / ${stops.length} 句';
    final shortPosition = _command < 0 ? '末态' : '${_command + 1}/$length';
    final positionStyle = TextStyle(
      fontFamily: AkTypography.sans,
      fontSize: AkTypography.overline,
      color: c.fgSecondary,
    );
    final firstBtn = AkIconButton(
      tooltip: '分镜开头（Home）',
      size: AkControlSize.sm,
      onPressed: disabled ? null : () => _selectCommand(0),
      icon: Icons.first_page,
    );
    final prevBtn = AkIconButton(
      tooltip: '上一句（←）',
      size: AkControlSize.sm,
      onPressed: disabled ? null : () => _stepStop(-1),
      icon: Icons.skip_previous,
    );
    final playBtn = AkIconButton(
      tooltip: _playing ? '暂停（空格）' : '播放（空格）',
      size: AkControlSize.sm,
      selected: _playing,
      onPressed: disabled ? null : _togglePlay,
      icon: _playing ? Icons.pause : Icons.play_arrow,
    );
    final nextBtn = AkIconButton(
      tooltip: '下一句（→）',
      size: AkControlSize.sm,
      onPressed: disabled ? null : () => _stepStop(1),
      icon: Icons.skip_next,
    );
    final endBtn = AkIconButton(
      tooltip: '分镜末态（End）',
      size: AkControlSize.sm,
      onPressed: disabled ? null : () => _selectCommand(length - 1),
      icon: Icons.last_page,
    );
    final loopBtn = AkIconButton(
      tooltip: '循环本段',
      size: AkControlSize.sm,
      selected: _loop,
      onPressed: () => setState(() => _loop = !_loop),
      icon: Icons.repeat,
    );
    final speedBtn = AkButton(
      variant: AkButtonVariant.standard,
      size: AkControlSize.sm,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      onPressed: disabled
          ? null
          : () => setState(
              () => _speed = _speed == 1
                  ? 2
                  : _speed == 2
                  ? 4
                  : 1,
            ),
      label: '$_speed×',
    );
    final fullBtn = AkIconButton(
      tooltip: '全屏试播（含音频）',
      size: AkControlSize.sm,
      onPressed: _busy
          ? null
          : () => _preview(widget.settings.editorPreviewRange),
      icon: Icons.fullscreen,
    );
    final leading = [firstBtn, prevBtn, playBtn, nextBtn, endBtn];
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        if (maxWidth >= 420) {
          return AkTransportBar(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: SizedBox(
              height: 34,
              child: Row(
                children: [
                  ...leading,
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Text(
                        position,
                        style: positionStyle,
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
                ],
              ),
            ),
          );
        }
        if (maxWidth >= 300) {
          return AkTransportBar(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: SizedBox(
              height: 34,
              child: Row(
                children: [
                  ...leading,
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        shortPosition,
                        style: positionStyle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  loopBtn,
                  speedBtn,
                  fullBtn,
                ],
              ),
            ),
          );
        }
        return AkTransportBar(
          padding: const EdgeInsets.fromLTRB(4, 2, 4, 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(mainAxisSize: MainAxisSize.min, children: leading),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        shortPosition,
                        style: positionStyle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    loopBtn,
                    speedBtn,
                    fullBtn,
                    if (_command >= 0)
                      AkIconButton(
                        tooltip: '属性抽屉',
                        size: AkControlSize.xs,
                        onPressed: _openMobileInspectorSheet,
                        icon: Icons.tune,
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

  /// 移动端底部检查器抽屉（页内 Stack 覆盖层，实时响应式联动顶部舞台）。
  void _openMobileInspectorSheet() {
    if (_command < 0 || _command >= beat.commands.length) return;
    _commitPendingEdits();
    setState(() {
      _multiSelect = false;
      _mobileInspectorOpen = true;
    });
  }

  void _closeMobileInspectorSheet() {
    if (!_mobileInspectorOpen) return;
    _commitPendingEdits();
    FocusScope.of(context).unfocus();
    setState(() => _mobileInspectorOpen = false);
  }

  /// 页内可拖拽底部属性抽屉：保持上方 16:9 舞台持续可见且可交互。
  Widget _mobileInspectorSheetOverlay(double maxHeight) {
    final c = AkControlTheme.colorsOf(context);
    final entry = beat.commands[_command];
    final title =
        rawTagNames[entry.tag] ?? editorFields[entry.tag]?.$1 ?? '原始指令';
    final sheetTitle = '$title · 第 ${_command + 1} 条';
    final safeHeight = math.max(120.0, maxHeight);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    const snapSizes = <double>[0.30, 0.54, 0.92];

    return Positioned.fill(
      child: DraggableScrollableSheet(
        key: const ValueKey('mobile-inspector-sheet'),
        controller: _mobileInspectorController,
        initialChildSize: 0.54,
        minChildSize: 0.18,
        maxChildSize: 0.92,
        snap: true,
        snapSizes: snapSizes,
        builder: (_, scrollController) => AkBottomSheet(
          showDragHandle: false,
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onVerticalDragUpdate: (details) {
                  if (!_mobileInspectorController.isAttached) return;
                  final next =
                      (_mobileInspectorController.size -
                              details.delta.dy / safeHeight)
                          .clamp(0.18, 0.92)
                          .toDouble();
                  _mobileInspectorController.jumpTo(next);
                },
                onVerticalDragEnd: (details) {
                  if (!_mobileInspectorController.isAttached) return;
                  final current = _mobileInspectorController.size;
                  final velocity = details.primaryVelocity ?? 0;
                  if (velocity > 420 || current < 0.24) {
                    _closeMobileInspectorSheet();
                    return;
                  }
                  final target = velocity < -420
                      ? snapSizes.last
                      : snapSizes.reduce(
                          (a, b) =>
                              (a - current).abs() <= (b - current).abs()
                              ? a
                              : b,
                        );
                  unawaited(
                    _mobileInspectorController.animateTo(
                      target,
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                    ),
                  );
                },
                child: Container(
                  decoration: BoxDecoration(
                    color: c.bgSurface2,
                    border: Border(bottom: BorderSide(color: c.borderSubtle)),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Center(
                        child: Container(
                          margin: const EdgeInsets.only(top: 6, bottom: 2),
                          width: 32,
                          height: 3,
                          color: c.borderStrong,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 2, 6, 4),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                sheetTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontFamily: AkTypography.sans,
                                  fontSize: AkTypography.base,
                                  fontWeight: FontWeight.w700,
                                  color: c.fg,
                                ),
                              ),
                            ),
                            AkIconButton(
                              tooltip: '上一条指令',
                              size: AkControlSize.xs,
                              icon: Icons.chevron_left,
                              onPressed: _command <= 0
                                  ? null
                                  : () => _stepCommand(-1),
                            ),
                            AkIconButton(
                              tooltip: '下一条指令',
                              size: AkControlSize.xs,
                              icon: Icons.chevron_right,
                              onPressed: _command + 1 >= beat.commands.length
                                  ? null
                                  : () => _stepCommand(1),
                            ),
                            const SizedBox(width: 2),
                            AkIconButton(
                              key: const ValueKey('mobile-inspector-close'),
                              tooltip: '收起属性',
                              size: AkControlSize.xs,
                              icon: Icons.close,
                              onPressed: _closeMobileInspectorSheet,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: ListView(
                  controller: scrollController,
                  padding: EdgeInsets.fromLTRB(14, 8, 14, 16 + bottomInset),
                  children: [_buildInspectorWidget()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 跨分镜批量替换说话人（P1-15）：不依赖桌面剧本台，选中原说话人、新说话人与作用域后一次写入撤销栈。
  Future<void> _openBatchSpeakerDialog() async {
    final speakers = <String>{
      for (final row in collectScriptRows(project))
        if (row.isDialogue && row.speaker.isNotEmpty) row.speaker,
    }.toList();
    if (speakers.isEmpty) {
      _toast('当前作品还没有可替换的对白说话人');
      return;
    }
    final result = await showAkDialog<_SpeakerReplacement>(
      context: context,
      builder: (_) => _BatchSpeakerDialog(
        project: project,
        activeScene: _scene,
        speakers: speakers,
      ),
    );
    if (!mounted || result == null) return;
    final rows = collectScriptRows(
      project,
      sceneIndex: result.scope == ScriptReplaceScope.currentScene
          ? _scene
          : null,
    ).where((row) => row.isDialogue && row.speaker == result.from).toList();
    _batchReplaceScriptSpeaker(rows, result.to);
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

  (int scene, int beat, int command)? _firstAssetUsage(
    EditorProject value,
    String assetKey,
  ) {
    for (var si = 0; si < value.scenes.length; si++) {
      final s = value.scenes[si];
      for (var bi = 0; bi < s.beats.length; bi++) {
        final cmds = s.beats[bi].commands;
        for (var ci = 0; ci < cmds.length; ci++) {
          if (cmds[ci].args.values.contains(assetKey)) {
            return (si, bi, ci);
          }
        }
      }
    }
    return null;
  }

  Future<void> _assets() async {
    var current = project;
    await showAkDialog<void>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, setDialogState) {
          final c = AkControlTheme.colorsOf(context);
          final usage = _assetUsage(current);
          final unused = usage.values.where((count) => count == 0).length;
          final totalBytes = current.assetBytes;
          final usedMiB = totalBytes / 1024 / 1024;
          void apply(EditorProject next) {
            current = next;
            _change(next);
            setDialogState(() {});
          }

          return AkDialog(
            title: '作品素材',
            size: AkDialogSize.lg,
            content: SizedBox(
              height: math.min(460, MediaQuery.sizeOf(context).height - 220),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '已用 ${usedMiB.toStringAsFixed(1)} MiB / '
                          '${widget.settings.editorAssetLimitMiB} MiB 作品上限'
                          '${current.assets.isEmpty ? '' : ' · ${current.assets.length} 项'}',
                          style: TextStyle(
                            fontFamily: AkTypography.sans,
                            fontSize: AkTypography.sm,
                            color: c.fgSecondary,
                          ),
                        ),
                      ),
                      AkMenuButton<String>(
                        tooltip: '上传本地素材',
                        size: AkControlSize.sm,
                        onSelected: (kind) => _uploadProjectAsset(
                          kind == 'image',
                          current,
                          apply,
                        ),
                        itemBuilder: (_) => const [
                          AkMenuEntry(
                            value: 'image',
                            label: '上传图片',
                            icon: Icons.image_outlined,
                          ),
                          AkMenuEntry(
                            value: 'audio',
                            label: '上传音频',
                            icon: Icons.audiotrack_outlined,
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  AkProgress(
                    value: (totalBytes / _assetLimit).clamp(0.0, 1.0),
                    height: 4,
                    semanticsLabel: '作品素材用量',
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: current.assets.isEmpty
                        ? Center(
                            child: Text(
                              '还没有作品素材，上传后可在素材选择器中按「本作品」取用',
                              style: TextStyle(
                                fontFamily: AkTypography.sans,
                                fontSize: AkTypography.sm,
                                color: c.fgSubtle,
                              ),
                            ),
                          )
                        : ListView(
                            children: [
                              for (final asset in current.assets.values)
                                _assetRow(asset, current, usage, dialog, apply),
                            ],
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              AkButton(
                variant: AkButtonVariant.ghost,
                size: AkControlSize.sm,
                onPressed: unused == 0
                    ? null
                    : () {
                        final next = current.copyWith(
                          assets: {
                            for (final entry in current.assets.entries)
                              if (usage[entry.key] != 0) entry.key: entry.value,
                          },
                        );
                        apply(next);
                      },
                label: '清理未引用${unused == 0 ? '' : '（$unused）'}',
              ),
              AkButton(
                variant: AkButtonVariant.primary,
                size: AkControlSize.sm,
                onPressed: () => Navigator.pop(dialog),
                label: '完成',
              ),
            ],
          );
        },
      ),
    );
  }

  Future<EditorAsset?> _pickProjectAsset({required bool image}) async {
    // 取消选择与解码失败都返回 null，这里不额外提示，避免误报打断上传流程。
    return pickEditorAssetFromStorage(widget.storage, image: image);
  }

  Future<void> _uploadProjectAsset(
    bool image,
    EditorProject current,
    void Function(EditorProject) apply,
  ) async {
    final asset = await _pickProjectAsset(image: image);
    if (!mounted || asset == null) return;
    if (current.assets.containsKey(asset.key)) {
      _toast('该文件已在作品素材中');
      return;
    }
    if (current.assetBytes + asset.bytes.length > _assetLimit) {
      _toast(assetLimitMessage(_assetLimit));
      return;
    }
    apply(current.copyWith(assets: {...current.assets, asset.key: asset}));
  }

  /// 重命名只改展示名与扩展名，沿用原 key（同一份字节），引用无需迁移。
  EditorAsset? _renamedAsset(EditorAsset asset, String rawName) {
    final trimmed = rawName.trim();
    if (trimmed.isEmpty) return null;
    final name = trimmed.toLowerCase().endsWith('.${asset.extension}')
        ? trimmed
        : '$trimmed.${asset.extension}';
    try {
      return EditorAsset.create(
        name,
        asset.bytes,
        width: asset.width,
        height: asset.height,
      );
    } catch (_) {
      return null;
    }
  }

  Widget _assetRow(
    EditorAsset asset,
    EditorProject current,
    Map<String, int> usage,
    BuildContext dialog,
    void Function(EditorProject) apply,
  ) {
    final count = usage[asset.key] ?? 0;
    final entries = <AkMenuEntry<String>>[
      AkMenuEntry.header(asset.name),
      const AkMenuEntry(
        value: 'rename',
        label: '重命名',
        icon: Icons.edit_outlined,
      ),
      const AkMenuEntry(
        value: 'replace_file',
        label: '替换文件（迁移全部引用）',
        icon: Icons.swap_horiz,
      ),
      const AkMenuEntry(
        value: 'export',
        label: '导出文件',
        icon: Icons.download_outlined,
      ),
      if (count > 0)
        const AkMenuEntry(
          value: 'goto',
          label: '跳转到首次引用',
          icon: Icons.my_location,
        ),
      const AkMenuEntry(value: 'copy_key', label: '复制素材键名', icon: Icons.copy),
      if (count == 0) ...[
        const AkMenuEntry.divider(),
        const AkMenuEntry(
          value: 'delete',
          label: '删除未引用素材',
          icon: Icons.delete_outline,
          danger: true,
        ),
      ],
    ];
    return AkContextMenuRegion<String>(
      enableLongPress: true,
      mobileSheetTitle: asset.name,
      itemBuilder: (_, _) => entries,
      onSelected: (action) =>
          _assetAction(action, current, asset, dialog, apply),
      child: AkListItem(
        showBottomBorder: true,
        leading: asset.isImage
            ? SizedBox(
                width: 44,
                height: 44,
                child: EditorMaterialThumbnail(
                  materialKey: asset.key,
                  type: FieldType.background,
                  resources: _resources,
                  localAsset: asset,
                ),
              )
            : EditorMaterialAudioButton(
                materialKey: asset.key,
                resources: _resources,
                localAsset: asset,
              ),
        title: Text(asset.name),
        subtitle: Text(
          '$count 处引用 · '
          '${(asset.bytes.length / 1024 / 1024).toStringAsFixed(1)} MB',
        ),
        trailing: AkMenuButton<String>(
          tooltip: '素材操作',
          size: AkControlSize.sm,
          itemBuilder: (_) => entries,
          onSelected: (action) =>
              _assetAction(action, current, asset, dialog, apply),
        ),
      ),
    );
  }

  Future<void> _assetAction(
    String action,
    EditorProject current,
    EditorAsset asset,
    BuildContext dialog,
    void Function(EditorProject) apply,
  ) async {
    switch (action) {
      case 'rename':
        final name = await _title('素材名称', asset.name);
        if (!mounted || name == null) return;
        final renamed = _renamedAsset(asset, name);
        if (renamed == null) {
          _toast('素材名称无效');
          return;
        }
        if (renamed.name == asset.name) return;
        apply(
          current.copyWith(assets: {...current.assets, asset.key: renamed}),
        );
      case 'replace_file':
        final next = await _pickProjectAsset(image: asset.isImage);
        if (!mounted || next == null) return;
        if (next.isImage != asset.isImage) {
          _toast('替换文件需与原素材类型一致');
          return;
        }
        if (next.key == asset.key) {
          _toast('所选文件与原素材相同');
          return;
        }
        if (!current.assets.containsKey(next.key)) {
          final delta = next.bytes.length - asset.bytes.length;
          if (delta > 0 && current.assetBytes + delta > _assetLimit) {
            _toast(assetLimitMessage(_assetLimit));
            return;
          }
        }
        // 一次事务完成「引用迁移 + 旧资产清理」，撤销即回到替换前。
        apply(
          current.applyMaterialReplace(
            current.previewMaterialReplace(from: asset.key, to: next.key),
            assets: {
              for (final entry in current.assets.entries)
                if (entry.key != asset.key) entry.key: entry.value,
              next.key: next,
            },
          ),
        );
      case 'export':
        final dot = asset.name.lastIndexOf('.');
        final title = dot > 0 ? asset.name.substring(0, dot) : asset.name;
        await widget.storage.exportFile(title, asset.extension, asset.bytes);
        if (mounted) _toast('已导出素材：${asset.name}');
      case 'goto':
        final loc = _firstAssetUsage(current, asset.key);
        if (loc != null) {
          Navigator.pop(dialog);
          _navigateTo(
            loc.$1,
            loc.$2,
            commandIndex: loc.$3,
            workspace: _EditorWorkspace.stage,
          );
        }
      case 'copy_key':
        unawaited(Clipboard.setData(ClipboardData(text: asset.key)));
        _toast('已复制素材键名：${asset.key}');
      case 'delete':
        apply(
          current.copyWith(
            assets: {
              for (final entry in current.assets.entries)
                if (entry.key != asset.key) entry.key: entry.value,
            },
          ),
        );
    }
  }

  Widget _toolbar({required bool wide, required bool compact}) {
    final c = AkControlTheme.colorsOf(context);
    final menuButton = IgnorePointer(
      ignoring: _busy,
      child: Opacity(
        opacity: _busy ? 0.45 : 1,
        child: AkMenuButton<String>(
          tooltip: '作品操作',
          size: AkControlSize.sm,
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
              case 'assets':
                await _assets();
              case 'replace_material':
                await _replaceMaterials();
              case 'speaker':
                await _openBatchSpeakerDialog();
              case 'export_menu':
                await _openExportMenu();
              case 'duplicate':
                await _duplicateProject();
              case 'delete':
                await _deleteProject();
              case 'check':
                final issues = _validateNow(project);
                await _issues(
                  issues.isEmpty
                      ? [const EditorIssue('没有发现结构问题。')]
                      : issues,
                  title: '作品检查',
                ).then((outcome) {
                  if (outcome.goto != null) _gotoIssue(outcome.goto!);
                });
            }
          },
          itemBuilder: (_) => [
            if (compact) ...[
              const AkMenuEntry(value: 'works', label: '返回本地作品'),
              const AkMenuEntry(value: 'search', label: '全局搜索'),
            ],
            AkMenuEntry(
              value: 'play',
              enabled: widget.onPlayProject != null,
              label: '播放作品',
            ),
            const AkMenuEntry(value: 'assets', label: '作品素材管理'),
            const AkMenuEntry(value: 'replace_material', label: '批量替换素材'),
            const AkMenuEntry(value: 'speaker', label: '批量替换对白说话人'),
            const AkMenuEntry(value: 'export_menu', label: '导出…'),
            const AkMenuEntry(value: 'duplicate', label: '复制作品'),
            const AkMenuEntry(value: 'check', label: '检查作品'),
            const AkMenuEntry.divider(),
            const AkMenuEntry(value: 'delete', label: '删除作品', danger: true),
          ],
        ),
      ),
    );
    final titleButton = AkButton(
      variant: AkButtonVariant.ghost,
      size: AkControlSize.sm,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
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
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: AkTypography.md,
                fontWeight: FontWeight.w700,
                color: c.fg,
              ),
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  project.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.md,
                    fontWeight: FontWeight.w700,
                    color: c.fg,
                  ),
                ),
                Text(
                  _status,
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.overline,
                    color: c.fgMuted,
                  ),
                ),
              ],
            ),
    );

    if (compact) {
      // 移动端双行紧凑顶栏：首行展示作品标题与高频主操作，次行用分段控件完整呈现「演出 / 分镜」。
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              if (_failedSave != null)
                AkIconButton(
                  tooltip: '保存失败，点击重试',
                  size: AkControlSize.sm,
                  color: c.danger,
                  onPressed: _retrySave,
                  icon: Icons.error_outline,
                ),
              AkIconButton(
                tooltip: '本地作品',
                size: AkControlSize.sm,
                onPressed: _busy ? null : _returnToWorks,
                icon: Icons.folder_open,
              ),
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: titleButton,
                ),
              ),
              AkIconButton(
                tooltip: _undoTooltip(),
                size: AkControlSize.sm,
                onPressed: _busy || _undo.isEmpty
                    ? null
                    : () => _history(redo: false),
                icon: Icons.undo,
              ),
              AkIconButton(
                tooltip: _redoTooltip(),
                size: AkControlSize.sm,
                onPressed: _busy || _redo.isEmpty
                    ? null
                    : () => _history(redo: true),
                icon: Icons.redo,
              ),
              AkIconButton(
                tooltip: '全屏试播',
                size: AkControlSize.sm,
                variant: AkButtonVariant.primary,
                onPressed: _busy
                    ? null
                    : () => _preview(widget.settings.editorPreviewRange),
                icon: Icons.play_arrow,
              ),
              menuButton,
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 4, 4),
            child: Row(
              children: [
                AkSegmentedControl<int>(
                  key: const ValueKey('mobile-workspace-switcher'),
                  height: 28,
                  selected: _workspace == _EditorWorkspace.board ? 1 : 0,
                  onChanged: (i) => _selectWorkspace(
                    i == 0 ? _EditorWorkspace.stage : _EditorWorkspace.board,
                  ),
                  segments: const [
                    AkSegment(
                      value: 0,
                      label: '演出',
                      icon: Icons.movie_creation_outlined,
                    ),
                    AkSegment(
                      value: 1,
                      label: '分镜',
                      icon: Icons.view_carousel_outlined,
                    ),
                  ],
                ),
                const Spacer(),
                AkIconButton(
                  tooltip: '结构树',
                  size: AkControlSize.sm,
                  selected: _structureDrawerOpen,
                  onPressed: () => setState(() {
                    _structureDrawerOpen = !_structureDrawerOpen;
                    if (_structureDrawerOpen) _mobileInspectorOpen = false;
                  }),
                  icon: Icons.account_tree_outlined,
                ),
                AkIconButton(
                  tooltip: '全局搜索',
                  size: AkControlSize.sm,
                  onPressed: _busy ? null : _openGlobalSearch,
                  icon: Icons.search,
                ),
                AkIconButton(
                  key: const Key('editor-agent-toggle'),
                  tooltip: '剧情助手',
                  size: AkControlSize.sm,
                  selected: _agentPanelOpen,
                  onPressed: _busy ? null : _toggleAgentPanel,
                  icon: Icons.smart_toy_outlined,
                ),
              ],
            ),
          ),
        ],
      );
    }

    final workspaceTabs = AkTabs(
      style: AkTabStyle.underline,
      scrollable: false,
      selectedIndex: _workspace.index,
      onSelected: (i) => _selectWorkspace(_EditorWorkspace.values[i]),
      items: wide
          ? const [
              AkTabItem(label: '演出台', icon: Icons.movie_creation_outlined),
              AkTabItem(label: '编排台', icon: Icons.grid_view_outlined),
              AkTabItem(label: '剧本台', icon: Icons.table_rows_outlined),
            ]
          : const [
              AkTabItem(label: '演出台', icon: Icons.movie_creation_outlined),
              AkTabItem(label: '分镜切换', icon: Icons.view_carousel_outlined),
              AkTabItem(label: '剧本台', icon: Icons.table_rows_outlined),
            ],
    );

    return Row(
      children: [
        if (_failedSave != null)
          AkIconButton(
            tooltip: '保存失败，点击重试',
            size: AkControlSize.sm,
            color: c.danger,
            onPressed: _retrySave,
            icon: Icons.error_outline,
          ),
        AkIconButton(
          tooltip: '本地作品',
          size: AkControlSize.sm,
          onPressed: _busy ? null : _returnToWorks,
          icon: Icons.folder_open,
        ),
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: titleButton,
          ),
        ),
        if (wide) workspaceTabs else Flexible(flex: 4, child: workspaceTabs),
        if (wide) ...[
          const SizedBox(width: 8),
          AkIconButton(
            tooltip: '结构树',
            size: AkControlSize.sm,
            selected: !_structureCollapsed || _structureDrawerOpen,
            onPressed: _toggleStructureTree,
            icon: Icons.account_tree_outlined,
          ),
          AkIconButton(
            tooltip: '全局搜索',
            size: AkControlSize.sm,
            onPressed: _busy ? null : _openGlobalSearch,
            icon: Icons.search,
          ),
          AkIconButton(
            tooltip: '命令面板（Ctrl+K）',
            size: AkControlSize.sm,
            onPressed: _busy ? null : _openCommandPalette,
            icon: Icons.bolt,
          ),
        ] else ...[
          const SizedBox(width: 4),
          AkIconButton(
            tooltip: '结构树',
            size: AkControlSize.sm,
            selected: _structureDrawerOpen,
            onPressed: () => setState(() {
              _structureDrawerOpen = !_structureDrawerOpen;
              if (_structureDrawerOpen) _mobileInspectorOpen = false;
            }),
            icon: Icons.account_tree_outlined,
          ),
          AkIconButton(
            tooltip: '全局搜索',
            size: AkControlSize.sm,
            onPressed: _busy ? null : _openGlobalSearch,
            icon: Icons.search,
          ),
        ],
        if (widget.store.isDesktop &&
            widget.mcpHostController != null &&
            _project != null) ...[
          const SizedBox(width: 4),
          _buildMcpToolbarChip(widget.mcpHostController!, _project!),
        ],
        AkButton(
          key: const Key('editor-agent-toggle'),
          tooltip: '剧情助手',
          size: AkControlSize.sm,
          variant: AkButtonVariant.ghost,
          selected: _agentPanelOpen,
          onPressed: _busy ? null : _toggleAgentPanel,
          icon: Icons.smart_toy_outlined,
          label: '剧情助手',
        ),
        AkIconButton(
          tooltip: _undoTooltip(),
          size: AkControlSize.sm,
          onPressed: _busy || _undo.isEmpty
              ? null
              : () => _history(redo: false),
          icon: Icons.undo,
        ),
        AkIconButton(
          tooltip: _redoTooltip(),
          size: AkControlSize.sm,
          onPressed: _busy || _redo.isEmpty ? null : () => _history(redo: true),
          icon: Icons.redo,
        ),
        const SizedBox(width: 4),
        AkButton(
          variant: AkButtonVariant.primary,
          size: AkControlSize.sm,
          onPressed: _busy
              ? null
              : () => _preview(widget.settings.editorPreviewRange),
          icon: Icons.play_arrow,
          label: '全屏试播',
        ),
        menuButton,
      ],
    );
  }

  Widget _sceneBar() => Row(
    children: [
      Expanded(
        child: Padding(
          padding: const EdgeInsets.only(left: 10, top: 4, bottom: 4),
          child: AkSelect<int>(
            expand: true,
            size: AkControlSize.sm,
            value: _scene,
            onChanged: (i) {
              if (i != null) _selectBeat(0, sceneIndex: i);
            },
            items: [
              for (final (i, value) in project.scenes.indexed)
                AkMenuEntry(value: i, label: value.title),
            ],
          ),
        ),
      ),
      AkMenuButton<String>(
        tooltip: '幕操作',
        size: AkControlSize.sm,
        onSelected: _sceneAction,
        itemBuilder: (_) => [
          const AkMenuEntry(value: 'add', label: '新建幕'),
          const AkMenuEntry(value: 'rename', label: '重命名幕'),
          ..._reorderMenu(_scene, project.scenes.length),
          AkMenuEntry(
            value: 'delete',
            enabled: project.scenes.length > 1,
            danger: true,
            label: '删除幕',
          ),
        ],
      ),
    ],
  );

  List<AkMenuEntry<String>> _reorderMenu(int index, int count) => [
    AkMenuEntry(value: 'up', enabled: index > 0, label: '向前移动'),
    AkMenuEntry(value: 'down', enabled: index + 1 < count, label: '向后移动'),
  ];

  Widget _outline({required bool vertical, bool showScene = true}) {
    if (!vertical) {
      String beatLabel(int index) {
        final title = scene.beats[index].title.trim();
        return '${index + 1}. ${title.isEmpty ? '未命名分镜' : title}';
      }

      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: AkSelect<int>(
          expand: true,
          size: AkControlSize.sm,
          value: _beat,
          onChanged: (index) {
            if (index != null) _selectBeat(index);
          },
          items: [
            for (final (index, _) in scene.beats.indexed)
              AkMenuEntry(value: index, label: beatLabel(index)),
          ],
        ),
      );
    }

    final list = ListView.builder(
      key: PageStorageKey(('beats', project.id, _scene, vertical)),
      itemCount: scene.beats.length,
      itemBuilder: (_, i) {
        final label = scene.beats[i].title.trim();
        return AkListItem(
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

  Widget _commandHeader({
    required bool showBeatActions,
    bool mobileLayout = false,
  }) {
    final c = AkControlTheme.colorsOf(context);
    final multiCount = _selectedCommands.length;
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
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.md,
                      fontWeight: FontWeight.w700,
                      color: c.fg,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    multiCount > 1
                        ? '已选 $multiCount 条'
                        : mobileLayout
                        ? '长按多选'
                        : 'Shift 连选 · Ctrl 增减',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.overline,
                      color: multiCount > 1 ? c.accent : c.fgMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        AkMenuButton<String>(
          tooltip: '选择与批量',
          size: AkControlSize.sm,
          icon: Icons.checklist,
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
            AkMenuEntry(
              value: 'all',
              enabled: beat.commands.isNotEmpty,
              label: '全选指令（Ctrl+A）',
            ),
            AkMenuEntry(
              value: 'invert',
              enabled: beat.commands.isNotEmpty,
              label: '反选指令',
            ),
            AkMenuEntry(
              value: 'copy',
              enabled: _selectedCommands.isNotEmpty || _command >= 0,
              label: '复制所选（Ctrl+C）',
            ),
            AkMenuEntry(
              value: 'paste',
              enabled: _sharedCommandClipboard.isNotEmpty,
              label: '粘贴到播放头后（${_sharedCommandClipboard.length}）',
            ),
            if (_multiSelect) const AkMenuEntry(value: 'clear', label: '取消多选'),
          ],
        ),
        if (showBeatActions) ...[
          AkIconButton(
            tooltip: '添加分镜',
            size: AkControlSize.sm,
            onPressed: () => _beatAction('add'),
            icon: Icons.post_add,
          ),
          AkMenuButton<String>(
            tooltip: '分镜操作',
            size: AkControlSize.sm,
            onSelected: _beatAction,
            itemBuilder: (_) => [
              const AkMenuEntry(value: 'rename', label: '重命名分镜'),
              const AkMenuEntry(value: 'duplicate', label: '复制分镜'),
              const AkMenuEntry(value: 'mark', label: '标记与备注'),
              ..._reorderMenu(_beat, scene.beats.length),
              AkMenuEntry(
                value: 'delete',
                enabled: scene.beats.length > 1,
                danger: true,
                label: '删除分镜',
              ),
            ],
          ),
        ],
        AkIconButton(
          tooltip: '添加演出指令',
          size: AkControlSize.sm,
          onPressed: () => _showCommandChooser(),
          icon: Icons.add,
        ),
      ],
    );
  }

  /// P0-3 / P1-3 / S-05 多选批量操作条：桌面与移动端统一为一排批量操作。
  Widget _batchBar() {
    final c = AkControlTheme.colorsOf(context);
    return AkBatchActionBar(
      key: const ValueKey('editor-batch-bar'),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            '已选 ${_selectedCommands.length} 条',
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.sm,
              color: c.accent,
              fontWeight: FontWeight.w700,
            ),
          ),
          AkButton(
            variant: AkButtonVariant.standard,
            size: AkControlSize.sm,
            onPressed: _copySelectedCommands,
            icon: Icons.copy,
            label: '复制',
          ),
          AkButton(
            variant: AkButtonVariant.standard,
            size: AkControlSize.sm,
            onPressed: _duplicateSelectedCommands,
            icon: Icons.copy_all,
            label: '创建副本',
          ),
          AkButton(
            variant: AkButtonVariant.danger,
            size: AkControlSize.sm,
            onPressed: _deleteSelectedCommands,
            icon: Icons.delete_outline,
            label: '删除',
          ),
          AkButton(
            variant: AkButtonVariant.ghost,
            size: AkControlSize.sm,
            onPressed: _clearMultiSelection,
            label: '取消多选',
          ),
        ],
      ),
    );
  }

  void _reorderCommands(int oldIndex, int newIndex) {
    _commitPendingEdits();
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
      'charslot' => _charSlotSummary(entry),
      'character' =>
        '立绘：${value('name')}${value('name2').isEmpty ? '' : ' / ${value('name2')}'}',
      'charactercutin' => _cutinSummary(entry),
      'decision' => _decisionSummary(entry),
      'predicate' =>
        value('references').trim().isEmpty
            ? '分支汇合（全部放行）'
            : '分支条件：${value('references')}',
      'label' => '标签：${value('name')}',
      'warp' => '跳转 → ${value('name')}',
      'blocker' => switch (value('style')) {
        'slider' => '滑动幕布（水平${value('inverse') == 'true' ? '反向' : ''}）',
        'verticalslider' => '滑动幕布（垂直${value('inverse') == 'true' ? '反向' : ''}）',
        _ => 'blocker',
      },
      'playmusic' => '播放音乐：${value('key')}',
      'stopmusic' =>
        value('fadetime').isEmpty ? '停止音乐' : '停止音乐（${value('fadetime')}s）',
      'musicvolume' =>
        'BGM 音量：${value('volume').isEmpty ? '1' : value('volume')}${value('fadetime').isEmpty || value('fadetime') == '0' ? '' : ' · ${value('fadetime')}s'}',
      'playsound' => '播放音效：${value('key')}',
      'stopsound' =>
        value('channel').isEmpty ? '停止全部音效' : '停止音效：${value('channel')}',
      'soundvolume' =>
        '音效音量：${value('channel').isEmpty ? '默认声道' : value('channel')} → ${value('volume').isEmpty ? '1' : value('volume')}',
      'backgroundtween' || 'imagetween' => _tweenSummary(entry),
      'cameraeffect' => _cameraEffectSummary(entry),
      'camerashake' => _cameraShakeSummary(entry),
      'focusout' => _focusOutSummary(entry),
      'focusparam' =>
        '模糊 ${value('blur') == 'false' ? '关' : '开'} · 滤镜 ${switch (value('effect')) {
          'Grayscale' => '灰度',
          'Colorinverse' => '反色',
          _ => '无',
        }}',
      'curtain' => _curtainSummary(entry),
      'delay' =>
        '等待：${value('time').isEmpty ? value('duration') : value('time')} 秒',
      'bgeffect' || 'effect' => '特效：${value('name')}',
      _ => entry.tag,
    };
  }

  String _charSlotSummary(EditCommand entry) {
    final name = entry.value('name');
    final slot = entry.value('slot');
    final action = entry.value('action');
    final base = name.isNotEmpty
        ? '人物：$name（$slot）'
        : slot.isEmpty
        ? '人物：清除全部'
        : '人物：（$slot）';
    return action.isEmpty ? base : '$base · $action';
  }

  String _cutinSummary(EditCommand entry) {
    final id = entry.value('widgetid');
    final name = entry.value('name');
    if (name.isEmpty) return '关闭切入${id.isEmpty ? '' : ' #$id'}';
    return '切入${id.isEmpty ? '' : ' #$id'}：$name';
  }

  String _decisionSummary(EditCommand entry) {
    final raw = entry.value('options');
    if (raw.trim().isEmpty) return '分支选项（空）';
    final labels = [
      for (final item in raw.split(';'))
        item.replaceFirst(RegExp(r'^&'), '').trim(),
    ].where((s) => s.isNotEmpty).join(' / ');
    return '选项：${labels.isEmpty ? raw : labels}';
  }

  String _tweenSummary(EditCommand entry) {
    final parts = <String>[];
    if (entry.value('xto').isNotEmpty || entry.value('yto').isNotEmpty) {
      parts.add(
        '位移(${entry.value('xto').isEmpty ? '-' : entry.value('xto')},${entry.value('yto').isEmpty ? '-' : entry.value('yto')})',
      );
    }
    if (entry.value('xscaleto').isNotEmpty ||
        entry.value('yscaleto').isNotEmpty) {
      parts.add(
        '缩放(${entry.value('xscaleto').isEmpty ? '-' : entry.value('xscaleto')},${entry.value('yscaleto').isEmpty ? '-' : entry.value('yscaleto')})',
      );
    }
    final dur = entry.value('duration');
    if (dur.isNotEmpty) parts.add('${dur}s');
    if (entry.value('loop') == 'true') parts.add('循环');
    return parts.isEmpty ? entry.tag : parts.join(' · ');
  }

  String _cameraEffectSummary(EditCommand entry) {
    final effect = switch (entry.value('effect')) {
      'Colorinverse' => '反色',
      'Grayscale' => '灰度',
      final other => other.isEmpty ? '灰度' : other,
    };
    final keep = entry.value('keep') == 'true';
    final amount = entry.value('amount');
    if (!keep) return '关闭$effect';
    return effect == '灰度' && amount.isNotEmpty
        ? '$effect $amount'
        : '$effect（保持）';
  }

  String _cameraShakeSummary(EditCommand entry) {
    if (entry.value('stop') == 'true') return '停止持续震动';
    final dur = double.tryParse(entry.value('duration'));
    final x = entry.value('xstrength').isEmpty ? '1' : entry.value('xstrength');
    final y = entry.value('ystrength').isEmpty ? '0' : entry.value('ystrength');
    final timing = dur != null && dur < 0
        ? '持续'
        : entry.value('duration').isEmpty
        ? '持续'
        : '${entry.value('duration')}s';
    return '强度 $x×$y · $timing';
  }

  String _focusOutSummary(EditCommand entry) {
    final target = switch (entry.value('type')) {
      'bg' => '背景',
      'char' => '立绘',
      'cg' => '插图',
      'lbg' => '大背景',
      'cgitem' => 'CG道具',
      final other => other.isEmpty ? '背景' : other,
    };
    final to = entry.value('to').isEmpty ? '0' : entry.value('to');
    return '$target → 模糊 $to';
  }

  String _curtainSummary(EditCommand entry) {
    final dir = entry.value('direction').trim();
    if (dir.isEmpty) return '清除全部幕布';
    final label = editorFields['curtain']!.$2.first.options[dir] ?? '方向 $dir';
    final to = entry.value('fillto').isEmpty ? '0' : entry.value('fillto');
    return '$label → $to';
  }

  Widget _commands({
    required bool inlineInspector,
    bool mobileLayout = false,
  }) => Column(
    children: [
      _commandHeader(
        showBeatActions: inlineInspector || mobileLayout,
        mobileLayout: mobileLayout,
      ),
      // 只有显式多选态（长按/Ctrl/勾选）才显示批量条，轻点单行不进入多选。
      if (_multiSelect && _selectedCommands.isNotEmpty) _batchBar(),
      Expanded(
        child: AkContextMenuRegion<String>(
          key: const ValueKey('commands-empty-context'),
          itemBuilder: (_, _) => [
            const AkMenuEntry.header('指令列表'),
            const AkMenuEntry(value: 'add', label: '添加演出指令…', icon: Icons.add),
            AkMenuEntry(
              value: 'paste',
              enabled: _sharedCommandClipboard.isNotEmpty,
              label: '粘贴到末尾',
              icon: Icons.content_paste,
              shortcutLabel: 'Ctrl+V',
            ),
            AkMenuEntry(
              value: 'select_all',
              enabled: beat.commands.isNotEmpty,
              label: '全选指令',
              icon: Icons.select_all,
              shortcutLabel: 'Ctrl+A',
            ),
            AkMenuEntry(
              value: 'invert',
              enabled: beat.commands.isNotEmpty,
              label: '反选指令',
              icon: Icons.flip,
            ),
            const AkMenuEntry.divider(),
            const AkMenuEntry(
              value: 'preview',
              label: '从本镜全屏试播',
              icon: Icons.play_arrow,
            ),
          ],
          onSelected: (action) {
            switch (action) {
              case 'add':
                unawaited(_showCommandChooser());
              case 'paste':
                _pasteClipboardCommands();
              case 'select_all':
                _selectAllCommands();
              case 'invert':
                _invertCommandSelection();
              case 'preview':
                _previewFromBeat(_scene, _beat);
            }
          },
          // 窄屏与宽屏统一支持拖动重排（P0-6 窄屏拖动修复）。
          child: ReorderableListView(
            buildDefaultDragHandles: false,
            onReorderItem: _reorderCommands,
            children: _commandRows(
              inlineInspector: inlineInspector,
              mobileLayout: mobileLayout,
            ),
          ),
        ),
      ),
    ],
  );

  List<AkMenuEntry<String>> _commandContextEntries(int index) {
    final isMulti = _multiSelect && _selectedCommands.contains(index);
    final entry = beat.commands[index];
    final title =
        rawTagNames[entry.tag] ?? editorFields[entry.tag]?.$1 ?? '原始指令';
    return [
      AkMenuEntry.header(
        isMulti
            ? '已选 ${_selectedCommands.length} 条指令'
            : '#${index + 1} · $title',
      ),
      const AkMenuEntry(
        value: 'copy',
        label: '复制',
        icon: Icons.copy,
        shortcutLabel: 'Ctrl+C',
      ),
      const AkMenuEntry(
        value: 'cut',
        label: '剪切',
        icon: Icons.content_cut,
        shortcutLabel: 'Ctrl+X',
      ),
      AkMenuEntry(
        value: 'paste',
        enabled: _sharedCommandClipboard.isNotEmpty,
        label: '粘贴到此处后',
        icon: Icons.content_paste,
        shortcutLabel: 'Ctrl+V',
      ),
      const AkMenuEntry(
        value: 'duplicate',
        label: '创建副本',
        icon: Icons.copy_all,
        shortcutLabel: 'Ctrl+D',
      ),
      const AkMenuEntry.divider(),
      if (!isMulti) ...[
        const AkMenuEntry(
          value: 'insert_before',
          label: '在此之前插入指令…',
          icon: Icons.vertical_align_top,
        ),
        const AkMenuEntry(value: 'insert', label: '在此之后插入指令…', icon: Icons.add),
        AkMenuEntry(
          value: 'up',
          enabled: index > 0,
          label: '上移指令',
          icon: Icons.arrow_upward,
        ),
        AkMenuEntry(
          value: 'down',
          enabled: index + 1 < beat.commands.length,
          label: '下移指令',
          icon: Icons.arrow_downward,
        ),
      ] else
        const AkMenuEntry(
          value: 'insert',
          label: '在所选之后插入指令…',
          icon: Icons.add,
        ),
      if (isMulti) ...[
        const AkMenuEntry(
          value: 'toggle_multi',
          label: '从多选中移除此条',
          icon: Icons.checklist,
        ),
        const AkMenuEntry(
          value: 'clear_selection',
          label: '取消多选',
          icon: Icons.deselect,
        ),
      ],
      const AkMenuEntry.divider(),
      const AkMenuEntry(
        value: 'delete',
        label: '删除',
        icon: Icons.delete_outline,
        shortcutLabel: 'Del',
        danger: true,
      ),
    ];
  }

  Future<void> _handleCommandContextAction(int index, String action) async {
    switch (action) {
      case 'copy':
        _copySelectedCommands();
      case 'cut':
        _copySelectedCommands(cut: true);
      case 'paste':
        _pasteClipboardCommands(after: index);
      case 'duplicate':
        _duplicateSelectedCommands();
      case 'insert_before':
        await _showCommandChooser(insertAt: index);
      case 'insert':
        await _showCommandChooser(
          insertAt: _effectiveSelectedSorted().last + 1,
        );
      case 'up':
        _commandAction(index, 'up');
      case 'down':
        _commandAction(index, 'down');
      case 'toggle_multi':
        _toggleMultiCommand(index);
      case 'clear_selection':
        _clearMultiSelection();
      case 'delete':
        _deleteSelectedCommands();
    }
  }

  Future<void> _openCommandContextMenuAt(
    int index,
    Offset globalPosition, {
    required bool fromLongPress,
  }) async {
    if (!mounted || index < 0 || index >= beat.commands.length) return;
    if (fromLongPress) {
      unawaited(HapticFeedback.mediumImpact());
    }
    if (!_selectedCommands.contains(index)) {
      _selectCommand(index);
    }
    final picked = await showAkMenu<String>(
      context: context,
      entries: _commandContextEntries(index),
      anchorOffset: globalPosition,
      preferBottomSheetOnMobile: fromLongPress,
    );
    if (mounted && picked != null) {
      await _handleCommandContextAction(index, picked);
    }
  }

  /// 窄屏指令行保持紧凑单行；参数编辑改走页内可拖拽底部属性抽屉。
  List<Widget> _commandRows({
    required bool inlineInspector,
    bool mobileLayout = false,
  }) {
    final c = AkControlTheme.colorsOf(context);
    final isMobile = inlineInspector || mobileLayout;
    final multiMode = _multiSelect && _selectedCommands.isNotEmpty;
    final aiHighlighted = _isAiHighlightedBeat();
    // 只有显式多选态才显示勾选框，轻点单行只切播放头（再点打开抽屉），长按一行才进入多选。
    return [
      if (beat.commands.isEmpty)
        Padding(
          key: const ValueKey('empty-command'),
          padding: const EdgeInsets.all(20),
          child: Column(
            children: [
              Icon(Icons.movie_outlined, size: 36, color: c.fgSubtle),
              const SizedBox(height: 8),
              Text(
                '从背景、对白或其他演出指令开始这一幕。',
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  color: c.fgSecondary,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  AkButton(
                    variant: AkButtonVariant.primary,
                    size: AkControlSize.sm,
                    onPressed: () => _addCommandAt('dialogue', null),
                    icon: Icons.chat_bubble_outline,
                    label: '写第一句对白',
                  ),
                  AkButton(
                    variant: AkButtonVariant.standard,
                    size: AkControlSize.sm,
                    onPressed: () => _addCommandAt('background', null),
                    icon: Icons.image_outlined,
                    label: '选一张背景图',
                  ),
                  AkButton(
                    variant: AkButtonVariant.ghost,
                    size: AkControlSize.sm,
                    onPressed: _showCommandChooser,
                    icon: Icons.add,
                    label: '添加其他指令',
                  ),
                ],
              ),
            ],
          ),
        ),
      for (final (i, entry) in beat.commands.indexed)
        Column(
          // 行身份按位置而非指令对象标识：每次输入都会创建新的指令对象，
          // 用 ObjectKey(entry) 会让聚焦中的控件随整行被替换。
          key: ValueKey('command-$i'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AkContextMenuRegion<String>(
              onBeforeOpen: (_) {
                if (!_selectedCommands.contains(i)) {
                  _selectCommand(i);
                }
              },
              itemBuilder: (_, _) => _commandContextEntries(i),
              onSelected: (action) =>
                  unawaited(_handleCommandContextAction(i, action)),
              child: _HoverableCommandRow(
                index: i,
                inlineInspector: isMobile,
                selected: i == _command,
                multiSelected: _selectedCommands.contains(i),
                multiMode: multiMode,
                skippedInBranch: _skippedCommands.contains(i),
                aiHighlighted: aiHighlighted,
                titleText:
                    rawTagNames[entry.tag] ??
                    editorFields[entry.tag]?.$1 ??
                    '原始指令',
                subtitleText: entry.raw ?? _commandSummary(entry),
                onTap: () => _onTapCommandRow(
                  i,
                  openInspectorIfSelected: mobileLayout,
                ),
                onToggleMulti: () => _toggleMultiCommand(i),
                onInsertAfter: () => unawaited(_insertCommand(i)),
                onEditCommand: mobileLayout
                    ? () {
                        if (i != _command) _selectCommand(i);
                        _openMobileInspectorSheet();
                      }
                    : null,
                onOpenMenuAt: (globalPosition) => unawaited(
                  _openCommandContextMenuAt(
                    i,
                    globalPosition,
                    fromLongPress: false,
                  ),
                ),
                onLongPressMenuAt: (globalPosition) => unawaited(
                  _openCommandContextMenuAt(
                    i,
                    globalPosition,
                    fromLongPress: true,
                  ),
                ),
                mobileTrailing: isMobile
                    ? AkMenuButton<String>(
                        tooltip: '指令操作 ${i + 1}',
                        size: AkControlSize.xs,
                        onSelected: (action) => _commandAction(i, action),
                        itemBuilder: (_) => [
                          if (mobileLayout)
                            const AkMenuEntry(
                              value: 'edit',
                              label: '编辑属性',
                              icon: Icons.tune,
                            ),
                          const AkMenuEntry(value: 'duplicate', label: '复制指令'),
                          const AkMenuEntry(value: 'insert', label: '在此之后插入'),
                          ..._reorderMenu(i, beat.commands.length),
                          const AkMenuEntry(
                            value: 'delete',
                            label: '删除指令',
                            danger: true,
                          ),
                        ],
                      )
                    : null,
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

  Widget _buildInspectorWidget({GlobalKey<FormState>? formKey}) {
    final inspector = EditorInspector(
      materialIndex: _resources.materialIndex,
      mediaCatalog: _mediaCatalog,
      project: project,
      commands: beat.commands,
      activeIndex: _command,
      selectedIndices: _selectedCommands,
      formVersion: _formVersion,
      focusField: _typing,
      issues: _issuesFor(_scene, _beat, _command),
      frequentSpeakers: collectFrequentSpeakers(project),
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
      expandAdvancedByDefault: widget.settings.editorExpandAdvanced,
      onContinueDialogue: _continueDialogue,
      onResetCommand: _resetCurrentCommand,
    );
    if (_selectedCommands.length < 2) return inspector;
    return Form(key: formKey ?? _multiFormKey, child: inspector);
  }
}

/// 宽屏指令行悬停包装：悬停或选中态显现 `+` 与 `⋯` 快捷入口，悬停或多选态显现左侧 `AkCheckbox`（S-05）。
class _HoverableCommandRow extends StatefulWidget {
  const _HoverableCommandRow({
    required this.index,
    required this.inlineInspector,
    required this.selected,
    required this.multiSelected,
    required this.multiMode,
    this.skippedInBranch = false,
    this.aiHighlighted = false,
    required this.titleText,
    required this.subtitleText,
    required this.onTap,
    required this.onToggleMulti,
    required this.onInsertAfter,
    required this.onOpenMenuAt,
    required this.onLongPressMenuAt,
    this.onEditCommand,
    this.mobileTrailing,
  });

  final int index;
  final bool inlineInspector;
  final bool selected;
  final bool multiSelected;
  final bool multiMode;
  final bool skippedInBranch;
  final bool aiHighlighted;
  final String titleText;
  final String subtitleText;
  final VoidCallback onTap;
  final VoidCallback onToggleMulti;
  final VoidCallback onInsertAfter;
  final ValueChanged<Offset> onOpenMenuAt;
  final ValueChanged<Offset> onLongPressMenuAt;
  final VoidCallback? onEditCommand;
  final Widget? mobileTrailing;

  @override
  State<_HoverableCommandRow> createState() => _HoverableCommandRowState();
}

class _HoverableCommandRowState extends State<_HoverableCommandRow> {
  bool _hovered = false;
  final _moreKey = GlobalKey();

  void _openTrailingMenu() {
    final box = _moreKey.currentContext?.findRenderObject() as RenderBox?;
    final anchor = box == null
        ? Offset.zero
        : box.localToGlobal(Offset(box.size.width, box.size.height));
    widget.onOpenMenuAt(anchor);
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final i = widget.index;
    final showCheckbox =
        widget.multiMode || (!widget.inlineInspector && _hovered);
    final showDesktopTrailing =
        !widget.inlineInspector && (_hovered || widget.selected);

    return MouseRegion(
      onEnter: (_) {
        if (!_hovered) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered) setState(() => _hovered = false);
      },
      child: AkListItem(
        dense: true,
        selected: widget.selected,
        padding: widget.inlineInspector
            ? null
            : const EdgeInsets.fromLTRB(AkSpacing.s2, 7, AkSpacing.s3, 7),
        backgroundColor: widget.multiSelected && !widget.selected
            ? c.accentSubtle
            : null,
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.aiHighlighted)
              Container(
                width: 2,
                height: 20,
                margin: const EdgeInsets.only(right: 6),
                color: c.accent,
              ),
            if (!widget.inlineInspector) ...[
              // 桌面端固定保留勾选框占位宽度，避免悬停出现多选框时推动手柄与标题造成 UI 跳动。
              SizedBox(
                width: AkSizing.checkboxSize,
                height: AkSizing.checkboxSize,
                child: showCheckbox
                    ? AkCheckbox(
                        key: ValueKey('command-checkbox-$i'),
                        value: widget.multiSelected,
                        semanticLabel: '勾选指令 ${i + 1}',
                        onChanged: (_) => widget.onToggleMulti(),
                      )
                    : null,
              ),
              const SizedBox(width: 6),
              ReorderableDragStartListener(
                index: i,
                child: Icon(Icons.drag_handle, color: c.fgSubtle),
              ),
            ] else if (showCheckbox) ...[
              // 窄屏无悬停态，仅在整列进入多选模式时统一展示勾选框，不额外侵占常态宽度。
              AkCheckbox(
                key: ValueKey('command-checkbox-$i'),
                value: widget.multiSelected,
                semanticLabel: '勾选指令 ${i + 1}',
                onChanged: (_) => widget.onToggleMulti(),
              ),
              const SizedBox(width: 4),
            ],
          ],
        ),
        title: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onLongPress: widget.inlineInspector ? widget.onToggleMulti : null,
          onLongPressStart: !widget.inlineInspector
              ? (details) => widget.onLongPressMenuAt(details.globalPosition)
              : null,
          child: Opacity(
            opacity: widget.skippedInBranch ? 0.52 : 1,
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    widget.titleText,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (widget.skippedInBranch) ...[
                  const SizedBox(width: 6),
                  const AkTag('当前分支不执行', tone: AkTagTone.warningSoft),
                ],
              ],
            ),
          ),
        ),
        subtitle: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onLongPress: widget.inlineInspector ? widget.onToggleMulti : null,
          onLongPressStart: !widget.inlineInspector
              ? (details) => widget.onLongPressMenuAt(details.globalPosition)
              : null,
          child: Opacity(
            opacity: widget.skippedInBranch ? 0.52 : 1,
            child: Text(
              widget.subtitleText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        onTap: widget.onTap,
        trailing: widget.inlineInspector
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.onEditCommand != null &&
                      widget.selected &&
                      !widget.multiMode)
                    AkIconButton(
                      key: ValueKey('command-edit-$i'),
                      tooltip: '编辑属性 ${i + 1}',
                      size: AkControlSize.xs,
                      color: c.accent,
                      icon: Icons.tune,
                      onPressed: widget.onEditCommand,
                    ),
                  if (widget.mobileTrailing != null) widget.mobileTrailing!,
                  ReorderableDragStartListener(
                    index: i,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Icon(Icons.drag_handle, color: c.fgSubtle),
                    ),
                  ),
                ],
              )
            : SizedBox(
                // 桌面端同样固定右侧快捷按钮区宽度，防止悬停时右侧长副标题截断位置跳动。
                width: AkSizing.iconButtonSize(AkControlSize.xs) * 2 + 2,
                height: AkSizing.iconButtonSize(AkControlSize.xs),
                child: showDesktopTrailing
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AkIconButton(
                            key: ValueKey('command-insert-$i'),
                            tooltip: '在此之后插入指令',
                            size: AkControlSize.xs,
                            icon: Icons.add,
                            onPressed: widget.onInsertAfter,
                          ),
                          const SizedBox(width: 2),
                          KeyedSubtree(
                            key: _moreKey,
                            child: AkIconButton(
                              key: ValueKey('command-more-$i'),
                              tooltip: '指令操作 ${i + 1}',
                              size: AkControlSize.xs,
                              icon: Icons.more_horiz,
                              onPressed: _openTrailingMenu,
                            ),
                          ),
                        ],
                      )
                    : null,
              ),
      ),
    );
  }
}

/// 批量替换说话人的确认结果：原说话人、新说话人与作用域。
typedef _SpeakerReplacement = ({
  String from,
  String to,
  ScriptReplaceScope scope,
});

/// 跨分镜批量替换说话人弹窗（P1-15）：列出已有说话人，实时预览影响句数。
class _BatchSpeakerDialog extends StatefulWidget {
  const _BatchSpeakerDialog({
    required this.project,
    required this.activeScene,
    required this.speakers,
  });

  final EditorProject project;
  final int activeScene;
  final List<String> speakers;

  @override
  State<_BatchSpeakerDialog> createState() => _BatchSpeakerDialogState();
}

class _BatchSpeakerDialogState extends State<_BatchSpeakerDialog> {
  final _from = TextEditingController();
  final _to = TextEditingController();
  ScriptReplaceScope _scope = ScriptReplaceScope.project;

  @override
  void initState() {
    super.initState();
    _from.text = widget.speakers.first;
  }

  @override
  void dispose() {
    _from.dispose();
    _to.dispose();
    super.dispose();
  }

  int get _affected {
    final from = _from.text.trim();
    if (from.isEmpty) return 0;
    return collectScriptRows(
      widget.project,
      sceneIndex: _scope == ScriptReplaceScope.currentScene
          ? widget.activeScene
          : null,
    ).where((row) => row.isDialogue && row.speaker == from).length;
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final affected = _affected;
    final to = _to.text.trim();
    return AkDialog(
      title: '批量替换说话人',
      size: AkDialogSize.md,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AkTabs(
            style: AkTabStyle.pill,
            scrollable: false,
            selectedIndex: _scope.index,
            onSelected: (i) =>
                setState(() => _scope = ScriptReplaceScope.values[i]),
            items: const [
              AkTabItem(label: '整部作品'),
              AkTabItem(label: '当前幕'),
            ],
          ),
          const SizedBox(height: AkSpacing.s3),
          AkInput(
            controller: _from,
            labelText: '原说话人',
            hintText: '要替换的说话人',
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: AkSpacing.s2),
          Wrap(
            spacing: AkSpacing.s2,
            runSpacing: AkSpacing.s2,
            children: [
              for (final speaker in widget.speakers.take(6))
                AkButton(
                  variant: AkButtonVariant.ghost,
                  size: AkControlSize.sm,
                  onPressed: () => setState(() => _from.text = speaker),
                  label: speaker,
                ),
            ],
          ),
          const SizedBox(height: AkSpacing.s3),
          AkInput(
            controller: _to,
            labelText: '新说话人',
            hintText: '替换为',
            autofocus: true,
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: AkSpacing.s3),
          Text(
            affected == 0
                ? '当前范围内没有该说话人的对白'
                : '将替换 $affected 句对白（${_scope == ScriptReplaceScope.project ? '整部作品' : '当前幕'}）',
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.sm,
              color: affected == 0 ? c.fgMuted : c.fg,
            ),
          ),
        ],
      ),
      actions: [
        AkButton(
          size: AkControlSize.sm,
          label: '取消',
          onPressed: () => Navigator.of(context).pop(),
        ),
        AkButton(
          variant: AkButtonVariant.primary,
          size: AkControlSize.sm,
          label: '替换',
          onPressed: to.isEmpty || affected == 0
              ? null
              : () => Navigator.of(context).pop<_SpeakerReplacement>((
                  from: _from.text.trim(),
                  to: to,
                  scope: _scope,
                )),
        ),
      ],
    );
  }
}

extension _StoryEditorAgentUi on _StoryEditorPageState {
  EditorAgentBridge _createAgentBridgeForProject(
    String projectId,
    EditorAgentSessionManager manager,
  ) {
    return EditorAgentBridge(
      storage: widget.storage,
      store: widget.store,
      aiSettingsRepository: widget.aiSettingsRepository,
      chatModelAdapter: widget.chatModelAdapter,
      imageGenService: widget.imageGenService,
      agentSessionStore: widget.agentSessionStore,
      previewService: widget.previewService,
      loreProvider: widget.loreProvider,
      previewResources: _resources,
      materialIndexProvider: () => _resources.materialIndex,
      catalogProvider: () => _mediaCatalog,
      onProjectMerged: (merged) => _onAgentProjectMerged(projectId, merged),
      onProjectSavedAsNew: _onAgentProjectSavedAsNew,
      onLivePatchApplied:
          (
            next, {
            required turnId,
            required summary,
            required affectedBeatRefs,
          }) => _onAgentLivePatchApplied(
            projectId,
            next,
            turnId: turnId,
            summary: summary,
            affectedBeatRefs: affectedBeatRefs,
          ),
      onBeforePatchApply: () {
        if (_project?.id == projectId) _commitPendingEdits();
      },
      onUndoTurnRequested: (turnId) {
        if (_project?.id == projectId) _undoAgentTurn(turnId);
      },
      onSnapshotRestored: (restored) =>
          _onAgentSnapshotRestored(projectId, restored),
      onLocateBeatRefs: (refs) {
        if (_project?.id == projectId) _locateBeatRefs(refs);
      },
      onTurnFinished: _flush,
      activeContextProvider: () => _project?.id == projectId
          ? _buildAgentActiveContext()
          : const EditorActiveContext(),
      onPlayWorkingCopy: _onAgentPlayWorkingCopy,
      onCompareBeforeAfter: _onAgentCompareBeforeAfter,
      onLocateIssue: _onAgentLocateIssue,
      onNotice: (message, {isError = false}) {
        if (mounted && widget.active && _project?.id == projectId) {
          _message(message);
        }
      },
      canStartNewRun: () => manager.canStartRun(projectId),
      startRunBlockedReason: () => manager.startRunBlockedReason(projectId),
      onRunStarting: () => _materializeTransientProject(projectId),
      onTakeOverFromMcp: () =>
          widget.mcpHostController?.stopAndTakeOverProject(projectId),
      onOpenAiSettings: widget.onOpenAiSettings,
    );
  }

  void _onMcpHostChanged() {
    if (!mounted) return;
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
      return;
    }
    setState(() {});
  }

  Widget _buildMcpToolbarChip(
    EditorMcpHostController controller,
    EditorProject current,
  ) {
    final config = controller.config;
    return McpEditorToolbarChip(
      isAuthorized: config.isProjectAuthorized(current.id),
      hasActiveSession: controller.hasActiveWritableSessionForProject(
        current.id,
      ),
      serviceEnabled: config.enabled,
      onPressed: () => unawaited(
        showMcpProjectAuthDialog(
          context: context,
          projectId: current.id,
          projectTitle: current.title,
          config: controller.config,
          runtimeState: controller.runtimeState,
          activeSessions: controller.activeSessionsForProject(current.id),
          onAuthorizeProject: (projectId) => unawaited(
            controller.authorizeProject(projectId, title: current.title),
          ),
          onRevokeProject: (projectId) =>
              unawaited(controller.revokeProject(projectId)),
          onStopAndTakeOverSession: controller.stopAndTakeOverSession,
          onOpenMcpSettings: widget.onOpenMcpSettings,
        ),
      ),
    );
  }

  Widget? _buildMcpCollaborationBanner() {
    final controller = widget.mcpHostController;
    final current = _project;
    if (!widget.store.isDesktop || controller == null || current == null) {
      return null;
    }
    final editing = controller
        .activeSessionsForProject(current.id)
        .where((session) => session.isEditing)
        .toList(growable: false);
    if (editing.isEmpty) return null;
    final active = editing.first;
    return McpActiveCollaborationBanner(
      clientName: active.clientName,
      writeCount: active.writeCount,
      canWrite: active.canWrite,
      editReason: active.editReason,
      onStopAndTakeOver: () => controller.stopAndTakeOverProject(current.id),
    );
  }

  void _onMcpLivePatchApplied(
    String projectId,
    EditorProject next, {
    required String summary,
    required List<String> affectedBeatRefs,
    required bool isUndo,
  }) {
    if (!mounted || projectId != next.id || _isProjectMutating(next.id)) return;
    _transientIds.remove(next.id);
    _drafts[next.id] = next;
    final isCurrent = _project?.id == next.id;
    if (!isCurrent) {
      if (_project == null) setState(() {});
      return;
    }
    _undo.add(
      _UndoEntry(
        _selection,
        source: _UndoSource.mcp,
        summary: isUndo ? '撤回外部 MCP 修改' : summary,
      ),
    );
    if (_undo.length > 60) _undo.removeAt(0);
    _redo.clear();
    _aiHighlightedBeatRefs
      ..clear()
      ..addAll(affectedBeatRefs);
    setState(() {
      _restoreClampedProject(next);
      _scriptState.syncProject(next);
      _validationCache = const [];
      _validationByAddress = const {};
    });
    _queueSave(next, updatePosition: true);
    _scheduleValidation(next);
    final bridge = _agentSessionManager.bridgeFor(projectId);
    if (bridge != null && !bridge.isSameProjectSnapshot(next)) {
      bridge.syncManualProject(next);
    }
    if (widget.active &&
        !_isEditingTextField() &&
        affectedBeatRefs.isNotEmpty) {
      final location = _refsForProject(
        projectId,
      )?.beatLocation(affectedBeatRefs.first);
      if (location != null) {
        _navigateTo(location.scene, location.beat, commandIndex: -1);
      }
    }
  }

  void _onMcpBackgroundProjectSaved(EditorProject saved) {
    if (!mounted || _project?.id == saved.id || _isProjectMutating(saved.id)) {
      return;
    }
    setState(() => _drafts[saved.id] = saved);
  }

  Future<Map<String, Object?>> _onMcpFocusTarget(
    String projectId, {
    String? sceneRef,
    String? beatRef,
    String? commandRef,
  }) async {
    if (!mounted || _project?.id != projectId) {
      return {
        'ok': true,
        'focused': false,
        'projectId': projectId,
        'note': '目标作品当前未在剧情编辑器打开',
      };
    }
    final refs = _refsForProject(projectId);
    if (refs == null) {
      return {
        'ok': true,
        'focused': false,
        'projectId': projectId,
        'note': '作品引用表尚未就绪',
      };
    }
    ({int scene, int beat})? target;
    var commandIndex = -1;
    if (commandRef != null && commandRef.isNotEmpty) {
      final cmdLoc = refs.commandLocation(commandRef);
      if (cmdLoc != null) {
        target = (scene: cmdLoc.scene, beat: cmdLoc.beat);
        commandIndex = cmdLoc.command;
      }
    }
    if (target == null && beatRef != null && beatRef.isNotEmpty) {
      target = refs.beatLocation(beatRef);
    }
    if (target == null && sceneRef != null && sceneRef.isNotEmpty) {
      final sceneIndex = refs.sceneIndex(sceneRef);
      if (sceneIndex != null) {
        target = (scene: sceneIndex, beat: 0);
      }
    }
    if (target == null) {
      return {
        'ok': false,
        'focused': false,
        'code': 'INVALID_ARGUMENT',
        'message': '无法解析指定的定位引用',
      };
    }
    _navigateTo(target.scene, target.beat, commandIndex: commandIndex);
    return {
      'ok': true,
      'focused': true,
      'projectId': projectId,
      'sceneIndex': target.scene,
      'beatIndex': target.beat,
      'commandIndex': commandIndex,
      'sceneRef': ?sceneRef,
      'beatRef': ?beatRef,
      'commandRef': ?commandRef,
    };
  }

  EditorRefTable? _refsForProject(String projectId) =>
      _agentSessionManager.bridgeFor(projectId)?.workspace?.refs ??
      widget.mcpHostController?.refsForProject(projectId);

  /// 临时作品（如示例工程）在启动后台助手前转正落盘，防止离开列表时被丢弃。
  void _materializeTransientProject(String projectId) {
    if (!_transientIds.contains(projectId)) return;
    final target = _project?.id == projectId ? _project : _drafts[projectId];
    if (target == null) return;
    _transientIds.remove(projectId);
    _queueSave(target, updatePosition: _project?.id == projectId);
  }

  EditorAgentBridge _ensureAgentBridge() {
    final current = _project;
    if (current == null) {
      throw StateError('当前未打开作品，无法获取剧情助手会话');
    }
    return _agentSessionManager.bridgeFor(current.id) ??
        _agentSessionManager.acquire(current);
  }

  void _onAgentSessionManagerChanged() {
    _publishAgentHostTasks();
    if (!mounted) return;
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
      return;
    }
    setState(() {});
  }

  void _attachAgentHostHandlers() {
    widget.agentHostHandle?.attachHandlers(
      owner: this,
      onOpenProject: _openProjectFromBackgroundBar,
      onStopProject: _stopProjectFromBackgroundBar,
      onDismissNotice: _agentSessionManager.dismissNotice,
      onStopAll: _agentSessionManager.stopAndDisposeAll,
    );
  }

  void _publishAgentHostTasks() {
    final handle = widget.agentHostHandle;
    if (handle == null) return;
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        widget.agentHostHandle?.publishTasks(
          _agentSessionManager.activeTasks(excludeVisible: true),
          hasRunning: _agentSessionManager.hasActiveTasks,
        );
      });
      return;
    }
    handle.publishTasks(
      _agentSessionManager.activeTasks(excludeVisible: true),
      hasRunning: _agentSessionManager.hasActiveTasks,
    );
  }

  void _openProjectFromBackgroundBar(String projectId) {
    final target = _project?.id == projectId ? _project : _drafts[projectId];
    if (target == null || target.deletedAt != null) {
      _agentSessionManager.dismissNotice(projectId);
      _publishAgentHostTasks();
      return;
    }
    _open(target, openAgentPanel: true);
  }

  Future<void> _stopProjectFromBackgroundBar(String projectId) async {
    if (projectId == _project?.id) {
      _agentSessionManager.bridgeFor(projectId)?.stop();
    } else {
      await _agentSessionManager.stopAndDispose(projectId);
    }
    _publishAgentHostTasks();
  }

  void _onAgentBackgroundEvent(AgentBackgroundTaskInfo info) {
    if (!mounted || !widget.active) return;
    final title = info.projectTitle.isEmpty ? '未命名作品' : info.projectTitle;
    final (message, tone) = switch (info.state) {
      AgentBackgroundTaskState.awaitingConfirm => (
        '《$title》剧情助手等待确认',
        AkToastTone.warning,
      ),
      AgentBackgroundTaskState.completed => (
        '《$title》剧情助手已完成',
        AkToastTone.success,
      ),
      AgentBackgroundTaskState.failed => (
        '《$title》剧情助手运行失败',
        AkToastTone.danger,
      ),
      AgentBackgroundTaskState.running => (
        '《$title》剧情助手运行中',
        AkToastTone.info,
      ),
    };
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.active) return;
      AkToast.show(
        context,
        message,
        tone: tone,
        actionLabel: '前往查看',
        onAction: () => _openProjectFromBackgroundBar(info.projectId),
      );
    });
  }

  Widget? _buildEmbeddedAgentBackgroundBar() {
    if (widget.agentHostHandle != null) return null;
    final tasks = _agentSessionManager.activeTasks(excludeVisible: true);
    if (tasks.isEmpty) return null;
    return AgentBackgroundStatusBar(
      items: agentBackgroundBarItems(tasks),
      onReturnToProject: _openProjectFromBackgroundBar,
      onStopProject: (id) => unawaited(_stopProjectFromBackgroundBar(id)),
      onDismissItem: _agentSessionManager.dismissNotice,
    );
  }

  void _toggleAgentPanel() {
    _commitPendingEdits();
    if (_agentPanelOpen) {
      _closeAgentPanel();
      return;
    }
    if (_project != null) {
      _agentSessionManager.acquire(_project!, clearNoticeOnAcquire: true);
    }
    final W = _lastLayoutWidth;
    final desktopFocus = W >= 1040 && W < 1440;
    if (desktopFocus) {
      _structureCollapsedBeforeAgent = _structureCollapsed;
      _structureCollapsed = true;
      _rightDockAgent = true;
      _structureDrawerOpen = false;
    }
    setState(() => _agentPanelOpen = true);
    _agentSessionManager.syncVisibility();
    _publishAgentHostTasks();
  }

  void _closeAgentPanel() {
    if (!_agentPanelOpen) return;
    final W = _lastLayoutWidth;
    final desktopFocus = W >= 1040 && W < 1440;
    setState(() {
      _agentPanelOpen = false;
      if (desktopFocus && _structureCollapsedBeforeAgent != null) {
        _structureCollapsed = _structureCollapsedBeforeAgent!;
        _structureCollapsedBeforeAgent = null;
      }
    });
    _agentSessionManager.syncVisibility();
    _publishAgentHostTasks();
  }

  void _toggleStructureTree() {
    final W = _lastLayoutWidth;
    if (W >= 1040 && W < 1440 && _agentPanelOpen) {
      setState(() => _structureDrawerOpen = !_structureDrawerOpen);
      return;
    }
    setState(() => _structureCollapsed = !_structureCollapsed);
  }

  bool _isEditingTextField() {
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null) return false;
    var found = false;
    focus.context?.visitAncestorElements((element) {
      final widget = element.widget;
      if (widget is EditableText ||
          widget is TextField ||
          widget is TextFormField) {
        found = true;
        return false;
      }
      return true;
    });
    return found;
  }

  void _restoreClampedProject(EditorProject next) {
    final sceneIndex = next.scenes.isEmpty
        ? 0
        : _scene.clamp(0, next.scenes.length - 1);
    final beats = next.scenes.isEmpty
        ? const <StoryBeat>[]
        : next.scenes[sceneIndex].beats;
    final beatIndex = beats.isEmpty ? 0 : _beat.clamp(0, beats.length - 1);
    final commands = beats.isEmpty
        ? const <EditCommand>[]
        : beats[beatIndex].commands;
    final commandIndex = _command < 0 || commands.isEmpty
        ? -1
        : _command.clamp(0, commands.length - 1);
    _restore((next, sceneIndex, beatIndex, commandIndex));
  }

  void _onAgentLivePatchApplied(
    String projectId,
    EditorProject next, {
    required String turnId,
    required String summary,
    required List<String> affectedBeatRefs,
  }) {
    if (!mounted || projectId != next.id || _isProjectMutating(next.id)) return;
    // 无论当前是否正展示该作品，后台补丁都要更新草稿并安全落盘。
    _transientIds.remove(next.id);
    _drafts[next.id] = next;
    final isCurrent = _project?.id == next.id;
    _queueSave(next, updatePosition: isCurrent);
    if (!isCurrent) {
      if (_project == null) setState(() {});
      return;
    }
    _undo.add(
      _UndoEntry(
        _selection,
        source: _UndoSource.builtinAgent,
        summary: summary,
        turnId: turnId,
      ),
    );
    if (_undo.length > 60) _undo.removeAt(0);
    _redo.clear();
    _aiHighlightedBeatRefs
      ..clear()
      ..addAll(affectedBeatRefs);
    setState(() {
      _restoreClampedProject(next);
      _scriptState.syncProject(next);
      _validationCache = const [];
      _validationByAddress = const {};
    });
    _scheduleValidation(next);
    if (widget.active &&
        _agentFollowEnabled &&
        !_isEditingTextField() &&
        affectedBeatRefs.isNotEmpty) {
      final location = _agentSessionManager
          .bridgeFor(projectId)
          ?.workspace
          ?.refs
          .beatLocation(affectedBeatRefs.first);
      if (location != null) {
        _navigateTo(location.scene, location.beat, commandIndex: -1);
      }
    }
  }

  void _onAgentSnapshotRestored(String projectId, EditorProject restored) {
    if (!mounted ||
        projectId != restored.id ||
        _isProjectMutating(restored.id)) {
      return;
    }
    _transientIds.remove(restored.id);
    _drafts[restored.id] = restored;
    final isCurrent = _project?.id == restored.id;
    _queueSave(restored, updatePosition: isCurrent);
    if (!isCurrent) {
      if (_project == null) setState(() {});
      return;
    }
    _undo.add(
      _UndoEntry(
        _selection,
        source: _UndoSource.builtinAgent,
        summary: '恢复到会话开始前',
      ),
    );
    if (_undo.length > 60) _undo.removeAt(0);
    _redo.clear();
    _aiHighlightedBeatRefs.clear();
    setState(() {
      _restoreClampedProject(restored);
      _scriptState.syncProject(restored);
      _validationCache = const [];
      _validationByAddress = const {};
      _status = '已恢复快照';
    });
    _agentSessionManager.bridgeFor(projectId)?.syncManualProject(restored);
    _scheduleValidation(restored);
  }

  void _undoAgentTurn(String turnId) {
    if (_isProjectMutating(_project?.id)) return;
    final bridge = _agentBridge;
    if (bridge?.isRunning ?? false) {
      bridge!.stop();
      _message('已暂停助手并撤回上一步');
    }
    _multiFormKey.currentState?.save();
    var current = _selection;
    var count = 0;
    while (_undo.isNotEmpty && _undo.last.turnId == turnId) {
      final entry = _undo.removeLast();
      _redo.add(
        _UndoEntry(
          current,
          source: entry.source,
          summary: entry.summary,
          turnId: entry.turnId,
        ),
      );
      current = entry.selection;
      count++;
    }
    if (count == 0) {
      _message('当前没有可撤回的本轮 AI 修改');
      return;
    }
    _aiHighlightedBeatRefs.clear();
    _agentBridge?.clearHighlights();
    _scriptState.clearUndoHint();
    setState(() => _restore(current));
    _agentBridge?.syncManualProject(project);
    widget.mcpHostController?.syncManualProject(project);
    _queueSave(project);
    _scheduleValidation(project);
    _message('已撤回本轮修改（$count 步）');
  }

  bool _isAiHighlightedBeat() {
    if (_aiHighlightedBeatRefs.isEmpty || _project == null) return false;
    final ref = _refsForProject(_project!.id)?.beatRefAt(_scene, _beat);
    return ref != null && _aiHighlightedBeatRefs.contains(ref);
  }

  void _locateBeatRefs(List<String> beatRefs) {
    if (!mounted || _project == null) return;
    final refs = _refsForProject(_project!.id);
    if (refs == null) return;
    ({int scene, int beat})? location;
    int commandIndex = -1;
    final resolvedBeats = <String>[];
    for (final ref in beatRefs) {
      final beatLoc = refs.beatLocation(ref);
      if (beatLoc != null) {
        location ??= beatLoc;
        final beatRef = refs.beatRefAt(beatLoc.scene, beatLoc.beat);
        if (beatRef != null && !resolvedBeats.contains(beatRef)) {
          resolvedBeats.add(beatRef);
        }
        continue;
      }
      final cmdLoc = refs.commandLocation(ref);
      if (cmdLoc != null) {
        if (location == null) {
          location = (scene: cmdLoc.scene, beat: cmdLoc.beat);
          commandIndex = cmdLoc.command;
        }
        final beatRef = refs.beatRefAt(cmdLoc.scene, cmdLoc.beat);
        if (beatRef != null && !resolvedBeats.contains(beatRef)) {
          resolvedBeats.add(beatRef);
        }
      }
    }
    if (location == null) {
      _message('当前没有可定位的修改');
      return;
    }
    setState(() {
      _aiHighlightedBeatRefs
        ..clear()
        ..addAll(resolvedBeats);
    });
    _navigateTo(location.scene, location.beat, commandIndex: commandIndex);
  }

  Future<bool> _startNewAgentConversation() async {
    final bridge = _ensureAgentBridge();
    if (!bridge.canManageConversations) return false;
    if (bridge.activeConversationId == null &&
        bridge.messageViews.isEmpty &&
        bridge.draftAttachments.isEmpty) {
      return true;
    }
    await bridge.startNewConversation();
    if (!mounted) return true;
    setState(() => _aiHighlightedBeatRefs.clear());
    return true;
  }

  Future<bool> _switchAgentConversation(String conversationId) async {
    final bridge = _ensureAgentBridge();
    if (!bridge.canManageConversations) return false;
    if (conversationId == bridge.activeConversationId) return true;
    final ok = await bridge.switchConversation(conversationId);
    if (ok && mounted) {
      setState(() => _aiHighlightedBeatRefs.clear());
    }
    return ok;
  }

  Future<void> _openAgentConversationHistory() async {
    final bridge = _ensureAgentBridge();
    if (!bridge.canManageConversations) return;
    final notifier = ValueNotifier<AgentConversationHistoryViewState>(
      bridge.conversationHistoryState,
    );
    void sync() => notifier.value = bridge.conversationHistoryState;
    bridge.addListener(sync);
    try {
      await showAgentConversationHistoryDialog(
        context: context,
        stateListenable: notifier,
        onStartNew: _startNewAgentConversation,
        onSelect: _switchAgentConversation,
        onRename: (id, newTitle) async {
          await bridge.renameConversation(id, newTitle);
        },
        onDelete: (id) async {
          final wasActive = bridge.activeConversationId == id;
          await bridge.deleteConversation(id);
          if (wasActive && mounted) {
            setState(() => _aiHighlightedBeatRefs.clear());
          }
        },
        onClearAll: () async {
          await bridge.clearAllConversations();
          if (mounted) setState(() => _aiHighlightedBeatRefs.clear());
        },
      );
    } finally {
      bridge.removeListener(sync);
      notifier.dispose();
    }
  }
  EditorActiveContext _buildAgentActiveContext() {
    final refs = _agentBridge?.workspace?.refs;
    final current = _project;
    if (refs == null || current == null) return const EditorActiveContext();
    final sceneIndex = _scene < current.scenes.length ? _scene : 0;
    if (current.scenes.isEmpty) return const EditorActiveContext();
    final beats = current.scenes[sceneIndex].beats;
    final beatIndex = beats.isEmpty ? 0 : _beat.clamp(0, beats.length - 1);
    final commands = beats.isEmpty
        ? const <EditCommand>[]
        : beats[beatIndex].commands;
    final commandRefs = <String>[];
    for (final index in _selectedCommands) {
      if (index < 0 || index >= commands.length) continue;
      final ref = refs.commandRefAt(sceneIndex, beatIndex, index);
      if (ref != null) commandRefs.add(ref);
    }
    return EditorActiveContext(
      sceneRef: refs.sceneRefAt(sceneIndex),
      beatRef: beats.isEmpty ? null : refs.beatRefAt(sceneIndex, beatIndex),
      commandRefs: commandRefs,
      playheadTimeMs: null,
    );
  }

  void _onAgentProjectMerged(String projectId, EditorProject merged) {
    if (!mounted || projectId != merged.id || _isProjectMutating(merged.id)) {
      return;
    }
    if (_pending?.id == merged.id) {
      _saveTimer?.cancel();
      _pending = null;
    }
    if (_pendingPosition?.$1 == merged.id) {
      _pendingPosition = null;
    }
    _saveGenerations[merged.id] = (_saveGenerations[merged.id] ?? 0) + 1;
    _unsavedProjects.remove(merged.id);
    if (_failedSave?.id == merged.id) {
      _failedSave = null;
    }
    setState(() {
      _drafts[merged.id] = merged;
      if (_project?.id == merged.id) {
        final sceneIndex = merged.scenes.isEmpty
            ? 0
            : _scene.clamp(0, merged.scenes.length - 1);
        final beats = merged.scenes.isEmpty
            ? const <StoryBeat>[]
            : merged.scenes[sceneIndex].beats;
        final beatIndex = beats.isEmpty ? 0 : _beat.clamp(0, beats.length - 1);
        final commands = beats.isEmpty
            ? const <EditCommand>[]
            : beats[beatIndex].commands;
        final commandIndex = _command < 0 || commands.isEmpty
            ? -1
            : _command.clamp(0, commands.length - 1);
        _restore((merged, sceneIndex, beatIndex, commandIndex));
        _scriptState.syncProject(merged);
        _validationCache = const [];
        _validationByAddress = const {};
        _status = '已合并';
      }
    });
    if (_project?.id == merged.id) _scheduleValidation(merged);
  }

  void _onAgentProjectSavedAsNew(EditorProject saved) {
    if (!mounted) return;
    _open(saved);
  }

  Future<void> _onAgentPlayWorkingCopy(EditorProject workingCopy) async {
    final callback = widget.onPlayProject;
    if (callback != null) {
      await callback(workingCopy);
      return;
    }
    if (mounted) _message('当前环境未接入播放器，已保留当前作品改动');
  }

  void _onAgentCompareBeforeAfter(
    EditorProject original,
    EditorProject workingCopy,
  ) {
    if (!mounted) return;
    final originalCommands = [
      for (final scene in original.scenes)
        for (final beat in scene.beats) ...beat.commands,
    ].length;
    final workingCommands = [
      for (final scene in workingCopy.scenes)
        for (final beat in scene.beats) ...beat.commands,
    ].length;
    unawaited(
      showAkDialog<void>(
        context: context,
        builder: (dialog) => AkDialog(
          title: '前后对比',
          size: AkDialogSize.md,
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '原作品：${original.title}（${original.scenes.length} 幕，$originalCommands 条指令）',
                ),
                const SizedBox(height: AkSpacing.s2),
                Text(
                  '当前作品：${workingCopy.title}（${workingCopy.scenes.length} 幕，$workingCommands 条指令）',
                ),
                const SizedBox(height: AkSpacing.s3),
                const AkNotice(
                  text: '修改已实时写入当前作品，可通过左上角撤回或「恢复到会话开始前」回退。',
                  tone: AkNoticeTone.info,
                ),
              ],
            ),
          ),
          actions: [
            AkButton(
              size: AkControlSize.sm,
              label: '关闭',
              onPressed: () => Navigator.of(dialog).pop(),
            ),
          ],
        ),
      ),
    );
  }

  void _onAgentLocateIssue(List<String> issues) {
    if (!mounted) return;
    if (issues.isEmpty) {
      _message('当前没有需要定位的问题');
      return;
    }
    _message('待处理问题：${issues.first}');
  }

  String _undoTooltip() {
    if (_undo.isEmpty) return '撤销';
    final entry = _undo.last;
    final summary = entry.summary;
    if (entry.source == _UndoSource.builtinAgent &&
        summary != null &&
        summary.isNotEmpty) {
      return '撤回：AI 修改「$summary」';
    }
    if (entry.source == _UndoSource.mcp &&
        summary != null &&
        summary.isNotEmpty) {
      return '撤回：外部 MCP 修改「$summary」';
    }
    return '撤销';
  }

  String _redoTooltip() {
    if (_redo.isEmpty) return '重做';
    final entry = _redo.last;
    final summary = entry.summary;
    if (entry.source == _UndoSource.builtinAgent &&
        summary != null &&
        summary.isNotEmpty) {
      return '重做：AI 修改「$summary」';
    }
    if (entry.source == _UndoSource.mcp &&
        summary != null &&
        summary.isNotEmpty) {
      return '重做：外部 MCP 修改「$summary」';
    }
    return '重做';
  }

  Future<void> _openExternalAgentLink(String label, String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      _message('已忽略不支持的链接');
      return;
    }
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && mounted) _message('无法打开外部链接');
    } catch (_) {
      if (mounted) _message('无法打开外部链接');
    }
  }

  Widget _agentStatusDot(AgentPanelHeaderStatus status) {
    final c = AkControlTheme.colorsOf(context);
    final (color, detail) = switch (status) {
      AgentPanelHeaderStatus.running => (c.accent, '助手运行中'),
      AgentPanelHeaderStatus.awaitingConfirm => (c.warning, '等待确认'),
      AgentPanelHeaderStatus.error => (c.danger, '出现错误'),
      AgentPanelHeaderStatus.idle => (c.fgMuted, '空闲'),
    };
    return Tooltip(
      message: detail,
      child: AkPulseDot(
        key: const Key('editor-agent-status-dot'),
        color: color,
        size: 8,
        active: status == AgentPanelHeaderStatus.running,
      ),
    );
  }

  Widget _agentRightDock() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 36,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
            child: Row(
              children: [
                Expanded(
                  child: AkButton(
                    key: const Key('editor-right-dock-inspector'),
                    size: AkControlSize.xs,
                    variant: _rightDockAgent
                        ? AkButtonVariant.ghost
                        : AkButtonVariant.primary,
                    selected: !_rightDockAgent,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    icon: Icons.tune,
                    label: '属性',
                    onPressed: () {
                      _commitPendingEdits();
                      setState(() => _rightDockAgent = false);
                    },
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: AkButton(
                    key: const Key('editor-right-dock-agent'),
                    size: AkControlSize.xs,
                    variant: _rightDockAgent
                        ? AkButtonVariant.primary
                        : AkButtonVariant.ghost,
                    selected: _rightDockAgent,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    icon: Icons.smart_toy_outlined,
                    label: '剧情助手',
                    onPressed: () => setState(() => _rightDockAgent = true),
                  ),
                ),
              ],
            ),
          ),
        ),
        const AkDivider(),
        Expanded(
          child: _rightDockAgent
              ? _agentPanelPane()
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [_buildInspectorWidget()],
                ),
        ),
      ],
    );
  }

  Future<void> _openQuickAiSetupFromEditor(EditorAgentBridge bridge) async {
    final repo = widget.aiSettingsRepository;
    if (repo == null) {
      widget.onOpenAiSettings?.call();
      return;
    }
    final adapter =
        widget.chatModelAdapter ?? const DartanticChatModelAdapter();
    final configured = await showAkDialog<bool>(
      context: context,
      builder: (context) => QuickAiSetupSheet(
        providerIdFactory: (preset) {
          if (repo.current.chat.providerById(preset.id) == null) {
            return preset.id;
          }
          return 'provider_${DateTime.now().microsecondsSinceEpoch}';
        },
        onFetchModels: (provider, {apiKey}) async {
          final key = apiKey?.trim() ?? '';
          final validation =
              AiEndpointValidator.normalizeChatBaseUrlForProtocol(
                provider.baseUrl.trim(),
                protocol: provider.protocol,
                allowLanHttp: provider.allowLanHttp,
                compat: provider.compat,
              );
          if (!validation.isValid) return null;
          final normalized = provider.copyWith(baseUrl: validation.baseUrl);
          final discovery = await adapter.discoverModels(
            config: AiChatConfig(
              enabled: true,
              activeProviderId: normalized.id,
              providers: [normalized],
            ),
            apiKey: key,
          );
          if (discovery.listUnavailable || discovery.candidates.isEmpty) {
            return null;
          }
          return discovery.modelInfos.isNotEmpty
              ? discovery.modelInfos
              : [
                  for (final id in discovery.candidates)
                    DiscoveredModelInfo(id: id),
                ];
        },
        onTestAndSave: (provider, {required apiKey}) async {
          final key = apiKey.trim();
          final validation =
              AiEndpointValidator.normalizeChatBaseUrlForProtocol(
                provider.baseUrl.trim(),
                protocol: provider.protocol,
                allowLanHttp: provider.allowLanHttp,
                compat: provider.compat,
              );
          if (!validation.isValid) {
            return sanitizeAiText(
              validation.error ?? '服务地址无效',
              key,
              protocol: provider.protocol,
            );
          }
          final normalized = provider.copyWith(baseUrl: validation.baseUrl);
          final modelId = normalized.activeModelId.trim();
          if (modelId.isEmpty) return '请先选择模型。';
          final probe = await adapter.probeCapabilities(
            config: AiChatConfig(
              enabled: true,
              activeProviderId: normalized.id,
              providers: [normalized],
            ),
            apiKey: key,
            modelId: modelId,
          );
          if (!probe.authOk) {
            return sanitizeAiText(
              probe.errorSummary ?? '连接测试未通过，请检查 API Key 是否有效或有余额。',
              key,
              protocol: normalized.protocol,
            );
          }
          final updated = normalized.copyWith(
            capabilityCache: probe.toCapabilityCache(
              protocol: normalized.protocol,
            ),
            lastLatencyMs: probe.latencyMs,
          );
          await repo.saveChatProvider(
            updated,
            newApiKey: key,
            setActive: true,
            autoEnableChat: true,
          );
          await bridge.refreshAiSettings();
          return null;
        },
        onOpenProSetup: widget.onOpenAiSettings,
        onOpenExternalLink: (uri) =>
            _openExternalAgentLink('教程', uri.toString()),
      ),
    );
    if (configured == true && mounted) {
      _message('已启用对话模型，可以开始与剧情助手对话。');
    }
  }

  Widget _buildUnconfiguredAgentCard(
    AkSemantic c,
    EditorAgentBridge bridge,
  ) {
    final canQuickSetup = widget.aiSettingsRepository != null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AkSpacing.s2,
        AkSpacing.s2,
        AkSpacing.s2,
        0,
      ),
      child: Container(
        key: const Key('editor-agent-unconfigured-card'),
        padding: const EdgeInsets.all(AkSpacing.s3),
        decoration: BoxDecoration(
          color: c.bgSurface2,
          border: Border(
            top: BorderSide(color: c.borderSubtle),
            right: BorderSide(color: c.borderSubtle),
            bottom: BorderSide(color: c.borderSubtle),
            left: BorderSide(color: c.accent, width: AkSpacing.barW),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '尚未配置对话模型',
              style: TextStyle(
                color: c.fg,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '填入 DeepSeek、Kimi 或智谱 API Key 即可开启剧情助手。',
              style: TextStyle(
                color: c.fgSecondary,
                fontSize: 12,
                height: 1.45,
              ),
            ),
            const SizedBox(height: AkSpacing.s2),
            Wrap(
              spacing: AkSpacing.s2,
              runSpacing: AkSpacing.s1,
              children: [
                if (canQuickSetup)
                  AkButton(
                    key: const Key('editor-agent-quick-setup'),
                    label: '立即配置',
                    icon: Icons.bolt_outlined,
                    variant: AkButtonVariant.primary,
                    size: AkControlSize.sm,
                    onPressed: () =>
                        unawaited(_openQuickAiSetupFromEditor(bridge)),
                  ),
                AkButton(
                  key: const Key('editor-agent-open-tutorial'),
                  label: '看教程（B 站）',
                  icon: Icons.play_circle_outline,
                  variant: AkButtonVariant.outline,
                  size: AkControlSize.sm,
                  onPressed: () => unawaited(
                    _openExternalAgentLink(
                      'DeepSeek 教程',
                      kDeepSeekTutorialUrl,
                    ),
                  ),
                ),
                if (widget.onOpenAiSettings != null)
                  AkButton(
                    key: const Key('editor-agent-open-pro-settings'),
                    label: '专业配置',
                    icon: Icons.tune,
                    variant: AkButtonVariant.ghost,
                    size: AkControlSize.sm,
                    onPressed: widget.onOpenAiSettings,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _agentPanelPane() {
    final current = _project;
    if (current == null) return const SizedBox.shrink();
    final bridge = _agentSessionManager.bridgeFor(current.id);
    if (bridge == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _project?.id == current.id) {
          _agentSessionManager.acquire(current);
        }
      });
      return const AkEmpty(
        icon: Icons.smart_toy_outlined,
        title: '正在准备剧情助手',
        message: '剧情助手正在绑定当前作品上下文，修改会实时写入并支持撤回。',
      );
    }
    final c = AkControlTheme.colorsOf(context);
    final panel = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 40,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AkSpacing.s2),
            child: Row(
              children: [
                _agentStatusDot(bridge.headerStatus),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    bridge.activeConversationTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.sm,
                      fontWeight: FontWeight.w700,
                      color: c.fg,
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                AkIconButton(
                  key: const Key('editor-agent-history'),
                  tooltip: '历史对话',
                  size: AkControlSize.xs,
                  onPressed: bridge.canManageConversations
                      ? () => unawaited(_openAgentConversationHistory())
                      : null,
                  icon: Icons.history,
                ),
                const SizedBox(width: 2),
                AkIconButton(
                  key: const Key('editor-agent-new'),
                  tooltip: '新对话',
                  size: AkControlSize.xs,
                  onPressed: bridge.canManageConversations
                      ? () => unawaited(_startNewAgentConversation())
                      : null,
                  icon: Icons.add_comment_outlined,
                ),
                const SizedBox(width: 2),
                AkIconButton(
                  key: const Key('editor-agent-close'),
                  tooltip: '关闭剧情助手',
                  size: AkControlSize.xs,
                  onPressed: _closeAgentPanel,
                  icon: Icons.close,
                ),
              ],
            ),
          ),
        ),
        const AkDivider(),
        if (!bridge.isChatConfigured) _buildUnconfiguredAgentCard(c, bridge),
        if (bridge.lastActionMessage != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AkSpacing.s2,
              AkSpacing.s2,
              AkSpacing.s2,
              0,
            ),
            child: AkNotice(
              key: const Key('editor-agent-action-notice'),
              tone: bridge.lastActionIsError
                  ? AkNoticeTone.danger
                  : AkNoticeTone.success,
              text: bridge.lastActionMessage!,
              trailing: AkIconButton(
                tooltip: '关闭提示',
                size: AkControlSize.xs,
                onPressed: bridge.clearLastActionMessage,
                icon: Icons.close,
              ),
            ),
          ),
        Expanded(
          child: !bridge.isReady
              ? const AkEmpty(
                  icon: Icons.smart_toy_outlined,
                  title: '正在准备剧情助手',
                  message: '剧情助手正在绑定当前作品上下文，修改会实时写入并支持撤回。',
                )
              : AgentChatPanel(
                  key: const Key('editor-agent-chat-panel'),
                  workingCopyName: bridge.workingCopyName,
                  writableScopeLabel: bridge.writableScopeLabel,
                  activeContext: bridge.activeContext,
                  isRunning: bridge.isRunning,
                  isWorking: bridge.isWorking,
                  statusLabel: bridge.statusLabel,
                  onLinkTap: _openExternalAgentLink,
                  messages: bridge.messageViews,
                  proposalActions: bridge.proposalActions,
                  deliverySummary: bridge.deliverySummary,
                  turnSummary: bridge.turnSummary,
                  draftAttachments: bridge.draftAttachments,
                  onAddAttachment: () => unawaited(bridge.addAttachments()),
                  onRemoveAttachment: bridge.removeAttachment,
                  onUpdateAttachmentUsages: bridge.updateAttachmentUsages,
                  attachmentUsageActions: bridge.attachmentUsageActions,
                  onLocateChanges: bridge.locateChanges,
                  onUndoTurn: bridge.requestUndoTurn,
                  onRestoreSnapshot: () =>
                      unawaited(bridge.restoreSessionStartSnapshot()),
                  showHeader: false,
                  showContextChip: false,
                  reasoningEfforts: bridge.activeModelReasoningEfforts,
                  reasoningEffort: bridge.activeModelReasoningEffort,
                  onReasoningEffortChanged: (value) =>
                      unawaited(bridge.setActiveModelReasoningEffort(value)),
                  modelSwitchOptions: bridge.modelSwitchOptions,
                  activeModelSwitchValue: bridge.activeModelSwitchValue,
                  onModelSwitchSelected: (option) =>
                      unawaited(bridge.switchActiveModel(option)),
                  onManageModels: bridge.onOpenAiSettings,
                  modelSwitchNotice: bridge.modelSwitchNotice,
                  staleProjectNotice: bridge.hasStaleProjectRevisionNotice
                      ? '作品自上次对话后已有新修改，继续对话时助手会按当前最新内容处理。'
                      : null,
                  onDismissStaleProjectNotice:
                      bridge.dismissStaleProjectRevisionNotice,
                  onStop: bridge.stop,
                  onSend: bridge.canManageConversations
                      ? (text, attachments) =>
                            unawaited(bridge.sendMessage(text, attachments))
                      : null,
                  onPlay: () => unawaited(bridge.playWorkingCopy()),
                  onCompareBeforeAfter: bridge.compareBeforeAfter,
                  onLocateIssue: bridge.locateIssue,
                  onSaveAsNew: () => unawaited(bridge.saveAsNewProject()),
                ),
        ),
      ],
    );
    return panel;
  }
}

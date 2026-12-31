// ignore_for_file: invalid_use_of_protected_member

part of '../story_editor_page.dart';

extension _StoryEditorProjectFlows on _StoryEditorPageState {
  Future<String?> _title(String label, String initial) async {
    var value = initial;
    return showAkDialog<String>(
      context: context,
      builder: (dialog) => AkDialog(
        title: label,
        size: AkDialogSize.sm,
        content: TextFormField(
          initialValue: initial,
          autofocus: true,
          maxLength: 120,
          onChanged: (v) => value = v,
          onFieldSubmitted: (v) {
            if (v.trim().isNotEmpty) Navigator.pop(dialog, v.trim());
          },
        ),
        actions: [
          AkButton(
            variant: AkButtonVariant.ghost,
            size: AkControlSize.sm,
            onPressed: () => Navigator.pop(dialog),
            label: '取消',
          ),
          AkButton(
            variant: AkButtonVariant.primary,
            size: AkControlSize.sm,
            onPressed: () {
              if (value.trim().isNotEmpty) Navigator.pop(dialog, value.trim());
            },
            label: '确定',
          ),
        ],
      ),
    );
  }

  Future<void> _import() async {
    final kind = await showAkDialog<bool>(
      context: context,
      builder: (dialog) => AkDialog(
        title: '导入',
        size: AkDialogSize.sm,
        contentPadding: const EdgeInsets.symmetric(vertical: AkSpacing.s2),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AkListItem(
              showBottomBorder: true,
              leading: const Icon(Icons.folder_zip_outlined),
              title: const Text('导入作品（.json）'),
              onTap: () => Navigator.pop(dialog, false),
            ),
            AkListItem(
              leading: const Icon(Icons.description_outlined),
              title: const Text('导入剧本文本'),
              onTap: () => Navigator.pop(dialog, true),
            ),
          ],
        ),
      ),
    );
    if (kind == null || !mounted) return;
    try {
      EditorMaterialIndex? materialIndex;
      if (kind) {
        try {
          materialIndex = await _resources.materialIndex;
        } catch (_) {
          materialIndex = null;
        }
      }
      if (!mounted) return;
      final next = kind
          ? await showAkDialog<EditorProject>(
              context: context,
              builder: (_) => EditorScriptImportDialog(
                pickFile: widget.storage.pickScriptFile,
                materialIndex: materialIndex,
              ),
            )
          : await widget.storage.importProject(assetLimit: _assetLimit);
      if (next == null || !mounted) return;
      _open(kind ? next : next.copyWith(id: newProjectId()), save: true);
    } on FormatException catch (error) {
      if (mounted) _message(error.message);
    } catch (_) {
      if (mounted) _message('导入失败，请确认文件完整后重试');
    }
  }

  /// 先串行入队写盘再返回 true；调用方只有拿到成功结果后才更新内存分组。
  Future<bool> _persistProjectChange(EditorProject next) async {
    // 只丢弃同一作品的待写快照，避免旧版本覆盖删除或恢复后的新状态。
    if (_pending?.id == next.id) {
      _saveTimer?.cancel();
      _pending = null;
    }
    if (_pendingPosition?.$1 == next.id) _pendingPosition = null;
    final generation = (_saveGenerations[next.id] ?? 0) + 1;
    _saveGenerations[next.id] = generation;
    final prev = _writes;
    final done = Completer<void>();
    _writes = done.future;
    var ok = false;
    try {
      await prev;
      await widget.storage.save(next);
      ok = true;
    } catch (_) {
      ok = false;
    } finally {
      if (!done.isCompleted) done.complete();
    }
    if (!ok) return false;
    _unsavedProjects.remove(next.id);
    if (!mounted) return true;
    // 写盘期间产生的同作品编辑不再回写，作品已处于删除或恢复后的新状态。
    if (_pending?.id == next.id) {
      _saveTimer?.cancel();
      _pending = null;
    }
    _saveGenerations[next.id] = generation + 1;
    if (_failedSave?.id == next.id) _failedSave = null;
    return true;
  }

  void _persistFailureToast(String message, VoidCallback retry) {
    AkToast.show(
      context,
      message,
      tone: AkToastTone.danger,
      actionLabel: '重试',
      onAction: retry,
    );
  }

  Future<void> _deleteProject([EditorProject? target]) async {
    final current = target ?? _project;
    if (current == null) return;
    final agentActive = _agentSessionManager.isProjectActive(current.id);

    final confirmed = await showAkDialog<bool>(
      context: context,
      builder: (dialog) => AkDialog(
        title: '删除「${current.title}」？',
        size: AkDialogSize.sm,
        accentColor: AkControlTheme.colorsOf(dialog).danger,
        content: Text(
          agentActive
              ? '该作品的剧情助手正在后台运行，删除将立即终止当前对话。作品会移入「最近删除」，30 天内可随时恢复；已导出的作品不受影响。'
              : '作品会移入「最近删除」，30 天内可随时恢复；已导出的作品不受影响。',
        ),
        actions: [
          AkButton(
            variant: AkButtonVariant.ghost,
            size: AkControlSize.sm,
            onPressed: () => Navigator.pop(dialog, false),
            label: '取消',
          ),
          AkButton(
            variant: AkButtonVariant.danger,
            size: AkControlSize.sm,
            stripes: true,
            onPressed: () => Navigator.pop(dialog, true),
            label: '删除',
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await _applySoftDelete(current);
  }

  Future<void> _applySoftDelete(EditorProject target) async {
    if (_mutatingProjectIds.contains(target.id)) return;
    if (target.id == _project?.id) {
      // 删除前先提交检查器/剧本台尚未失焦的编辑并释放焦点，既不丢失已输入内容，也阻止写盘期间继续编辑。
      _commitPendingEdits();
      FocusManager.instance.primaryFocus?.unfocus();
    }
    final current = target.id == _project?.id
        ? (_project ?? _drafts[target.id] ?? target)
        : (_drafts[target.id] ?? target);
    if (!mounted) return;
    setState(() {
      _mutatingProjectIds.add(current.id);
      _busy = true;
    });
    // 写盘前终止后台助手会话，防止后台补丁继续覆写已删除状态。
    await _agentSessionManager.stopAndDispose(current.id);
    _publishAgentHostTasks();
    var deletedOk = false;
    try {
      final deleted = current.copyWith(
        deletedAt: DateTime.now(),
        lastPosition: _positions[current.id] ?? current.lastPosition,
      );
      await widget.mcpHostController?.prepareForProjectDeletion(
        current.id,
      );
      deletedOk = await _persistProjectChange(deleted);
      if (deletedOk && mounted) {
        await widget.mcpHostController?.handleProjectDeleted(current.id);
        if (!mounted) return;
        setState(() {
          _drafts[current.id] = deleted;
          if (current.id == _project?.id) {
            _rememberProject(null);
            _project = null;
            _agentPanelOpen = false;
            _playing = false;
            _scene = _beat = 0;
            _command = -1;
            _status = '';
          }
        });
        _agentSessionManager.syncVisibility();
        _publishAgentHostTasks();
        _message('已移入最近删除，30 天内可恢复');
      }
    } finally {
      if (!deletedOk) {
        widget.mcpHostController?.cancelProjectDeletion(current.id);
      }
      _mutatingProjectIds.remove(current.id);
      if (mounted) setState(() => _busy = false);
    }
    if (!deletedOk) {
      final unsaved = _unsavedProjects[current.id];
      if (unsaved != null) {
        // 删除写盘失败前已清空或跳过待写自动保存，解锁后把最新快照重新入队，避免修改丢失。
        final restoreSnapshot = current.id == _project?.id
            ? (_project ?? current)
            : unsaved;
        _queueSave(
          restoreSnapshot,
          updatePosition: restoreSnapshot.id == _project?.id,
        );
        if (!mounted || restoreSnapshot.id != _project?.id) {
          _flush();
        } else {
          setState(() {});
        }
      }
      if (!mounted) return;
      _persistFailureToast(
        '删除失败：存储未写入，作品仍在原分组',
        () => unawaited(_applySoftDelete(current)),
      );
    }
  }

  Future<void> _restoreProject(EditorProject draft) => _applyRestore(draft);

  Future<void> _applyRestore(EditorProject draft) async {
    if (_mutatingProjectIds.contains(draft.id)) return;
    final latest = _drafts[draft.id] ?? draft;
    if (!mounted) return;
    setState(() {
      _mutatingProjectIds.add(draft.id);
      _busy = true;
    });
    try {
      final restored = latest.copyWith(clearDeletedAt: true);
      if (!await _persistProjectChange(restored)) {
        if (!mounted) return;
        _persistFailureToast(
          '恢复失败：存储未写入，作品仍留在最近删除',
          () => unawaited(_applyRestore(latest)),
        );
        return;
      }
      if (!mounted) return;
      setState(() => _drafts[draft.id] = restored);
      _message('已恢复「${draft.title}」');
    } finally {
      _mutatingProjectIds.remove(draft.id);
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _purgeProject(EditorProject draft) async {
    final agentActive = _agentSessionManager.isProjectActive(draft.id);
    final confirmed = await showAkDialog<bool>(
      context: context,
      builder: (dialog) => AkDialog(
        title: '彻底删除「${draft.title}」？',
        size: AkDialogSize.sm,
        accentColor: AkControlTheme.colorsOf(dialog).danger,
        content: Text(
          agentActive
              ? '该作品的剧情助手正在后台运行，删除将立即终止当前对话。彻底删除后无法恢复，已导出的作品不受影响。'
              : '彻底删除后无法恢复，已导出的作品不受影响。',
        ),
        actions: [
          AkButton(
            variant: AkButtonVariant.ghost,
            size: AkControlSize.sm,
            onPressed: () => Navigator.pop(dialog, false),
            label: '取消',
          ),
          AkButton(
            variant: AkButtonVariant.danger,
            size: AkControlSize.sm,
            stripes: true,
            onPressed: () => Navigator.pop(dialog, true),
            label: '彻底删除',
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await _agentSessionManager.stopAndDispose(draft.id);
    _publishAgentHostTasks();
    try {
      await widget.mcpHostController?.prepareForProjectDeletion(draft.id);
      await widget.storage.delete(draft.id);
      final sessionStore = widget.agentSessionStore;
      if (sessionStore != null) {
        try {
          await sessionStore.deleteForProject(draft.id);
        } catch (_) {}
      }
      _unsavedProjects.remove(draft.id);
      _positions.remove(draft.id);
      await widget.mcpHostController?.handleProjectDeleted(draft.id);
      if (!mounted) return;
      setState(() => _drafts.remove(draft.id));
      _message('已彻底删除');
    } catch (_) {
      widget.mcpHostController?.cancelProjectDeletion(draft.id);
      _message('删除失败，请稍后重试');
    }
  }

  Future<void> _openExportMenu() async {
    final choice = await showAkDialog<String>(
      context: context,
      builder: (dialog) => AkDialog(
        title: '导出',
        size: AkDialogSize.sm,
        contentPadding: const EdgeInsets.symmetric(vertical: AkSpacing.s2),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                child: Text(
                  '发布与分享',
                  style: TextStyle(
                    fontSize: 11,
                    letterSpacing: 1,
                    color: AkControlTheme.colorsOf(dialog).fgSecondary,
                  ),
                ),
              ),
              AkListItem(
                showBottomBorder: true,
                leading: const Icon(Icons.movie_creation_outlined),
                title: Text(
                  isAndroidVideoExportSupported
                      ? '导出视频（MP4）'
                      : '导出视频（MP4 / WebM）',
                ),
                subtitle: Text(
                  isVideoExportSupported
                      ? '离屏渲染与多轨混音，适配 B 站、小红书直接发布'
                      : '当前平台暂不支持，可先导出 .json 工程到桌面或 Android 端渲染',
                ),
                enabled: isVideoExportSupported,
                onTap: isVideoExportSupported
                    ? () => Navigator.pop(dialog, 'video')
                    : null,
              ),
              AkListItem(
                showBottomBorder: true,
                leading: const Icon(Icons.folder_zip_outlined),
                title: const Text('导出作品（含上传素材）'),
                subtitle: const Text('完整工程 .json，可跨设备继续编辑或分享'),
                onTap: () => Navigator.pop(dialog, 'project'),
              ),
              AkListItem(
                leading: const Icon(Icons.description_outlined),
                title: const Text('导出阅读台本（.txt）'),
                subtitle: const Text('纯对白文稿，适合阅读与校对'),
                onTap: () => Navigator.pop(dialog, 'txt'),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                child: Text(
                  '数据与高级格式',
                  style: TextStyle(
                    fontSize: 11,
                    letterSpacing: 1,
                    color: AkControlTheme.colorsOf(dialog).fgSecondary,
                  ),
                ),
              ),
              AkListItem(
                showBottomBorder: true,
                leading: const Icon(Icons.code),
                title: const Text('导出指令源码（.txt）'),
                subtitle: const Text('原版引擎指令格式，用于重新导入编辑器'),
                onTap: () => Navigator.pop(dialog, 'script'),
              ),
              AkListItem(
                showBottomBorder: true,
                leading: const Icon(Icons.table_chart_outlined),
                title: const Text('导出台本 CSV'),
                subtitle: const Text('表格格式，便于配音表与分工核对'),
                onTap: () => Navigator.pop(dialog, 'csv'),
              ),
              AkListItem(
                leading: const Icon(Icons.subtitles_outlined),
                title: const Text('导出字幕 SRT'),
                subtitle: const Text('带估算时间轴的视频字幕文件'),
                onTap: () => Navigator.pop(dialog, 'srt'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'video':
        await _exportVideo();
      case 'project':
        await _export(scriptOnly: false);
      case 'script':
        await _export(scriptOnly: true);
      case 'txt' || 'csv' || 'srt':
        await _exportScriptFormat(choice);
    }
  }

  Future<void> _recallVideoExportDialog() async {
    final ctrl = _videoExportController;
    if (ctrl == null || !mounted) return;
    ctrl.restore();
    final current = _project ?? ctrl.projectSnapshot;
    if (current == null) return;
    await showAkDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => VideoExportDialog(
        project: current,
        resources: _resources,
        store: widget.store,
        settings: widget.store.playbackSettings,
        sceneIndex: _scene,
        beatIndex: _beat,
        activeBackgroundController: ctrl,
        onBackgroundStarted: _attachVideoExportController,
        onMinimizeToBackground: () => ctrl.minimize(),
        onLocateIssue: (si, bi, ci) => _navigateTo(
          si,
          bi,
          commandIndex: ci,
          workspace: _EditorWorkspace.stage,
        ),
      ),
    );
    if (!mounted) return;
    if (ctrl.hasFinished && !ctrl.minimized) {
      ctrl.removeListener(_onVideoExportBackgroundChanged);
      setState(() => _videoExportController = null);
    }
  }

  Future<void> _exportVideo() async {
    if (!isVideoExportSupported) {
      _message('当前平台暂不支持视频导出');
      return;
    }
    final activeBg = _videoExportController;
    if (activeBg != null && activeBg.exporting) {
      await _recallVideoExportDialog();
      return;
    }
    _commitPendingEdits();
    final current = project;
    final issues = _validateNow(current);
    if (issues.isNotEmpty) {
      final outcome = await _issues(issues, title: '导出前检查', allowExport: true);
      if (!mounted || !outcome.proceed) return;
      if (outcome.goto != null) {
        _gotoIssue(outcome.goto!);
        return;
      }
    }
    try {
      current.compile();
    } on FormatException catch (e) {
      _message(e.message.toString());
      return;
    }
    if (!mounted) return;
    setState(() => _playing = false);
    VideoExportBackgroundController? startedController;
    await showAkDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => VideoExportDialog(
        project: current,
        resources: _resources,
        store: widget.store,
        settings: widget.store.playbackSettings,
        sceneIndex: _scene,
        beatIndex: _beat,
        onBackgroundStarted: (ctrl) {
          startedController = ctrl;
          _attachVideoExportController(ctrl);
        },
        onMinimizeToBackground: () {
          startedController?.minimize();
        },
        onLocateIssue: (si, bi, ci) => _navigateTo(
          si,
          bi,
          commandIndex: ci,
          workspace: _EditorWorkspace.stage,
        ),
      ),
    );
    if (!mounted) return;
    final ctrl = startedController;
    if (ctrl != null && ctrl.hasFinished && !ctrl.minimized) {
      ctrl.removeListener(_onVideoExportBackgroundChanged);
      setState(() => _videoExportController = null);
    }
  }

  Future<void> _export({required bool scriptOnly}) async {
    _commitPendingEdits();
    try {
      final current = project;
      final issues = _validateNow(current);
      if (issues.isNotEmpty) {
        final outcome = await _issues(issues, title: '作品检查', allowExport: true);
        if (!mounted || !outcome.proceed) return;
        if (outcome.goto != null) {
          _gotoIssue(outcome.goto!);
          return;
        }
      }
      if (scriptOnly && current.assets.isNotEmpty) {
        final proceed = await _issues(
          [const EditorIssue('纯脚本不包含上传素材。跨设备使用请导出作品文件。')],
          title: '导出脚本',
          allowExport: true,
        );
        if (!mounted || !proceed.proceed) return;
      }
      if (scriptOnly) {
        await widget.storage.exportFile(
          current.title,
          'txt',
          Uint8List.fromList(utf8.encode(current.compile().source)),
        );
        return;
      }
      final selected = await _confirmProjectExport(current);
      if (!mounted || selected == null) return;
      final bytes = current.export(
        prtsManifest: selected.assets,
        embedPrts: selected.embed,
        assetLimit: _assetLimit,
      );
      if (selected.embed && _project?.id == current.id) {
        final bundled = {
          ...project.prtsAssets,
          for (final asset in selected.assets)
            if (asset.bytes != null) asset.uri: asset,
        };
        final next = project.copyWith(prtsAssets: bundled);
        if (next.assetBytes <= _assetLimit &&
            selected.assets.any((a) => a.bytes != null)) {
          if (mounted) setState(() => _project = next);
          _queueSave(next);
        }
      }
      await widget.storage.exportFile(current.title, 'json', bytes);
    } on FormatException catch (e) {
      if (mounted) _message(e.message);
    } catch (_) {
      if (mounted) _message('导出失败，请检查存储空间后重试');
    }
  }

  Future<({List<PrtsAsset> assets, bool embed})?> _confirmProjectExport(
    EditorProject current,
  ) async {
    final manifest = await _resources.collectPrtsDependencies(current);
    final assets = manifest.assets;

    final cached = await Future.wait(
      assets.map(
        (asset) async =>
            current.prtsAssets[asset.uri]?.bytes?.length ??
            await widget.store.cachedSize(
              asset.uri,
              story: current.derivedFrom,
            ) ??
            0,
      ),
    );
    if (!mounted) return null;
    final localBytes = current.localAssetBytes;
    final ready = cached.where((n) => n > 0).length;
    final readyBytes = cached
        .where((n) => n <= maxPrtsAssetBytes)
        .fold<int>(0, (sum, n) => sum + n);
    String mib(int size) => (size / (1024 * 1024)).toStringAsFixed(1);
    var embed = widget.settings.editorExportEmbedPrts && assets.isNotEmpty;
    var packing = false;
    var tooLarge = false;
    var done = 0;

    var failures = 0;
    var packedBytes = localBytes;
    final bundled = <PrtsAsset>[];
    const notice =
        '打包内嵌的 PRTS 官方素材仅供同人衍生作品的私人点对点分享与个人跨设备迁移，'
        '不得拆包二次分发、用于商业用途或上传至公共素材库/公开传播。';
    return showAkDialog<({List<PrtsAsset> assets, bool embed})>(
      context: context,
      barrierDismissible: false,
      builder: (dialog) => StatefulBuilder(
        builder: (dialog, refresh) => PopScope(
          canPop: !packing,
          child: AkDialog(
            title: '导出作品',
            size: AkDialogSize.md,
            showCloseButton: !packing,
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '本地上传素材 ${current.assets.length} 项（${mib(localBytes)} MiB）',
                  ),
                  Text(
                    'PRTS 引用 ${assets.length} 项（缓存就绪 $ready / 需拉取 ${assets.length - ready}）',
                  ),
                  if (manifest.videos > 0)
                    Text('视频 ${manifest.videos} 项需在线，不打包。'),
                  if (manifest.warnings.isNotEmpty)
                    Text(manifest.warnings.first),
                  const SizedBox(height: 8),
                  AkListItem.switchTile(
                    padding: EdgeInsets.zero,
                    title: '同时打包引用的 PRTS 素材',
                    value: embed,
                    onChanged:
                        packing || assets.isEmpty || done > 0 || failures > 0
                        ? null
                        : (value) => refresh(() {
                            embed = value;
                            tooLarge = false;
                            done = 0;
                            failures = 0;
                            packedBytes = localBytes;
                            bundled.clear();
                          }),
                  ),
                  const SizedBox(height: 6),
                  const Text(notice),
                  const SizedBox(height: 6),
                  Text(
                    '素材原始大小预估：${mib(done == 0 ? localBytes + (embed ? readyBytes : 0) : packedBytes)} MiB'
                    '${embed && ready < assets.length && done == 0 ? '（不含待拉取项）' : ''}',
                  ),
                  if (packing) ...[
                    const SizedBox(height: 8),
                    AkProgress(value: done / assets.length),
                    const SizedBox(height: 4),
                    Text(
                      '正在打包：成功 ${done - failures} / 失败 $failures / 共 ${assets.length}',
                    ),
                  ],
                  if (!packing && failures > 0 && !tooLarge)
                    Text('$failures 项未能打包，接收方仍需联网。'),
                  if (tooLarge ||
                      localBytes + (embed ? readyBytes : 0) > _assetLimit)
                    Text(assetLimitMessage(_assetLimit)),
                ],
              ),
            ),
            actions: [
              AkButton(
                variant: AkButtonVariant.ghost,
                size: AkControlSize.sm,
                onPressed: packing ? null : () => Navigator.pop(dialog),
                label: '取消',
              ),
              AkButton(
                variant: AkButtonVariant.primary,
                size: AkControlSize.sm,
                onPressed:
                    packing ||
                        tooLarge ||
                        localBytes + (embed ? readyBytes : 0) > _assetLimit
                    ? null
                    : () async {
                        if (!embed || done == assets.length) {
                          Navigator.pop(dialog, (
                            assets: embed ? bundled : assets,
                            embed: embed,
                          ));
                          return;
                        }
                        refresh(() => packing = true);
                        for (final asset in assets) {
                          var entry = asset;
                          try {
                            final saved = current.prtsAssets[asset.uri];
                            entry = saved?.bytes != null
                                ? asset.withStoredBytes(saved!)
                                : asset.withBytes(
                                    await widget.store.loadTransient(
                                      asset.uri,
                                      story: current.derivedFrom,
                                    ),
                                  );
                          } catch (_) {
                            failures++;
                          }
                          if (!dialog.mounted) return;
                          packedBytes += entry.bytes?.length ?? 0;
                          if (packedBytes > _assetLimit) {
                            refresh(() {
                              tooLarge = true;
                              packing = false;
                              bundled.clear();
                              done = 0;
                              failures = 0;
                              packedBytes = localBytes;
                            });
                            return;
                          }
                          bundled.add(entry);
                          refresh(() => done++);
                        }
                        if (failures == 0) {
                          Navigator.pop(dialog, (assets: bundled, embed: true));
                        } else {
                          refresh(() => packing = false);
                        }
                      },
                label: embed && done == assets.length && failures > 0
                    ? '继续导出'
                    : embed
                    ? '打包并导出'
                    : '导出作品',
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 校验/警告对话框：可定位问题提供「前往」，返回是否继续导出与跳转目标。
  Future<({bool proceed, EditorIssue? goto})> _issues(
    List<EditorIssue> issues, {
    String title = '提示',
    bool allowExport = false,
  }) async {
    EditorIssue? goto;
    final proceed = await showAkDialog<bool>(
      context: context,
      builder: (dialog) => AkDialog(
        title: title,
        size: AkDialogSize.md,
        content: ListView(
          shrinkWrap: true,
          children: [
            for (final issue in issues)
              AkListItem(
                dense: true,
                showBottomBorder: true,
                padding: const EdgeInsets.symmetric(vertical: 6),
                title: Text(issue.message),
                trailing: issue.locatable
                    ? AkButton(
                        variant: AkButtonVariant.ghost,
                        size: AkControlSize.xs,
                        onPressed: () {
                          goto = issue;
                          Navigator.pop(dialog, true);
                        },
                        label: '前往',
                      )
                    : null,
              ),
          ],
        ),
        actions: [
          AkButton(
            variant: AkButtonVariant.ghost,
            size: AkControlSize.sm,
            onPressed: () => Navigator.pop(dialog, false),
            label: allowExport ? '返回编辑' : '关闭',
          ),
          if (allowExport)
            AkButton(
              variant: AkButtonVariant.primary,
              size: AkControlSize.sm,
              onPressed: () => Navigator.pop(dialog, true),
              label: '仍然导出',
            ),
        ],
      ),
    );
    return (proceed: proceed ?? false, goto: goto);
  }

  static const _materialTypeLabels = {
    FieldType.background: '背景',
    FieldType.cg: 'CG',
    FieldType.character: '立绘',
    FieldType.music: 'BGM',
    FieldType.sound: '音效',
  };

  /// 读取当前角色目录里所有可用的立绘键（含形象与差分），用于替换时尽量保留差分。
  Future<Set<String>> _knownCharacterKeys() async {
    try {
      final index = await _resources.materialIndex;
      final catalog = await _resources.pickerCatalog();
      return {
        for (final item in index.buildCharacterGroups(
          catalog,
          project.assets,
        )) ...[
          item.key,
          for (final appearance in item.appearances) ...[
            appearance.key,
            for (final variant in appearance.variants) variant.key,
          ],
        ],
      };
    } catch (_) {
      return const {};
    }
  }

  /// 全局批量替换素材：选旧素材与新素材，预览影响范围后一次事务写入撤销栈。
  Future<void> _replaceMaterials() async {
    var current = project;
    final references = current.referencedMaterials();
    if (references.isEmpty) {
      _toast('当前作品还没有引用任何素材');
      return;
    }
    final types = <FieldType>[];
    for (final reference in references) {
      if (!types.contains(reference.type)) types.add(reference.type);
    }
    var type = types.first;
    var fromKey = '';
    String? toKey;
    EditorAsset? toAsset;
    Set<String> knownCharacters = const {};
    MaterialReplacePreview? preview;

    void rebuildPreview() {
      if (fromKey.isEmpty || toKey == null || toKey!.isEmpty) {
        preview = null;
        return;
      }
      final characterBase = type == FieldType.character;
      preview = current.previewMaterialReplace(
        from: fromKey,
        to: toKey!,
        characterBase: characterBase,
        knownCharacters: characterBase ? knownCharacters : const {},
        type: type,
      );
    }

    await showAkDialog<void>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, setDialogState) {
          final c = AkControlTheme.colorsOf(context);
          final grouped = <String, ({int commands, int scenes})>{};
          for (final reference in current.referencedMaterials()) {
            if (reference.type != type) continue;
            final key = type == FieldType.character
                ? EditorProject.materialBase(reference.key)
                : reference.key;
            final previous = grouped[key];
            grouped[key] = (
              commands: (previous?.commands ?? 0) + reference.commandCount,
              scenes: (previous?.scenes ?? 0) + reference.sceneCount,
            );
          }
          if (grouped.isNotEmpty && !grouped.containsKey(fromKey)) {
            fromKey = grouped.keys.first;
          }
          if (grouped.isEmpty) {
            fromKey = '';
          }
          rebuildPreview();
          final affected = preview;
          final canApply =
              toKey != null &&
              affected != null &&
              !affected.isEmpty &&
              (toAsset == null ||
                  toAsset!.isImage ==
                      (type != FieldType.music && type != FieldType.sound));

          return AkDialog(
            title: '批量替换素材',
            size: AkDialogSize.md,
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '选择要替换的旧素材，再挑选新素材；确认后一次写入撤销栈。',
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.sm,
                      color: c.fgSecondary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  AkSelect<FieldType>(
                    value: type,
                    size: AkControlSize.sm,
                    mobileSheetTitle: '素材类型',
                    onChanged: (value) {
                      if (value == null) return;
                      setDialogState(() {
                        type = value;
                        fromKey = '';
                        toKey = null;
                        toAsset = null;
                        preview = null;
                      });
                    },
                    items: [
                      for (final entry in types)
                        AkMenuEntry(
                          value: entry,
                          label: _materialTypeLabels[entry] ?? entry.name,
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  AkSelect<String>(
                    value: fromKey,
                    size: AkControlSize.sm,
                    mobileSheetTitle: '旧素材',
                    onChanged: (value) {
                      if (value == null) return;
                      setDialogState(() {
                        fromKey = value;
                        preview = null;
                      });
                    },
                    items: [
                      for (final entry in grouped.entries)
                        AkMenuEntry(
                          value: entry.key,
                          label:
                              '${entry.key}（${entry.value.commands} 处引用 · ${entry.value.scenes} 幕）',
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          toKey == null || toKey!.isEmpty
                              ? '新素材：未选择'
                              : '新素材：$toKey',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: AkTypography.bender,
                            fontSize: AkTypography.sm,
                            color: c.fg,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      AkButton(
                        variant: AkButtonVariant.standard,
                        size: AkControlSize.sm,
                        onPressed: () async {
                          final result =
                              await showAkDialog<(String, EditorAsset?)>(
                                context: context,
                                builder: (_) => EditorMaterialPicker(
                                  field: EditorField(
                                    'material',
                                    _materialTypeLabels[type] ?? '素材',
                                    type,
                                  ),
                                  current: '',
                                  resources: _resources,
                                  assets: current.assets,
                                  embeddedBytes: current.embeddedPrtsBytes,
                                  storage: widget.storage,
                                ),
                              );
                          if (!mounted || result == null || result.$1.isEmpty) {
                            return;
                          }
                          final known = type == FieldType.character
                              ? await _knownCharacterKeys()
                              : const <String>{};
                          if (!mounted) return;
                          setDialogState(() {
                            toKey = result.$1;
                            toAsset = result.$2;
                            knownCharacters = known;
                            preview = null;
                          });
                        },
                        label: '选择新素材',
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    affected == null
                        ? '选好新旧素材后会显示受影响的幕、分镜与指令数。'
                        : affected.isEmpty
                        ? '新素材与旧素材的引用结果一致，没有需要替换的内容。'
                        : '将影响 ${affected.sceneCount} 幕 · '
                              '${affected.beatCount} 分镜 · '
                              '${affected.commandCount} 指令'
                              '${type == FieldType.character ? '（按角色整体替换，尽量保留原差分，缺少时回落默认表情）' : ''}',
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.sm,
                      color: c.fgSecondary,
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              AkButton(
                variant: AkButtonVariant.ghost,
                size: AkControlSize.sm,
                onPressed: () => Navigator.pop(dialog),
                label: '取消',
              ),
              AkButton(
                variant: AkButtonVariant.primary,
                size: AkControlSize.sm,
                onPressed: canApply
                    ? () {
                        final next = current.applyMaterialReplace(
                          preview!,
                          assets: toAsset == null
                              ? null
                              : {...current.assets, toKey!: toAsset!},
                        );
                        _change(next);
                        Navigator.pop(dialog);
                        _toast('已替换 ${preview!.commandCount} 条指令引用');
                      }
                    : null,
                label: '确认替换',
              ),
            ],
          );
        },
      ),
    );
  }
}

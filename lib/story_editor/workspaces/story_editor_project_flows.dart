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

  Future<void> _projects() async {
    _scriptKey.currentState?.commitPendingEdits();
    _flush();
    final selection = await showAkDialog<String>(
      context: context,
      builder: (dialog) => AkDialog(
        title: '我的作品',
        size: AkDialogSize.lg,
        content: _drafts.isEmpty
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Text('还没有本地作品。'),
              )
            : ListView(
                shrinkWrap: true,
                children: [
                  for (final draft
                      in _drafts.values.toList()
                        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt)))
                    AkListItem(
                      selected: draft.id == _project?.id,
                      showBottomBorder: true,
                      leading: const Icon(Icons.auto_stories_outlined),
                      title: Text(draft.title),
                      subtitle: Text(
                        '${draft.scenes.length} 幕 · 最近修改 ${draft.updatedAt.toLocal().toString().split('.').first}',
                      ),
                      onTap: () => Navigator.pop(dialog, draft.id),
                      trailing: AkMenuButton<String>(
                        tooltip: '作品操作',
                        size: AkControlSize.xs,
                        onSelected: (action) =>
                            Navigator.pop(dialog, '$action:${draft.id}'),
                        itemBuilder: (_) => [
                          AkMenuEntry(
                            value: 'play',
                            enabled: widget.onPlayProject != null,
                            label: '播放',
                          ),
                          const AkMenuEntry(value: 'rename', label: '重命名'),
                          const AkMenuEntry(value: 'duplicate', label: '复制'),
                          const AkMenuEntry(
                            value: 'delete',
                            label: '删除',
                            danger: true,
                          ),
                        ],
                      ),
                    ),
                ],
              ),
        actions: [
          AkButton(
            variant: AkButtonVariant.standard,
            size: AkControlSize.sm,
            onPressed: () => Navigator.pop(dialog, 'import'),
            label: '导入',
          ),
          AkButton(
            variant: AkButtonVariant.primary,
            size: AkControlSize.sm,
            onPressed: () => Navigator.pop(dialog, 'new'),
            icon: Icons.add,
            label: '新建作品',
          ),
        ],
      ),
    );
    if (!mounted || selection == null) return;
    if (selection == 'new') {
      await _newProject();
    } else if (selection == 'import') {
      await _import();
    } else {
      final separator = selection.indexOf(':');
      if (separator > 0) {
        final action = selection.substring(0, separator);
        final id = selection.substring(separator + 1);
        final target = _drafts[id];
        if (target == null) return;
        switch (action) {
          case 'play':
            if (widget.onPlayProject != null) {
              await widget.onPlayProject!(target);
            }
          case 'rename':
            await _renameProject(target);
          case 'duplicate':
            await _duplicateProject(target);
          case 'delete':
            await _deleteProject(target);
        }
      } else if (selection != _project?.id && _drafts.containsKey(selection)) {
        _open(_drafts[selection]!);
      }
    }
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
      final next = kind
          ? await showAkDialog<EditorProject>(
              context: context,
              builder: (_) => EditorScriptImportDialog(
                pickFile: widget.storage.pickScriptFile,
              ),
            )
          : await widget.storage.importProject();
      if (next == null || !mounted) return;
      _open(kind ? next : next.copyWith(id: newProjectId()), save: true);
    } catch (_) {
      if (mounted) _message('导入失败，请确认文件完整后重试');
    }
  }

  Future<void> _deleteProject([EditorProject? target]) async {
    final current = target ?? _project;
    if (current == null) return;

    final confirmed = await showAkDialog<bool>(
      context: context,
      builder: (dialog) => AkDialog(
        title: '删除「${current.title}」？',
        size: AkDialogSize.sm,
        accentColor: AkControlTheme.colorsOf(dialog).danger,
        content: const Text('本地草稿将被删除，已导出的作品不受影响。'),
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
    setState(() => _busy = true);
    try {
      _flush();
      await _writes;
      await widget.storage.delete(current.id);
      if (!mounted) return;
      _drafts.remove(current.id);
      if (current.id != _project?.id) {
        setState(() {});
        return;
      }
      final other = _drafts.values.lastOrNull;
      if (other == null) {
        setState(() {
          _project = null;
          _scene = _beat = 0;
          _command = -1;
          _status = '';
        });
      } else {
        _open(other);
      }
    } catch (e) {
      _message('删除失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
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
                showBottomBorder: true,
                leading: const Icon(Icons.code),
                title: const Text('导出纯脚本'),
                subtitle: const Text('原版剧情指令文本 .txt'),
                onTap: () => Navigator.pop(dialog, 'script'),
              ),
              AkListItem(
                showBottomBorder: true,
                leading: const Icon(Icons.description_outlined),
                title: const Text('导出台本 TXT'),
                subtitle: const Text('适合阅读和校对的对白文稿'),
                onTap: () => Navigator.pop(dialog, 'txt'),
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

  Future<void> _exportVideo() async {
    if (!isVideoExportSupported) {
      _message('当前平台暂不支持视频导出');
      return;
    }
    _scriptKey.currentState?.commitPendingEdits();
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
      ),
    );
  }

  Future<void> _export({required bool scriptOnly}) async {
    _scriptKey.currentState?.commitPendingEdits();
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
      );
      if (selected.embed && _project?.id == current.id) {
        final bundled = {
          ...project.prtsAssets,
          for (final asset in selected.assets)
            if (asset.bytes != null) asset.uri: asset,
        };
        final draftBytes =
            project.assets.values.fold<int>(
              0,
              (sum, a) => sum + a.bytes.length,
            ) +
            bundled.values.fold<int>(
              0,
              (sum, a) => sum + (a.bytes?.length ?? 0),
            );
        if (draftBytes <= maxProjectBytes &&
            selected.assets.any((a) => a.bytes != null)) {
          final next = project.copyWith(prtsAssets: bundled);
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
    final localBytes = current.assets.values.fold<int>(
      0,
      (n, a) => n + a.bytes.length,
    );
    final localEncoded = current.assets.values.fold<int>(
      0,
      (n, a) => n + base64Size(a.bytes.length),
    );
    final ready = cached.where((n) => n > 0).length;
    final readyEncoded = cached
        .where((n) => n <= maxPrtsAssetBytes)
        .fold<int>(0, (sum, n) => sum + base64Size(n));
    String mib(int size) => (size / (1024 * 1024)).toStringAsFixed(1);
    var embed = widget.settings.editorExportEmbedPrts && assets.isNotEmpty;
    var packing = false;
    var tooLarge = false;
    var done = 0;

    var failures = 0;
    var encoded = localEncoded;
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
                            encoded = localEncoded;
                            bundled.clear();
                          }),
                  ),
                  const SizedBox(height: 6),
                  const Text(notice),
                  const SizedBox(height: 6),
                  Text(
                    '素材编码体积预估：${mib(done == 0 ? localEncoded + (embed ? readyEncoded : 0) : encoded)} MiB'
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
                      localEncoded + (embed ? readyEncoded : 0) >
                          maxProjectBytes)
                    const Text('作品文件超过 96 MiB，请关闭打包或减少素材。'),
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
                        localEncoded + (embed ? readyEncoded : 0) >
                            maxProjectBytes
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
                          encoded += base64Size(entry.bytes?.length ?? 0);
                          if (encoded > maxProjectBytes) {
                            refresh(() {
                              tooLarge = true;
                              packing = false;
                              bundled.clear();
                              done = 0;
                              failures = 0;
                              encoded = localEncoded;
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
}

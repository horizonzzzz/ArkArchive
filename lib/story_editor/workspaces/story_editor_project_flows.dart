// ignore_for_file: invalid_use_of_protected_member

part of '../story_editor_page.dart';

extension _StoryEditorProjectFlows on _StoryEditorPageState {
  Future<String?> _title(String label, String initial) async {
    var value = initial;
    return showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(label),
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
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (value.trim().isNotEmpty) Navigator.pop(dialog, value.trim());
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  Future<void> _projects() async {
    _scriptKey.currentState?.commitPendingEdits();
    _flush();
    final selection = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('我的作品'),
        content: SizedBox(
          width: math.min(560, MediaQuery.sizeOf(context).width - 48),
          child: _drafts.isEmpty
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
                      ListTile(
                        selected: draft.id == project.id,
                        leading: const Icon(Icons.auto_stories_outlined),
                        title: Text(draft.title),
                        subtitle: Text(
                          '${draft.scenes.length} 幕 · 最近修改 ${draft.updatedAt.toLocal().toString().split('.').first}',
                        ),
                        onTap: () => Navigator.pop(dialog, draft.id),
                        trailing: PopupMenuButton<String>(
                          tooltip: '作品操作',
                          onSelected: (action) =>
                              Navigator.pop(dialog, '$action:${draft.id}'),
                          itemBuilder: (_) => [
                            ArchivePopupMenuItem(
                              value: 'play',
                              enabled: widget.onPlayProject != null,
                              child: const Text('播放'),
                            ),
                            const ArchivePopupMenuItem(
                              value: 'rename',
                              child: Text('重命名'),
                            ),
                            const ArchivePopupMenuItem(
                              value: 'duplicate',
                              child: Text('复制'),
                            ),
                            const ArchivePopupMenuItem(
                              value: 'delete',
                              child: Text('删除'),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, 'import'),
            child: const Text('导入'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(dialog, 'new'),
            icon: const Icon(Icons.add),
            label: const Text('新建作品'),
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
      } else if (selection != project.id && _drafts.containsKey(selection)) {
        _open(_drafts[selection]!);
      }
    }
  }

  Future<void> _import() async {
    final kind = await showDialog<bool>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: const Text('导入'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialog, false),
            child: const ListTile(title: Text('导入作品（.json）')),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialog, true),
            child: const ListTile(title: Text('导入剧本文本')),
          ),
        ],
      ),
    );
    if (kind == null || !mounted) return;
    try {
      final next = kind
          ? await showDialog<EditorProject>(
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
    final current = target ?? project;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('删除「${current.title}」？'),
        content: const Text('本地草稿将被删除，已导出的作品不受影响。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('删除'),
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
      if (current.id != project.id) {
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
    var embed = false;
    var packing = false;
    var tooLarge = false;
    var done = 0;

    var failures = 0;
    var encoded = localEncoded;
    final bundled = <PrtsAsset>[];
    const notice =
        '打包内嵌的 PRTS 官方素材仅供同人衍生作品的私人点对点分享与个人跨设备迁移，'
        '不得拆包二次分发、用于商业用途或上传至公共素材库/公开传播。';
    return showDialog<({List<PrtsAsset> assets, bool embed})>(
      context: context,
      barrierDismissible: false,
      builder: (dialog) => StatefulBuilder(
        builder: (dialog, refresh) => PopScope(
          canPop: !packing,
          child: AlertDialog(
            title: const Text('导出作品'),
            scrollable: true,
            content: Column(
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
                if (manifest.warnings.isNotEmpty) Text(manifest.warnings.first),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('同时打包引用的 PRTS 素材'),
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
                const Text(notice),
                Text(
                  '素材编码体积预估：${mib(done == 0 ? localEncoded + (embed ? readyEncoded : 0) : encoded)} MiB'
                  '${embed && ready < assets.length && done == 0 ? '（不含待拉取项）' : ''}',
                ),
                if (packing) ...[
                  const SizedBox(height: 8),
                  LinearProgressIndicator(value: done / assets.length),
                  Text(
                    '正在打包：成功 ${done - failures} / 失败 $failures / 共 ${assets.length}',
                  ),
                ],
                if (!packing && failures > 0 && !tooLarge)
                  Text('$failures 项未能打包，接收方仍需联网。'),
                if (tooLarge ||
                    localEncoded + (embed ? readyEncoded : 0) > maxProjectBytes)
                  const Text('作品文件超过 96 MiB，请关闭打包或减少素材。'),
              ],
            ),
            actions: [
              TextButton(
                onPressed: packing ? null : () => Navigator.pop(dialog),
                child: const Text('取消'),
              ),
              FilledButton(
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
                child: Text(
                  embed && done == assets.length && failures > 0
                      ? '继续导出'
                      : embed
                      ? '打包并导出'
                      : '导出作品',
                ),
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
    final proceed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: math.min(460, MediaQuery.sizeOf(context).width - 48),
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final issue in issues)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(issue.message),
                  trailing: issue.locatable
                      ? TextButton(
                          onPressed: () {
                            goto = issue;
                            Navigator.pop(dialog, true);
                          },
                          child: const Text('前往'),
                        )
                      : null,
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(allowExport ? '返回编辑' : '关闭'),
          ),
          if (allowExport)
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('仍然导出'),
            ),
        ],
      ),
    );
    return (proceed: proceed ?? false, goto: goto);
  }
}

import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

/// 全局搜索命中结果（P1-4）。
class EditorSearchHit {
  const EditorSearchHit({
    required this.sceneIndex,
    required this.beatIndex,
    this.commandIndex = -1,
    required this.title,
    required this.subtitle,
    required this.kind,
  });

  final int sceneIndex;
  final int beatIndex;
  final int commandIndex;
  final String title;
  final String subtitle;
  final String kind;
}

/// 全局搜索结果（S-09：返回命中列表、总匹配数与截断标志）。
class EditorSearchResult {
  const EditorSearchResult({
    required this.hits,
    required this.totalCount,
    required this.truncated,
  });

  final List<EditorSearchHit> hits;
  final int totalCount;
  final bool truncated;
}

/// 检索作品中的幕标题、分镜标题、台词、说话人、素材键名与标记备注（S-09 / P1-4）。
/// 支持前缀过滤：`说话人:`（或 `speaker:`）、`tag:`（或 `指令:`）、`备注:`（或 `note:`）。
EditorSearchResult searchProjectContent(
  EditorProject project,
  String raw, {
  int limit = 200,
}) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return const EditorSearchResult(
      hits: [],
      totalCount: 0,
      truncated: false,
    );
  }
  String? mode;
  var query = trimmed;
  final prefixMatch = RegExp(
    r'^(说话人|speaker|tag|指令|备注|note)[:：]\s*(.*)$',
    caseSensitive: false,
  ).firstMatch(trimmed);
  if (prefixMatch != null) {
    final rawPrefix = prefixMatch.group(1)!.toLowerCase();
    mode = switch (rawPrefix) {
      '说话人' || 'speaker' => 'speaker',
      'tag' || '指令' => 'tag',
      '备注' || 'note' => 'note',
      _ => null,
    };
    query = prefixMatch.group(2)!.trim();
    if (query.isEmpty) {
      return const EditorSearchResult(
        hits: [],
        totalCount: 0,
        truncated: false,
      );
    }
  }
  final q = query.toLowerCase();
  final hits = <EditorSearchHit>[];
  var totalCount = 0;

  void record(EditorSearchHit hit) {
    totalCount++;
    if (hits.length < limit) {
      hits.add(hit);
    }
  }

  for (var si = 0; si < project.scenes.length; si++) {
    final scene = project.scenes[si];
    final sceneMatched = switch (mode) {
      'note' => scene.marker.note.toLowerCase().contains(q),
      'speaker' || 'tag' => false,
      _ =>
        scene.title.toLowerCase().contains(q) ||
            scene.marker.note.toLowerCase().contains(q),
    };
    if (sceneMatched) {
      record(
        EditorSearchHit(
          sceneIndex: si,
          beatIndex: 0,
          title: scene.title,
          subtitle: scene.marker.note.isNotEmpty
              ? '幕标记：${scene.marker.note}'
              : '第 ${si + 1} 幕 · ${scene.beats.length} 镜',
          kind: '幕',
        ),
      );
    }
    for (var bi = 0; bi < scene.beats.length; bi++) {
      final beat = scene.beats[bi];
      final beatMatched = switch (mode) {
        'note' => beat.marker.note.toLowerCase().contains(q),
        'speaker' || 'tag' => false,
        _ =>
          beat.title.toLowerCase().contains(q) ||
              beat.marker.note.toLowerCase().contains(q),
      };
      if (beatMatched) {
        record(
          EditorSearchHit(
            sceneIndex: si,
            beatIndex: bi,
            title: '${scene.title} / ${beat.title}',
            subtitle: beat.marker.note.isNotEmpty
                ? '分镜标记：${beat.marker.note}'
                : '${beat.commands.length} 条指令',
            kind: '分镜',
          ),
        );
      }
      if (mode == 'note') continue;
      for (var ci = 0; ci < beat.commands.length; ci++) {
        final cmd = beat.commands[ci];
        final label =
            rawTagNames[cmd.tag] ?? editorFields[cmd.tag]?.$1 ?? cmd.tag;
        final matched = switch (mode) {
          'speaker' =>
            (cmd.tag == 'dialogue' || cmd.tag == 'dialog') &&
                cmd.value('name').toLowerCase().contains(q),
          'tag' =>
            cmd.tag.toLowerCase().contains(q) ||
                label.toLowerCase().contains(q),
          _ =>
            (cmd.raw != null && cmd.raw!.toLowerCase().contains(q)) ||
                cmd.tag.toLowerCase().contains(q) ||
                label.toLowerCase().contains(q) ||
                cmd.args.values.any((v) => v.toLowerCase().contains(q)),
        };
        if (matched) {
          final preview =
              cmd.raw ??
              (cmd.value('text').isNotEmpty
                  ? cmd.value('text')
                  : cmd.value('name').isNotEmpty
                  ? cmd.value('name')
                  : cmd.value('image').isNotEmpty
                  ? cmd.value('image')
                  : cmd.value('key').isNotEmpty
                  ? cmd.value('key')
                  : cmd.value('options').isNotEmpty
                  ? cmd.value('options')
                  : cmd.value('references').isNotEmpty
                  ? cmd.value('references')
                  : cmd.value('widgetid').isNotEmpty
                  ? cmd.value('widgetid')
                  : cmd.value('effect').isNotEmpty
                  ? cmd.value('effect')
                  : cmd.value('type').isNotEmpty
                  ? cmd.value('type')
                  : cmd.value('channel').isNotEmpty
                  ? cmd.value('channel')
                  : cmd.value('direction'));
          record(
            EditorSearchHit(
              sceneIndex: si,
              beatIndex: bi,
              commandIndex: ci,
              title: '$label · ${preview.replaceAll('\n', ' ')}',
              subtitle: '${scene.title} / ${beat.title} · 指令 #${ci + 1}',
              kind: '指令',
            ),
          );
        }
      }
    }
  }
  return EditorSearchResult(
    hits: hits,
    totalCount: totalCount,
    truncated: totalCount > hits.length,
  );
}

/// 左栏常驻三级折叠结构树（P1-4：作品 → 幕 → 分镜，含指令数/警告数/标记色/估算时长/拖拽重排/右键菜单）。
class EditorStructureTree extends StatefulWidget {
  const EditorStructureTree({
    super.key,
    required this.project,
    required this.activeScene,
    required this.activeBeat,
    required this.issues,
    required this.onSelectBeat,
    required this.onSceneAction,
    required this.onBeatAction,
    required this.onMarkScene,
    required this.onMarkBeat,
    required this.onMoveBeat,
    required this.onOpenSearch,
    this.onPreviewFromBeat,
  });

  final EditorProject project;
  final int activeScene;
  final int activeBeat;
  final List<EditorIssue> issues;
  final void Function(int scene, int beat) onSelectBeat;
  final void Function(int scene, String action) onSceneAction;
  final void Function(int scene, int beat, String action) onBeatAction;
  final void Function(int scene) onMarkScene;
  final void Function(int scene, int beat) onMarkBeat;
  final void Function(({int scene, int beat}) from, int toScene, int toBeat)
  onMoveBeat;
  final VoidCallback onOpenSearch;
  final void Function(int scene, int beat)? onPreviewFromBeat;

  @override
  State<EditorStructureTree> createState() => _EditorStructureTreeState();
}

class _EditorStructureTreeState extends State<EditorStructureTree> {
  final Map<int, bool> _expansion = {};
  bool _onlyMarked = false;
  List<EditorIssue>? _indexedIssues;
  final _sceneWarnings = <int, int>{};
  final _beatWarnings = <(int, int), int>{};

  bool _expanded(int scene) => _expansion[scene] ?? scene == widget.activeScene;

  @override
  void didUpdateWidget(EditorStructureTree oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.project.id != widget.project.id) {
      _expansion.clear();
    } else if (oldWidget.activeScene != widget.activeScene) {
      // 保留其余幕的折叠状态，仅确保新激活幕展开（S-09 / P1-4）。
      _expansion.putIfAbsent(oldWidget.activeScene, () => true);
      _expansion[widget.activeScene] = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!identical(_indexedIssues, widget.issues)) {
      _indexedIssues = widget.issues;
      _sceneWarnings.clear();
      _beatWarnings.clear();
      for (final issue in widget.issues) {
        _sceneWarnings.update(
          issue.sceneIndex,
          (n) => n + 1,
          ifAbsent: () => 1,
        );
        _beatWarnings.update(
          (issue.sceneIndex, issue.beatIndex),
          (n) => n + 1,
          ifAbsent: () => 1,
        );
      }
    }
    final rows = <(int, int)>[
      for (final (si, scene) in widget.project.scenes.indexed) ...[
        (si, -1),
        if (_expanded(si))
          for (final (bi, beat) in scene.beats.indexed)
            if (!_onlyMarked || beat.marker.isNotEmpty) (si, bi),
      ],
    ];
    final c = AkControlTheme.colorsOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 6, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '结构树 · ${widget.project.beatCount} 镜',
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.md,
                    fontWeight: FontWeight.w700,
                    color: c.fg,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              AkIconButton(
                tooltip: _onlyMarked ? '显示全部分镜' : '仅看已标记',
                size: AkControlSize.xs,
                iconSize: 16,
                selected: _onlyMarked,
                onPressed: () => setState(() => _onlyMarked = !_onlyMarked),
                icon: _onlyMarked ? Icons.bookmark : Icons.bookmark_border,
              ),
              const SizedBox(width: 2),
              AkIconButton(
                tooltip: '新建幕',
                size: AkControlSize.xs,
                iconSize: 16,
                onPressed: () =>
                    widget.onSceneAction(widget.activeScene, 'add'),
                icon: Icons.create_new_folder_outlined,
              ),
            ],
          ),
        ),
        const AkDivider(),
        Expanded(
          child: AkContextMenuRegion<String>(
            key: const ValueKey('tree-empty-context'),
            enableLongPress: true,
            itemBuilder: (_, _) => [
              const AkMenuEntry.header('作品结构树'),
              const AkMenuEntry(
                value: 'add_scene',
                label: '新建幕',
                icon: Icons.create_new_folder_outlined,
              ),
              const AkMenuEntry(
                value: 'expand_all',
                label: '展开全部幕',
                icon: Icons.unfold_more,
              ),
              const AkMenuEntry(
                value: 'collapse_all',
                label: '折叠全部幕',
                icon: Icons.unfold_less,
              ),
              const AkMenuEntry.divider(),
              const AkMenuEntry(
                value: 'search',
                label: '全局搜索',
                icon: Icons.search,
              ),
            ],
            onSelected: (action) {
              switch (action) {
                case 'add_scene':
                  widget.onSceneAction(widget.activeScene, 'add');
                case 'expand_all':
                  setState(() {
                    for (var i = 0; i < widget.project.scenes.length; i++) {
                      _expansion[i] = true;
                    }
                  });
                case 'collapse_all':
                  setState(() {
                    for (var i = 0; i < widget.project.scenes.length; i++) {
                      _expansion[i] = false;
                    }
                  });
                case 'search':
                  widget.onOpenSearch();
              }
            },
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 4),
              itemCount: rows.length,
              itemBuilder: (context, index) {
                final (si, bi) = rows[index];
                return KeyedSubtree(
                  key: ValueKey((si, bi)),
                  child: bi < 0
                      ? _buildSceneNode(context, si, c)
                      : _buildBeatNode(context, si, bi, c),
                );
              },
            ),
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: c.borderSubtle)),
          ),
          child: Text(
            '约 ${formatEstimatedDuration(widget.project.estimatedSeconds)} · ${widget.issues.length} 警告',
            style: AkTypography.tabular.copyWith(
              fontSize: AkTypography.overline,
              color: c.fgMuted,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSceneNode(BuildContext context, int si, AkSemantic c) {
    final scene = widget.project.scenes[si];
    final collapsed = !_expanded(si);
    final sceneWarnings = _sceneWarnings[si] ?? 0;
    final markerColor = AkMarkerColors.resolve(scene.marker.color, c);

    return AkContextMenuRegion<String>(
      key: ValueKey(('tree-scene', si)),
      behavior: HitTestBehavior.opaque,
      enableLongPress: true,
      itemBuilder: (_, _) => [
        AkMenuEntry.header(scene.title),
        const AkMenuEntry(
          value: 'add_beat',
          label: '新建分镜',
          icon: Icons.add,
        ),
        const AkMenuEntry(
          value: 'rename',
          label: '重命名幕',
          icon: Icons.edit_outlined,
        ),
        const AkMenuEntry(
          value: 'duplicate',
          label: '复制本幕',
          icon: Icons.copy_all,
        ),
        const AkMenuEntry(
          value: 'mark',
          label: '标记与备注',
          icon: Icons.bookmark_outline,
        ),
        AkMenuEntry(
          value: 'up',
          enabled: si > 0,
          label: '上移幕',
          icon: Icons.arrow_upward,
        ),
        AkMenuEntry(
          value: 'down',
          enabled: si + 1 < widget.project.scenes.length,
          label: '下移幕',
          icon: Icons.arrow_downward,
        ),
        const AkMenuEntry.divider(),
        AkMenuEntry(
          value: collapsed ? 'expand_this' : 'collapse_this',
          label: collapsed ? '展开本幕' : '折叠本幕',
          icon: collapsed ? Icons.expand_more : Icons.chevron_right,
        ),
        const AkMenuEntry(
          value: 'expand_all',
          label: '展开全部幕',
          icon: Icons.unfold_more,
        ),
        const AkMenuEntry(
          value: 'collapse_all',
          label: '折叠全部幕',
          icon: Icons.unfold_less,
        ),
        const AkMenuEntry.divider(),
        AkMenuEntry(
          value: 'delete',
          enabled: widget.project.scenes.length > 1,
          danger: true,
          label: '删除幕',
          icon: Icons.delete_outline,
        ),
      ],
      onSelected: (action) {
        switch (action) {
          case 'mark':
            widget.onMarkScene(si);
          case 'expand_this':
            setState(() => _expansion[si] = true);
          case 'collapse_this':
            setState(() => _expansion[si] = false);
          case 'expand_all':
            setState(() {
              for (var i = 0; i < widget.project.scenes.length; i++) {
                _expansion[i] = true;
              }
            });
          case 'collapse_all':
            setState(() {
              for (var i = 0; i < widget.project.scenes.length; i++) {
                _expansion[i] = false;
              }
            });
          default:
            widget.onSceneAction(si, action);
        }
      },
      child: _SceneDropTarget(
        beatCount: scene.beats.length,
        onAcceptBeat: (from, beatIndex) =>
            widget.onMoveBeat(from, si, beatIndex),
        builder: (context, hovered, dropAtTop) => Container(
          decoration: BoxDecoration(
            color: hovered ? c.accentSubtle : null,
            border: hovered
                ? Border(
                    top: dropAtTop
                        ? BorderSide(color: c.accent, width: 2)
                        : BorderSide.none,
                    bottom: !dropAtTop
                        ? BorderSide(color: c.accent, width: 2)
                        : BorderSide.none,
                  )
                : null,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          child: Row(
            children: [
              AkIconButton(
                size: AkControlSize.xs,
                iconSize: 16,
                onPressed: () => setState(() {
                  _expansion[si] = collapsed;
                }),
                icon: collapsed ? Icons.chevron_right : Icons.expand_more,
              ),
              Container(
                width: 8,
                height: 8,
                margin: const EdgeInsets.only(right: 5),
                decoration: BoxDecoration(
                  color: markerColor,
                  shape: BoxShape.circle,
                ),
              ),
              Expanded(
                child: InkWell(
                  onTap: () => widget.onSelectBeat(si, 0),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 4,
                      horizontal: 2,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          scene.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: AkTypography.sans,
                            fontSize: AkTypography.sm,
                            fontWeight: si == widget.activeScene
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: c.fg,
                          ),
                        ),
                        Text(
                          '${scene.beats.length} 镜 · ${formatEstimatedDuration(scene.estimatedSeconds)}'
                          '${sceneWarnings > 0 ? ' · !$sceneWarnings' : ''}',
                          style: AkTypography.tabular.copyWith(
                            fontSize: 10,
                            color: c.fgMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBeatNode(BuildContext context, int si, int bi, AkSemantic c) {
    final scene = widget.project.scenes[si];
    final beat = scene.beats[bi];
    final selected = si == widget.activeScene && bi == widget.activeBeat;
    final warnings = _beatWarnings[(si, bi)] ?? 0;
    final markerColor = AkMarkerColors.resolve(beat.marker.color, c);
    final ref = (scene: si, beat: bi);

    final row = Container(
      key: ValueKey(('tree-beat', si, bi)),
      decoration: BoxDecoration(
        color: selected ? c.accentSubtle : null,
        border: Border(
          left: BorderSide(
            color: selected ? c.accent : Colors.transparent,
            width: 2,
          ),
        ),
      ),
      padding: const EdgeInsets.only(left: 22, right: 8, top: 2, bottom: 2),
      child: Row(
        children: [
          Container(
            width: 7,
            height: 7,
            margin: const EdgeInsets.only(right: 5),
            decoration: BoxDecoration(
              color: markerColor,
              shape: BoxShape.circle,
            ),
          ),
          Expanded(
            child: InkWell(
              onTap: () => widget.onSelectBeat(si, bi),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      beat.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.sm,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: selected ? c.accent : c.fg,
                      ),
                    ),
                    Text(
                      '${beat.commands.length} 条 · ${formatEstimatedDuration(beat.estimatedSeconds)}'
                      '${warnings > 0 ? ' · !$warnings' : ''}',
                      style: AkTypography.tabular.copyWith(
                        fontSize: 10,
                        color: warnings > 0 ? c.danger : c.fgMuted,
                      ),
                    ),
                    if (beat.marker.note.trim().isNotEmpty)
                      Text(
                        beat.marker.note.trim().characters.take(200).toString(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: AkTypography.sans,
                          fontSize: 10,
                          color: markerColor,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );

    return AkContextMenuRegion<String>(
      behavior: HitTestBehavior.opaque,
      enableLongPress: true,
      itemBuilder: (_, _) => [
        AkMenuEntry.header(beat.title),
        const AkMenuEntry(
          value: 'add',
          label: '在此后插入分镜',
          icon: Icons.post_add,
        ),
        if (widget.onPreviewFromBeat != null)
          const AkMenuEntry(
            value: 'preview',
            label: '从本镜全屏试播',
            icon: Icons.play_arrow,
          ),
        const AkMenuEntry(
          value: 'rename',
          label: '重命名分镜',
          icon: Icons.edit_outlined,
        ),
        const AkMenuEntry(
          value: 'duplicate',
          label: '复制分镜',
          icon: Icons.copy,
        ),
        const AkMenuEntry(
          value: 'mark',
          label: '标记与备注',
          icon: Icons.bookmark_outline,
        ),
        AkMenuEntry(
          value: 'up',
          enabled: bi > 0,
          label: '上移分镜',
          icon: Icons.arrow_upward,
        ),
        AkMenuEntry(
          value: 'down',
          enabled: bi + 1 < scene.beats.length,
          label: '下移分镜',
          icon: Icons.arrow_downward,
        ),
        const AkMenuEntry.divider(),
        AkMenuEntry(
          value: 'delete',
          enabled: scene.beats.length > 1,
          danger: true,
          label: '删除分镜',
          icon: Icons.delete_outline,
        ),
      ],
      onSelected: (action) {
        if (action == 'mark') {
          widget.onMarkBeat(si, bi);
        } else if (action == 'preview') {
          widget.onPreviewFromBeat?.call(si, bi);
        } else {
          widget.onBeatAction(si, bi, action);
        }
      },
      child: DragTarget<({int scene, int beat})>(
        onWillAcceptWithDetails: (d) => d.data != ref,
        onAcceptWithDetails: (d) => widget.onMoveBeat(d.data, si, bi),
        builder: (context, candidate, _) => Draggable<({int scene, int beat})>(
          data: ref,
          feedback: Material(
            color: c.bgSurface,
            elevation: 4,
            borderRadius: AkRadius.none,
            child: Container(
              width: 190,
              decoration: BoxDecoration(
                border: Border.all(color: c.accent),
                borderRadius: AkRadius.none,
              ),
              child: row,
            ),
          ),
          childWhenDragging: Opacity(opacity: 0.4, child: row),
          child: Container(
            decoration: candidate.isNotEmpty
                ? BoxDecoration(
                    border: Border(top: BorderSide(color: c.accent, width: 2)),
                  )
                : null,
            child: row,
          ),
        ),
      ),
    );
  }
}

/// 标记颜色 + 备注弹窗（P1-4）。
Future<({bool clear, EditorMarker? marker})?> showMarkerDialog(
  BuildContext context, {
  required String targetTitle,
  EditorMarker? initial,
}) async {
  var selectedColor = initial?.color ?? 'cyan';
  final noteController = TextEditingController(text: initial?.note ?? '');
  final result = await showAkDialog<({bool clear, EditorMarker? marker})>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (context, setState) {
        final c = AkControlTheme.colorsOf(context);
        final markers = AkMarkerColors.all(c);
        return AkDialog(
          title: '标记 · $targetTitle',
          size: AkDialogSize.sm,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final entry in markers.entries)
                    _MarkerColorChip(
                      color: entry.value,
                      label: editorMarkerLabels[entry.key] ?? entry.key,
                      selected: selectedColor == entry.key,
                      onTap: () => setState(() => selectedColor = entry.key),
                    ),
                ],
              ),
              const SizedBox(height: AkSpacing.s3),
              AkInput(
                controller: noteController,
                labelText: '备注（可选）',
                hintText: '例如：待补配音 / 需复查台词',
                onChanged: (value) {
                  if (value.length > 200) {
                    noteController.text = value.substring(0, 200);
                    noteController.selection = TextSelection.collapsed(
                      offset: noteController.text.length,
                    );
                  }
                },
              ),
            ],
          ),
          actions: [
            if (initial != null)
              AkButton(
                onPressed: () =>
                    Navigator.pop(dialog, (clear: true, marker: null)),
                label: '清除标记',
                variant: AkButtonVariant.ghost,
                size: AkControlSize.sm,
              ),
            AkButton(
              onPressed: () => Navigator.pop(dialog),
              label: '取消',
              variant: AkButtonVariant.ghost,
              size: AkControlSize.sm,
            ),
            AkButton(
              onPressed: () => Navigator.pop(dialog, (
                clear: false,
                marker: EditorMarker(
                  color: selectedColor,
                  note: noteController.text.trim(),
                ),
              )),
              label: '保存标记',
              variant: AkButtonVariant.primary,
              size: AkControlSize.sm,
            ),
          ],
        );
      },
    ),
  );
  noteController.dispose();
  return result;
}

class _MarkerColorChip extends StatelessWidget {
  const _MarkerColorChip({
    required this.color,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final Color color;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: AkSizing.chipHeight),
            padding: const EdgeInsets.symmetric(horizontal: 9),
            decoration: BoxDecoration(
              color: selected ? c.accentSubtle : c.bgSurface2,
              border: Border.all(color: selected ? c.accent : c.borderStrong),
              borderRadius: AkRadius.none,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.sm,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? c.accent : c.fgSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 幕节点拖拽接收器：按垂直落点区分插入到幕首（beatIndex=0）或幕尾（beatIndex=beatCount）（S-09）。
class _SceneDropTarget extends StatefulWidget {
  const _SceneDropTarget({
    required this.beatCount,
    required this.onAcceptBeat,
    required this.builder,
  });

  final int beatCount;
  final void Function(({int scene, int beat}) from, int beatIndex) onAcceptBeat;
  final Widget Function(BuildContext context, bool hovered, bool dropAtTop)
  builder;

  @override
  State<_SceneDropTarget> createState() => _SceneDropTargetState();
}

class _SceneDropTargetState extends State<_SceneDropTarget> {
  bool _dropAtTop = false;

  void _updateDropEdge(Offset globalOffset) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || box.size.height <= 0) return;
    final local = box.globalToLocal(globalOffset);
    final atTop = local.dy < box.size.height / 2;
    if (atTop != _dropAtTop) {
      setState(() => _dropAtTop = atTop);
    }
  }

  @override
  Widget build(BuildContext context) {
    return DragTarget<({int scene, int beat})>(
      onMove: (details) => _updateDropEdge(details.offset),
      onLeave: (_) {
        if (_dropAtTop) setState(() => _dropAtTop = false);
      },
      onAcceptWithDetails: (details) {
        _updateDropEdge(details.offset);
        final targetIndex = _dropAtTop ? 0 : widget.beatCount;
        widget.onAcceptBeat(details.data, targetIndex);
      },
      builder: (context, candidate, _) =>
          widget.builder(context, candidate.isNotEmpty, _dropAtTop),
    );
  }
}

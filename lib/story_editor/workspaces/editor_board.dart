import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';

import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

/// 编排台卡片缩放档位（P1-1）。
enum BoardCardSize { small, medium, large }

/// 编排台筛选条件（P1-1）。
enum BoardFilter { all, warnings, marked }

/// 分镜卡片定位引用。
typedef BeatRef = ({int scene, int beat});

/// 单个分镜继承前序视觉状态后的缩略图摘要。
class _BeatVisualSummary {
  const _BeatVisualSummary({
    required this.backgroundKey,
    required this.cgKey,
    required this.characters,
    required this.focusedSlots,
    required this.headline,
    required this.blockerAlpha,
    required this.blockerColor,
  });

  final String backgroundKey;
  final String cgKey;
  final Map<String, String> characters;
  final Set<String> focusedSlots;
  final String headline;
  final double blockerAlpha;
  final Color blockerColor;

  int get characterCount => characters.length;
}

/// 编排台：故事板卡片墙（P1-1）与移动端轻分镜切换。
class EditorBoardView extends StatefulWidget {
  const EditorBoardView({
    super.key,
    required this.project,
    required this.activeScene,
    required this.activeBeat,
    required this.issues,
    required this.compact,
    this.resources,
    required this.onOpenBeat,
    this.onPreviewBeat,
    this.affectedBeats = const {},
    required this.onAddBeat,
    required this.onInsertBeatAfter,
    required this.onDuplicateBeats,
    required this.onDeleteBeats,
    required this.onMoveBeat,
    required this.onMarkBeat,
    this.onRenameBeat,
    this.onPreviewFromBeat,
    this.onBatchMarkBeats,
    this.onMoveBeatsToScene,
    this.onSceneAction,
    this.onMarkScene,
  });

  final EditorProject project;
  final int activeScene;
  final int activeBeat;
  final List<EditorIssue> issues;
  final bool compact;
  final EditorPreviewResources? resources;
  final void Function(int scene, int beat) onOpenBeat;
  final void Function(int scene, int beat)? onPreviewBeat;
  final Set<BeatRef> affectedBeats;
  final void Function(int scene) onAddBeat;
  final void Function(int scene, int beat) onInsertBeatAfter;
  final void Function(List<BeatRef> refs) onDuplicateBeats;
  final void Function(List<BeatRef> refs) onDeleteBeats;
  final void Function(BeatRef from, int toScene, int toBeat) onMoveBeat;
  final void Function(int scene, int beat) onMarkBeat;
  final void Function(int scene, int beat)? onRenameBeat;
  final void Function(int scene, int beat)? onPreviewFromBeat;
  final void Function(List<BeatRef> refs)? onBatchMarkBeats;
  final void Function(List<BeatRef> refs, int targetScene)? onMoveBeatsToScene;
  final void Function(int scene, String action)? onSceneAction;
  final void Function(int scene)? onMarkScene;

  @override
  State<EditorBoardView> createState() => _EditorBoardViewState();
}

class _EditorBoardViewState extends State<EditorBoardView> {
  BoardCardSize _cardSize = BoardCardSize.medium;
  BoardFilter _filter = BoardFilter.all;
  final Set<BeatRef> _selected = {};
  EditorProject? _visualProject;
  List<List<_BeatVisualSummary>> _visualSummaries = const [];
  static String _normalizeSlot(String raw) =>
      switch (raw.trim().toLowerCase()) {
        'l' || 'left' => 'l',
        'm' || 'middle' || 'center' => 'm',
        'r' || 'right' => 'r',
        _ => '',
      };

  static Set<String> _parseFocusSlots(String raw) {
    final value = raw.trim().toLowerCase();
    if (value.isEmpty || value == 'all') return const {'l', 'm', 'r'};
    return {
      for (final part in value.split(','))
        if (_normalizeSlot(part).isNotEmpty) _normalizeSlot(part),
    };
  }

  static String _firstGroupImage(String group) => group
      .split('/')
      .map((s) => s.trim())
      .firstWhere((s) => s.isNotEmpty, orElse: () => '');

  List<List<_BeatVisualSummary>> _visualsForProject() {
    if (identical(_visualProject, widget.project)) return _visualSummaries;

    var backgroundKey = '';
    var cgKey = '';
    var characters = const <String, String>{};
    var focusedSlots = const <String>{'l', 'm', 'r'};
    var blockerAlpha = 0.0;
    var blockerColor = Colors.black;
    final scenes = <List<_BeatVisualSummary>>[];
    for (final scene in widget.project.scenes) {
      final summaries = <_BeatVisualSummary>[];
      for (final beat in scene.beats) {
        var headline = beat.leadLine;
        for (final command in beat.commands) {
          switch (command.tag) {
            case 'background':
              backgroundKey = command.value('image').trim();
            case 'image':
              cgKey = command.value('image').trim();
            case 'largebg' || 'gridbg' || 'verticalbg':
              backgroundKey = _firstGroupImage(command.value('imagegroup'));
            case 'largeimg':
              final raw = command.value('cggroup').isNotEmpty
                  ? command.value('cggroup')
                  : command.value('imagegroup');
              cgKey = _firstGroupImage(raw);
            case 'charslot':
              final rawSlot = command.value('slot').trim();
              final name = command.value('name').trim();
              if (rawSlot.isEmpty && name.isEmpty) {
                if (characters.isNotEmpty) characters = const {};
              } else {
                final slot = _normalizeSlot(rawSlot);
                if (slot.isNotEmpty) {
                  focusedSlots = _parseFocusSlots(command.value('focus'));
                  if (name == 'char_empty') {
                    if (characters.containsKey(slot)) {
                      characters = Map.unmodifiable(
                        {...characters}..remove(slot),
                      );
                    }
                  } else if (name.isNotEmpty && characters[slot] != name) {
                    characters = Map.unmodifiable({...characters, slot: name});
                  }
                }
              }
            case 'character':
              final first = command.value('name').trim();
              final second = command.value('name2').trim();
              if (first.isEmpty && second.isEmpty) {
                if (characters.isNotEmpty) characters = const {};
              } else {
                final next = <String, String>{...characters};
                if (second.isEmpty) {
                  next.removeWhere((k, _) => k != 'm');
                  if (first.isEmpty) {
                    next.remove('m');
                  } else {
                    next['m'] = first;
                  }
                } else {
                  next.remove('m');
                  next['l'] = first;
                  next['r'] = second;
                }
                final focus = int.tryParse(command.value('focus')) ?? 0;
                focusedSlots = switch (focus) {
                  1 => second.isEmpty ? const {'m'} : const {'l'},
                  2 => const {'r'},
                  3 => const <String>{},
                  _ => const {'l', 'm', 'r'},
                };
                characters = Map.unmodifiable(next);
              }
            case 'blocker':
              blockerAlpha = command.args.containsKey('a')
                  ? (double.tryParse(command.value('a')) ?? 1.0).clamp(0.0, 1.0)
                  : 1.0;
              double channel(String key, double fallback) =>
                  command.args.containsKey(key)
                  ? (double.tryParse(command.value(key)) ?? fallback).clamp(
                      0.0,
                      1.0,
                    )
                  : fallback;
              blockerColor = Color.from(
                alpha: 1.0,
                red: channel('r', 0),
                green: channel('g', 0),
                blue: channel('b', 0),
              );
            case 'subtitle':
              if (headline.isEmpty) headline = command.value('text');
          }
        }
        summaries.add(
          _BeatVisualSummary(
            backgroundKey: backgroundKey,
            cgKey: cgKey,
            characters: characters,
            focusedSlots: focusedSlots,
            headline: headline,
            blockerAlpha: blockerAlpha.clamp(0.0, 0.85),
            blockerColor: blockerColor,
          ),
        );
      }
      scenes.add(summaries);
    }
    _visualProject = widget.project;
    _visualSummaries = scenes;
    return scenes;
  }

  List<List<_BeatVisualSummary>> get _visuals => _visualsForProject();
  List<EditorIssue>? _warningIssues;
  final Map<BeatRef, int> _warningCounts = {};

  // P1-1 框选批量：鼠标在卡片墙空白处拖出矩形选区。
  static const double _marqueeSlop = 4.0;
  final _scroll = ScrollController();
  static const _padding = 14.0,
      _gap = 12.0,
      _header = 40.0,
      _height = 188.0,
      _footer = 18.0;
  List<List<int>> _visible = const [];
  double _gridWidth = 0;
  int get _columns =>
      ((_gridWidth + _gap) / (_cardWidth + _gap)).floor().clamp(1, 10000);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  final GlobalKey _boardAreaKey = GlobalKey();
  final GlobalKey _scrollbarKey = GlobalKey();
  int? _marqueePointer;
  Offset? _marqueeOrigin;
  Offset? _marqueeCurrent;
  Rect? _marquee;
  bool _marqueeAdditive = false;
  Set<BeatRef> _marqueeBase = const {};

  int _warningsFor(int sceneIndex, int beatIndex) {
    if (!identical(_warningIssues, widget.issues)) {
      _warningIssues = widget.issues;
      _warningCounts.clear();
      for (final issue in widget.issues) {
        final scene = issue.sceneIndex;
        final beat = issue.beatIndex;
        if (scene >= 0 && beat >= 0) {
          final ref = (scene: scene, beat: beat);
          _warningCounts[ref] = (_warningCounts[ref] ?? 0) + 1;
        }
      }
    }
    return _warningCounts[(scene: sceneIndex, beat: beatIndex)] ?? 0;
  }

  bool _matchesFilter(int sceneIndex, int beatIndex) {
    final beat = widget.project.scenes[sceneIndex].beats[beatIndex];
    return switch (_filter) {
      BoardFilter.all => true,
      BoardFilter.warnings => _warningsFor(sceneIndex, beatIndex) > 0,
      BoardFilter.marked => beat.marker.isNotEmpty,
    };
  }

  double get _cardWidth => switch (_cardSize) {
    BoardCardSize.small => 188,
    BoardCardSize.medium => 244,
    BoardCardSize.large => 312,
  };

  void _toggleSelect(BeatRef ref) {
    setState(() {
      if (!_selected.remove(ref)) {
        _selected.add(ref);
      }
    });
  }

  Iterable<BeatRef> _intersections(Rect rect) sync* {
    final box = _boardAreaKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !_scroll.hasClients) return;
    final query = Rect.fromPoints(
      box.globalToLocal(rect.topLeft),
      box.globalToLocal(rect.bottomRight),
    ).shift(Offset(-_padding, _scroll.offset - _padding));
    final columns = _columns;
    final width = (_gridWidth - (columns - 1) * _gap) / columns;
    var top = 0.0;
    for (final (si, beats) in _visible.indexed) {
      top += _header;
      final count = beats.length + 1;
      final rows = (count + columns - 1) ~/ columns;
      if (top > query.bottom) break;
      const stride = _height + _gap;
      final first = ((query.top - top) / stride).floor().clamp(0, rows);
      final last = ((query.bottom - top) / stride).floor().clamp(-1, rows - 1);
      for (var row = first; row <= last; row++) {
        for (var col = 0; col < columns; col++) {
          final i = row * columns + col;
          if (i >= count) break;
          final cell = Rect.fromLTWH(
            col * (width + _gap),
            top + row * stride,
            width,
            _height,
          );
          if (cell.overlaps(query) ||
              (query.isEmpty && cell.contains(query.topLeft))) {
            yield (scene: si, beat: i == beats.length ? -1 : beats[i]);
          }
        }
      }
      top += rows * stride - _gap + _footer;
    }
  }

  bool _isOnScrollbar(Offset globalPosition) {
    if (!_scroll.hasClients || _scroll.position.maxScrollExtent <= 0) {
      return false;
    }
    final root = _scrollbarKey.currentContext?.findRenderObject();
    if (root == null) return false;
    RenderCustomPaint? target;
    void findPainter(RenderObject node) {
      if (target != null) return;
      if (node is RenderCustomPaint &&
          node.foregroundPainter is ScrollbarPainter) {
        target = node;
        return;
      }
      node.visitChildren(findPainter);
    }

    findPainter(root);
    final box = target;
    if (box == null || !box.hasSize) return false;
    final local = box.globalToLocal(globalPosition);
    if (local.dx >= box.size.width - _padding) return true;
    final painter = box.foregroundPainter! as ScrollbarPainter;
    return painter.hitTestInteractive(
      local,
      PointerDeviceKind.mouse,
      forHover: true,
    );
  }

  void _cancelMarquee() {
    if (_marqueePointer == null) return;
    final base = _marqueeBase;
    final hadMarquee = _marquee != null;
    _resetMarqueeTracking();
    if (!hadMarquee) return;
    setState(() {
      _marquee = null;
      _selected
        ..clear()
        ..addAll(base);
    });
  }

  void _onBoardPointerDown(PointerDownEvent event) {
    if (_marqueePointer != null) return;
    // 仅鼠标左键框选；触摸/触控笔不在框选范围（触控笔在默认 dragDevices
    // 内，同时框选会与列表滚动冲突，且移动端本就无多选）。
    if (event.kind != PointerDeviceKind.mouse) return;
    if ((event.buttons & kPrimaryButton) == 0) return;
    if (_isOnScrollbar(event.position)) return;
    if (_intersections(Rect.fromPoints(event.position, event.position))
        .isNotEmpty) {
      return;
    }
    _marqueePointer = event.pointer;
    _marqueeOrigin = event.position;
    _marqueeCurrent = event.position;
    _marqueeAdditive = HardwareKeyboard.instance.isControlPressed;
    // 始终保存框选前的完整选择：取消框选时恢复原选择，
    // Ctrl 追加与否在选区同步时再决定。
    _marqueeBase = {..._selected};
  }

  void _onBoardPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) _cancelMarquee();
  }

  bool _onBoardScrollNotification(ScrollNotification notification) {
    if (_marqueePointer == null) return false;
    if (notification is ScrollStartNotification ||
        (notification is ScrollUpdateNotification &&
            (notification.dragDetails != null ||
                (notification.scrollDelta?.abs() ?? 0) > 0))) {
      _cancelMarquee();
    }
    return false;
  }

  void _onBoardPointerMove(PointerMoveEvent event) {
    if (event.pointer != _marqueePointer) return;
    _marqueeCurrent = event.position;
    if (_marquee == null &&
        (_marqueeCurrent! - _marqueeOrigin!).distance <= _marqueeSlop) {
      return;
    }
    setState(_syncMarqueeSelection);
  }

  /// 以拖拽矩形实时覆盖卡片更新选择集；Ctrl 按住时在原选择上追加。
  void _syncMarqueeSelection() {
    final rect = Rect.fromPoints(_marqueeOrigin!, _marqueeCurrent!);
    _marquee = rect;
    _selected
      ..clear()
      ..addAll(_marqueeAdditive ? _marqueeBase : const {});
    _selected.addAll(_intersections(rect).where((ref) => ref.beat >= 0));
  }

  void _onBoardPointerUp(PointerUpEvent event) {
    if (event.pointer != _marqueePointer) return;
    final wasMarquee = _marquee != null;
    final additive = _marqueeAdditive;
    _resetMarqueeTracking();
    setState(() {
      _marquee = null;
      // 未拖出矩形：视作点击空白处，清除已有选择。
      if (!wasMarquee && !additive) _selected.clear();
    });
  }

  void _onBoardPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _marqueePointer) return;
    final base = _marqueeBase;
    _resetMarqueeTracking();
    setState(() {
      _marquee = null;
      _selected
        ..clear()
        ..addAll(base);
    });
  }

  void _resetMarqueeTracking() {
    _marqueePointer = null;
    _marqueeOrigin = null;
    _marqueeCurrent = null;
    _marqueeAdditive = false;
    _marqueeBase = const {};
  }

  /// 框选矩形覆盖层（全局坐标 → 卡片墙本地坐标）。
  Widget _marqueeOverlay() {
    final rect = _marquee;
    final box = _boardAreaKey.currentContext?.findRenderObject();
    if (rect == null || box is! RenderBox || !box.attached || !box.hasSize) {
      return const SizedBox.shrink();
    }
    final c = AkControlTheme.colorsOf(context);
    return Positioned.fromRect(
      rect: Rect.fromPoints(
        box.globalToLocal(rect.topLeft),
        box.globalToLocal(rect.bottomRight),
      ),
      child: IgnorePointer(
        child: Container(
          key: const ValueKey('board-marquee'),
          decoration: BoxDecoration(
            color: c.accentSubtle,
            border: Border.all(color: c.accent),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 清理因删除导致的失效选择与对应 key。
    _selected.removeWhere(
      (r) =>
          r.scene >= widget.project.scenes.length ||
          r.beat >= widget.project.scenes[r.scene].beats.length,
    );

    if (widget.compact) {
      return _buildMobileSwitcher(context);
    }
    return _buildDesktopBoard(context);
  }

  Future<void> _pickMoveTargetScene(List<BeatRef> refs) async {
    if (refs.isEmpty || widget.onMoveBeatsToScene == null) return;
    final picked = await showAkDialog<int>(
      context: context,
      builder: (dialog) => AkDialog(
        title: '移动 ${refs.length} 个分镜至指定幕',
        size: AkDialogSize.sm,
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 320),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (si, scene) in widget.project.scenes.indexed)
                  AkListItem(
                    dense: true,
                    showBottomBorder: true,
                    title: Text(scene.title),
                    subtitle: Text('${scene.beats.length} 个分镜'),
                    onTap: () => Navigator.pop(dialog, si),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          AkButton(
            variant: AkButtonVariant.ghost,
            size: AkControlSize.sm,
            onPressed: () => Navigator.pop(dialog),
            label: '取消',
          ),
        ],
      ),
    );
    if (!mounted || picked == null) return;
    widget.onMoveBeatsToScene!(refs, picked);
    setState(_selected.clear);
  }

  /// 移动端轻量化分镜切换：不做多选批量，点击卡片直回演出台，长按呼出操作抽屉。
  Widget _buildMobileSwitcher(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        const AkNotice(
          text: '轻分镜列表：点击条目回到演出台，长按条目可管理分镜；多选批量与剧本表格请用桌面端。',
          tone: AkNoticeTone.info,
        ),
        const SizedBox(height: 12),
        for (var si = 0; si < widget.project.scenes.length; si++) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  '${widget.project.scenes[si].title} · ${widget.project.scenes[si].beats.length} 镜',
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.base,
                    fontWeight: FontWeight.w700,
                    color: c.fg,
                  ),
                ),
              ),
              AkButton(
                variant: AkButtonVariant.ghost,
                size: AkControlSize.sm,
                onPressed: () => widget.onAddBeat(si),
                icon: Icons.add,
                label: '新建分镜',
              ),
            ],
          ),
          const SizedBox(height: 6),
          for (var bi = 0; bi < widget.project.scenes[si].beats.length; bi++)
            AkContextMenuRegion<String>(
              enableLongPress: true,
              mobileSheetTitle:
                  widget.project.scenes[si].beats[bi].title.trim().isEmpty
                  ? '未命名分镜'
                  : widget.project.scenes[si].beats[bi].title,
              itemBuilder: (_, _) => [
                const AkMenuEntry(
                  value: 'open',
                  label: '在演出台打开',
                  icon: Icons.open_in_new,
                ),
                const AkMenuEntry(
                  value: 'insert_after',
                  label: '在此后插入分镜',
                  icon: Icons.post_add,
                ),
                const AkMenuEntry(
                  value: 'duplicate',
                  label: '从此派生副本',
                  icon: Icons.copy,
                ),
                if (widget.onRenameBeat != null)
                  const AkMenuEntry(
                    value: 'rename',
                    label: '重命名分镜',
                    icon: Icons.edit_outlined,
                  ),
                const AkMenuEntry(
                  value: 'mark',
                  label: '设置标记与备注',
                  icon: Icons.bookmark_outline,
                ),
                const AkMenuEntry.divider(),
                AkMenuEntry(
                  value: 'delete',
                  label: '删除分镜',
                  icon: Icons.delete_outline,
                  danger: true,
                  enabled: widget.project.scenes[si].beats.length > 1,
                ),
              ],
              onSelected: (action) {
                final ref = (scene: si, beat: bi);
                switch (action) {
                  case 'open':
                    widget.onOpenBeat(si, bi);
                  case 'insert_after':
                    widget.onInsertBeatAfter(si, bi);
                  case 'duplicate':
                    widget.onDuplicateBeats([ref]);
                  case 'rename':
                    widget.onRenameBeat?.call(si, bi);
                  case 'mark':
                    widget.onMarkBeat(si, bi);
                  case 'delete':
                    widget.onDeleteBeats([ref]);
                }
              },
              child: AkListItem(
                key: ValueKey(('mobile-beat', si, bi)),
                selected: si == widget.activeScene && bi == widget.activeBeat,
                showBottomBorder: true,
                leading: Container(
                  width: 26,
                  height: 26,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: c.bgSurface2,
                    border: Border.all(color: c.border),
                  ),
                  child: Text(
                    '${bi + 1}',
                    style: AkTypography.tacticalCode.copyWith(
                      fontSize: 11,
                      color: c.fgSecondary,
                    ),
                  ),
                ),
                title: Text(
                  widget.project.scenes[si].beats[bi].title.trim().isEmpty
                      ? '未命名分镜'
                      : widget.project.scenes[si].beats[bi].title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  widget.project.scenes[si].beats[bi].leadLine.isEmpty
                      ? '${widget.project.scenes[si].beats[bi].commands.length} 条指令'
                      : widget.project.scenes[si].beats[bi].leadLine,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: si == widget.activeScene && bi == widget.activeBeat
                    ? Icon(Icons.play_arrow, size: 20, color: c.accent)
                    : null,
                onTap: () => widget.onOpenBeat(si, bi),
              ),
            ),
          const SizedBox(height: 14),
        ],
      ],
    );
  }

  Widget _buildDesktopBoard(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final totalBeats = widget.project.beatCount;
    final totalDuration = formatEstimatedDuration(
      widget.project.estimatedSeconds,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 编排台工具栏（单行横向滚动，避免框选增减选中数量时工具栏折行跳动卡片位置）
        Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: c.bgSurface,
            border: Border(bottom: BorderSide(color: c.borderSubtle)),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              spacing: 6,
              children: [
                Text(
                  '编排台 · 故事板',
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.sm,
                    fontWeight: FontWeight.w700,
                    color: c.fg,
                  ),
                ),
                AkSegmentedControl<BoardFilter>(
                  segments: const [
                    AkSegment(value: BoardFilter.all, label: '全部'),
                    AkSegment(value: BoardFilter.warnings, label: '有警告'),
                    AkSegment(value: BoardFilter.marked, label: '有标记'),
                  ],
                  selected: _filter,
                  onChanged: (v) => setState(() => _filter = v),
                ),
                AkSegmentedControl<BoardCardSize>(
                  segments: const [
                    AkSegment(value: BoardCardSize.small, label: '小卡'),
                    AkSegment(value: BoardCardSize.medium, label: '中卡'),
                    AkSegment(value: BoardCardSize.large, label: '大卡'),
                  ],
                  selected: _cardSize,
                  onChanged: (v) => setState(() => _cardSize = v),
                ),
                AkButton(
                  variant: AkButtonVariant.standard,
                  size: AkControlSize.sm,
                  onPressed: () => widget.onAddBeat(widget.activeScene),
                  icon: Icons.add,
                  label: '新建分镜',
                ),
                if (_selected.isNotEmpty)
                  AkTag('已选 ${_selected.length} 镜', tone: AkTagTone.accentSoft),
              ],
            ),
          ),
        ),
        // 按幕分组的卡片墙；Scrollbar 置于框选 Listener 外层，避免右侧滚动条拖动触发框选。
        Expanded(
          child: AkContextMenuRegion<String>(
            key: const ValueKey('board-empty-context'),
            enableLongPress: true,
            itemBuilder: (_, _) {
              final visibleRefs = [
                for (final (si, beats) in _visible.indexed)
                  for (final bi in beats) (scene: si, beat: bi),
              ];
              return [
                const AkMenuEntry.header('编排台 · 故事板'),
                const AkMenuEntry(
                  value: 'add_beat',
                  label: '新建分镜（当前幕）',
                  icon: Icons.add,
                ),
                if (widget.onSceneAction != null)
                  const AkMenuEntry(
                    value: 'add_scene',
                    label: '新建幕',
                    icon: Icons.create_new_folder_outlined,
                  ),
                const AkMenuEntry.divider(),
                AkMenuEntry(
                  value: 'select_all',
                  label: '全选当前筛选分镜',
                  icon: Icons.select_all,
                  enabled: visibleRefs.isNotEmpty,
                ),
                if (_selected.isNotEmpty)
                  const AkMenuEntry(
                    value: 'clear_selection',
                    label: '取消选择',
                    icon: Icons.deselect,
                  ),
                const AkMenuEntry.divider(),
                const AkMenuEntry.header('卡片尺寸'),
                AkMenuEntry(
                  value: 'size_small',
                  label: '小卡',
                  selected: _cardSize == BoardCardSize.small,
                ),
                AkMenuEntry(
                  value: 'size_medium',
                  label: '中卡',
                  selected: _cardSize == BoardCardSize.medium,
                ),
                AkMenuEntry(
                  value: 'size_large',
                  label: '大卡',
                  selected: _cardSize == BoardCardSize.large,
                ),
              ];
            },
            onSelected: (action) {
              switch (action) {
                case 'add_beat':
                  widget.onAddBeat(widget.activeScene);
                case 'add_scene':
                  widget.onSceneAction?.call(widget.activeScene, 'add');
                case 'select_all':
                  setState(() {
                    _selected
                      ..clear()
                      ..addAll([
                        for (final (si, beats) in _visible.indexed)
                          for (final bi in beats) (scene: si, beat: bi),
                      ]);
                  });
                case 'clear_selection':
                  setState(_selected.clear);
                case 'size_small':
                  setState(() => _cardSize = BoardCardSize.small);
                case 'size_medium':
                  setState(() => _cardSize = BoardCardSize.medium);
                case 'size_large':
                  setState(() => _cardSize = BoardCardSize.large);
              }
            },
            child: Scrollbar(
              key: _scrollbarKey,
              controller: _scroll,
              thumbVisibility: true,
              child: Listener(
                onPointerDown: _onBoardPointerDown,
                onPointerMove: _onBoardPointerMove,
                onPointerUp: _onBoardPointerUp,
                onPointerCancel: _onBoardPointerCancel,
                onPointerSignal: _onBoardPointerSignal,
                child: Stack(
                  key: _boardAreaKey,
                  fit: StackFit.expand,
                  children: [
                    LayoutBuilder(
                      builder: (context, constraints) {
                        _gridWidth = (constraints.maxWidth - 2 * _padding)
                            .clamp(0.0, double.infinity);
                        _visible = [
                          for (final (si, scene)
                              in widget.project.scenes.indexed)
                            [
                              for (final (bi, _) in scene.beats.indexed)
                                if (_matchesFilter(si, bi)) bi,
                            ],
                        ];
                        return ScrollConfiguration(
                          behavior: ScrollConfiguration.of(
                            context,
                          ).copyWith(scrollbars: false),
                          child: NotificationListener<ScrollNotification>(
                            onNotification: _onBoardScrollNotification,
                            child: CustomScrollView(
                              controller: _scroll,
                              slivers: [
                                SliverPadding(
                                  padding: const EdgeInsets.all(_padding),
                                  sliver: SliverMainAxisGroup(
                                    slivers: [
                                      for (final (si, visible)
                                          in _visible.indexed)
                                        _buildSceneSection(
                                          context,
                                          si,
                                          visible,
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                    if (_marquee != null) _marqueeOverlay(),
                  ],
                ),
              ),
            ),
          ),
        ),
        // 底部全作品估算时长与分镜数统计
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: c.bgSurface,
            border: Border(top: BorderSide(color: c.borderSubtle)),
          ),
          child: Row(
            children: [
              Text(
                '共 ${widget.project.scenes.length} 幕 · $totalBeats 个分镜 · 估算总时长 $totalDuration',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.sm,
                  color: c.fgSecondary,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '右键卡片或幕标题操作 · 空白处拖拽框选 · 双击进入演出台 · 拖拽可跨幕重排',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.sm,
                    color: c.fgMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSceneSection(
    BuildContext context,
    int sceneIndex,
    List<int> visibleBeats,
  ) {
    final scene = widget.project.scenes[sceneIndex];
    final c = AkControlTheme.colorsOf(context);
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: AkContextMenuRegion<String>(
            key: ValueKey(('board-scene-header', sceneIndex)),
            behavior: HitTestBehavior.opaque,
            enableLongPress: true,
            itemBuilder: (_, _) => [
              AkMenuEntry.header(scene.title),
              const AkMenuEntry(
                value: 'add_beat',
                label: '新建分镜',
                icon: Icons.add,
              ),
              AkMenuEntry(
                value: 'select_scene',
                label: '选中本幕全部 ${visibleBeats.length} 镜',
                icon: Icons.select_all,
                enabled: visibleBeats.isNotEmpty,
              ),
              if (widget.onSceneAction != null) ...[
                const AkMenuEntry.divider(),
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
                if (widget.onMarkScene != null)
                  const AkMenuEntry(
                    value: 'mark',
                    label: '标记与备注',
                    icon: Icons.bookmark_outline,
                  ),
                AkMenuEntry(
                  value: 'up',
                  label: '上移幕',
                  icon: Icons.arrow_upward,
                  enabled: sceneIndex > 0,
                ),
                AkMenuEntry(
                  value: 'down',
                  label: '下移幕',
                  icon: Icons.arrow_downward,
                  enabled: sceneIndex + 1 < widget.project.scenes.length,
                ),
                const AkMenuEntry.divider(),
                AkMenuEntry(
                  value: 'delete',
                  label: '删除幕',
                  icon: Icons.delete_outline,
                  danger: true,
                  enabled: widget.project.scenes.length > 1,
                ),
              ],
            ],
            onSelected: (action) {
              switch (action) {
                case 'add_beat':
                  widget.onAddBeat(sceneIndex);
                case 'select_scene':
                  setState(() {
                    _selected
                      ..clear()
                      ..addAll([
                        for (final bi in visibleBeats)
                          (scene: sceneIndex, beat: bi),
                      ]);
                  });
                case 'mark':
                  widget.onMarkScene?.call(sceneIndex);
                default:
                  widget.onSceneAction?.call(sceneIndex, action);
              }
            },
            child: SizedBox(
              height: _header,
              child: Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    margin: const EdgeInsets.only(right: 6),
                    decoration: BoxDecoration(
                      color: AkMarkerColors.resolve(scene.marker.color, c),
                      shape: BoxShape.circle,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      '${scene.title} · ${scene.beats.length} 镜 · 约 ${formatEstimatedDuration(scene.estimatedSeconds)}',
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
                ],
              ),
            ),
          ),
        ),
        SliverGrid.builder(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: _columns,
            crossAxisSpacing: _gap,
            mainAxisSpacing: _gap,
            mainAxisExtent: _height,
          ),
          itemCount: visibleBeats.length + 1,
          itemBuilder: (context, index) {
            if (index < visibleBeats.length) {
              return _buildDraggableCard(
                context,
                sceneIndex,
                visibleBeats[index],
              );
            }
            return DragTarget<BeatRef>(
              onWillAcceptWithDetails: (details) =>
                  !(details.data.scene == sceneIndex &&
                      details.data.beat == scene.beats.length - 1),
              onAcceptWithDetails: (details) => widget.onMoveBeat(
                details.data,
                sceneIndex,
                scene.beats.length,
              ),
              builder: (context, candidate, _) => InkWell(
                borderRadius: AkRadius.none,
                onTap: () => widget.onAddBeat(sceneIndex),
                child: Container(
                  width: _cardWidth,
                  height: 188,
                  decoration: BoxDecoration(
                    borderRadius: AkRadius.none,
                    border: Border.all(
                      color: candidate.isNotEmpty ? c.accent : c.border,
                      width: candidate.isNotEmpty ? 2 : 1,
                    ),
                    color: candidate.isNotEmpty ? c.accentSubtle : c.bgSurface,
                  ),
                  alignment: Alignment.center,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.add_circle_outline, color: c.fgMuted),
                      const SizedBox(height: 6),
                      Text(
                        candidate.isNotEmpty ? '释放移动到此幕末尾' : '＋ 新建分镜',
                        style: TextStyle(
                          fontFamily: AkTypography.sans,
                          fontSize: AkTypography.sm,
                          color: c.fgSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
        const SliverToBoxAdapter(child: SizedBox(height: _footer)),
      ],
    );
  }

  Widget _buildDraggableCard(
    BuildContext context,
    int sceneIndex,
    int beatIndex,
  ) {
    final ref = (scene: sceneIndex, beat: beatIndex);
    final active =
        sceneIndex == widget.activeScene && beatIndex == widget.activeBeat;
    final selected = _selected.contains(ref);
    final warnings = _warningsFor(sceneIndex, beatIndex);

    final beat = widget.project.scenes[sceneIndex].beats[beatIndex];
    final beatCountInScene = widget.project.scenes[sceneIndex].beats.length;
    final card = SizedBox(
      width: _cardWidth,
      height: _height,
      child: _BeatCard(
        project: widget.project,
        resources: widget.resources,
        visual: _visuals[sceneIndex][beatIndex],
        sceneIndex: sceneIndex,
        beatIndex: beatIndex,
        warnings: warnings,
        active: active,
        selected: selected,
        affected: widget.affectedBeats.contains(ref),
        // 桌面单击仅选中，双击进入演出台；预览交给悬停播放按钮与右键菜单。
        onTap: () => _toggleSelect(ref),
        onDoubleTap: () => widget.onOpenBeat(sceneIndex, beatIndex),
        onToggleSelect: () => _toggleSelect(ref),
      ),
    );

    return AkContextMenuRegion<String>(
      enableLongPress: true,
      onBeforeOpen: (_) {
        if (!(_selected.contains(ref) && _selected.length > 1)) {
          widget.onPreviewBeat?.call(sceneIndex, beatIndex);
        }
      },
      itemBuilder: (_, _) {
        final isMulti = _selected.contains(ref) && _selected.length > 1;
        if (isMulti) {
          final count = _selected.length;
          return [
            AkMenuEntry.header('已选 $count 个分镜'),
            AkMenuEntry(
              value: 'batch_duplicate',
              label: '复制已选 $count 镜',
              icon: Icons.copy,
            ),
            if (widget.onBatchMarkBeats != null)
              const AkMenuEntry(
                value: 'batch_mark',
                label: '批量设置标记与备注',
                icon: Icons.bookmark_outline,
              ),
            if (widget.onMoveBeatsToScene != null &&
                widget.project.scenes.length > 1)
              const AkMenuEntry(
                value: 'batch_move_scene',
                label: '移动到其他幕…',
                icon: Icons.drive_file_move_outlined,
              ),
            const AkMenuEntry(
              value: 'clear_selection',
              label: '取消选择',
              icon: Icons.deselect,
            ),
            const AkMenuEntry.divider(),
            AkMenuEntry(
              value: 'batch_delete',
              label: '删除已选 $count 镜',
              icon: Icons.delete_outline,
              danger: true,
            ),
          ];
        }
        return [
          AkMenuEntry.header(beat.title),
          const AkMenuEntry(
            value: 'open',
            label: '在演出台打开',
            icon: Icons.open_in_new,
          ),
          if (widget.onPreviewFromBeat != null)
            const AkMenuEntry(
              value: 'preview',
              label: '从本镜全屏试播',
              icon: Icons.play_arrow,
            ),
          const AkMenuEntry(
            value: 'insert_after',
            label: '在此后插入分镜',
            icon: Icons.post_add,
          ),
          const AkMenuEntry(
            value: 'duplicate',
            label: '从此派生副本',
            icon: Icons.copy,
          ),
          if (widget.onRenameBeat != null)
            const AkMenuEntry(
              value: 'rename',
              label: '重命名分镜',
              icon: Icons.edit_outlined,
            ),
          const AkMenuEntry(
            value: 'mark',
            label: '设置标记与备注',
            icon: Icons.bookmark_outline,
          ),
          if (widget.onMoveBeatsToScene != null &&
              widget.project.scenes.length > 1)
            const AkMenuEntry(
              value: 'move_scene',
              label: '移动到其他幕…',
              icon: Icons.drive_file_move_outlined,
            ),
          if (_selected.isNotEmpty)
            const AkMenuEntry(
              value: 'clear_selection',
              label: '取消选择',
              icon: Icons.deselect,
            ),
          const AkMenuEntry.divider(),
          AkMenuEntry(
            value: 'delete',
            label: '删除分镜',
            icon: Icons.delete_outline,
            danger: true,
            enabled: beatCountInScene > 1,
          ),
        ];
      },
      onSelected: (action) {
        switch (action) {
          case 'batch_duplicate':
            final list = _selected.toList();
            widget.onDuplicateBeats(list);
            setState(_selected.clear);
          case 'batch_mark':
            widget.onBatchMarkBeats?.call(_selected.toList());
          case 'batch_move_scene':
            unawaited(_pickMoveTargetScene(_selected.toList()));
          case 'clear_selection':
            setState(_selected.clear);
          case 'batch_delete':
            final list = _selected.toList();
            widget.onDeleteBeats(list);
            setState(_selected.clear);
          case 'open':
            widget.onOpenBeat(sceneIndex, beatIndex);
          case 'preview':
            widget.onPreviewFromBeat?.call(sceneIndex, beatIndex);
          case 'insert_after':
            widget.onInsertBeatAfter(sceneIndex, beatIndex);
          case 'duplicate':
            widget.onDuplicateBeats([ref]);
          case 'rename':
            widget.onRenameBeat?.call(sceneIndex, beatIndex);
          case 'mark':
            widget.onMarkBeat(sceneIndex, beatIndex);
          case 'move_scene':
            unawaited(_pickMoveTargetScene([ref]));
          case 'delete':
            widget.onDeleteBeats([ref]);
            setState(() => _selected.remove(ref));
        }
      },
      child: DragTarget<BeatRef>(
        key: ValueKey(ref),
        onWillAcceptWithDetails: (details) => details.data != ref,
        onAcceptWithDetails: (details) =>
            widget.onMoveBeat(details.data, sceneIndex, beatIndex),
        builder: (context, candidate, _) => Draggable<BeatRef>(
          data: ref,
          feedback: Material(
            elevation: 6,
            borderRadius: AkRadius.none,
            child: Opacity(opacity: 0.9, child: card),
          ),
          childWhenDragging: Opacity(opacity: 0.35, child: card),
          child: Container(
            decoration: candidate.isNotEmpty
                ? BoxDecoration(
                    borderRadius: AkRadius.none,
                    border: Border.all(
                      color: AkControlTheme.colorsOf(context).accent,
                      width: 2,
                    ),
                  )
                : null,
            child: card,
          ),
        ),
      ),
    );
  }
}

class _BeatCard extends StatefulWidget {
  const _BeatCard({
    required this.project,
    required this.resources,
    required this.visual,
    required this.sceneIndex,
    required this.beatIndex,
    required this.warnings,
    required this.active,
    required this.selected,
    required this.affected,
    required this.onTap,
    required this.onDoubleTap,
    required this.onToggleSelect,
  });

  final EditorProject project;
  final EditorPreviewResources? resources;
  final _BeatVisualSummary visual;
  final int sceneIndex;
  final int beatIndex;
  final int warnings;
  final bool active;
  final bool selected;
  final bool affected;
  final VoidCallback onTap;
  final VoidCallback? onDoubleTap;
  final VoidCallback? onToggleSelect;

  @override
  State<_BeatCard> createState() => _BeatCardState();
}

class _BeatCardState extends State<_BeatCard> {
  EditorProject get project => widget.project;
  EditorPreviewResources? get resources => widget.resources;
  _BeatVisualSummary get visual => widget.visual;
  int get sceneIndex => widget.sceneIndex;
  int get beatIndex => widget.beatIndex;
  int get warnings => widget.warnings;
  bool get active => widget.active;
  bool get selected => widget.selected;
  bool get affected => widget.affected;
  VoidCallback get onTap => widget.onTap;
  VoidCallback? get onDoubleTap => widget.onDoubleTap;
  VoidCallback? get onToggleSelect => widget.onToggleSelect;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final beat = project.scenes[sceneIndex].beats[beatIndex];
    final hasSceneVisual =
        visual.backgroundKey.isNotEmpty || visual.cgKey.isNotEmpty;
    final sceneLabel = visual.cgKey.isNotEmpty
        ? visual.cgKey
        : visual.backgroundKey;
    final c = AkControlTheme.colorsOf(context);
    final markerColor = AkMarkerColors.resolve(beat.marker.color, c);

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Container(
      key: ValueKey(('board-card', sceneIndex, beatIndex)),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: c.bgSurface,
        borderRadius: AkRadius.none,
        border: Border.all(
          color: selected
              ? c.accent
              : active
              ? c.fg
              : affected
              ? c.warning
              : c.border,
          width: selected || active || affected ? 2 : 1,
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onTap,
              onDoubleTap: onDoubleTap,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 16:9 缩略图区域（降采样并按资源键缓存复用）
                  Expanded(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Container(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [
                                AkEditorStageTokens.cardBg,
                                !hasSceneVisual
                                    ? AkEditorStageTokens.cardBgEmpty
                                    : AkEditorStageTokens.cardBgImage,
                              ],
                            ),
                          ),
                        ),
                        if (visual.backgroundKey.isNotEmpty)
                          _BoardThumbnail(
                            keyName: visual.backgroundKey,
                            cg: false,
                            isCharacter: false,
                            localAsset: project.assets[visual.backgroundKey],
                            resources: resources,
                            story: project.derivedFrom,
                            fit: BoxFit.cover,
                          ),
                        if (visual.cgKey.isNotEmpty)
                          _BoardThumbnail(
                            keyName: visual.cgKey,
                            cg: true,
                            isCharacter: false,
                            localAsset: project.assets[visual.cgKey],
                            resources: resources,
                            story: project.derivedFrom,
                            fit: BoxFit.cover,
                          ),
                        for (final slot in const ['l', 'm', 'r'])
                          if (visual.characters[slot] case final charKey?)
                            _buildCharacterThumbnail(
                              slot,
                              charKey,
                              focused: visual.focusedSlots.contains(slot),
                            ),
                        if (visual.blockerAlpha > 0)
                          Container(
                            color: visual.blockerColor.withValues(
                              alpha: visual.blockerAlpha,
                            ),
                          ),
                        // 底部首句预览条
                        Positioned(
                          left: 6,
                          right: 6,
                          bottom: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: AkSemantic.hudOverlay.bgSurface,
                              borderRadius: AkRadius.none,
                            ),
                            child: Text(
                              visual.headline.isEmpty
                                  ? (sceneLabel.isEmpty
                                        ? '空分镜'
                                        : '场景：$sceneLabel')
                                  : visual.headline,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: AkTypography.sans,
                                color: AkSemantic.hudOverlay.fg,
                                fontSize: 11,
                              ),
                            ),
                          ),
                        ),
                        // 左上角标记色与勾选框
                        Positioned(
                          top: 6,
                          left: 6,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (onToggleSelect != null)
                                GestureDetector(
                                  onTap: onToggleSelect,
                                  child: Container(
                                    width: 20,
                                    height: 20,
                                    decoration: BoxDecoration(
                                      color: selected
                                          ? c.accent
                                          : AkSemantic.hudOverlay.bgCanvas,
                                      borderRadius: AkRadius.none,
                                      border: Border.all(
                                        color: selected
                                            ? c.accent
                                            : AkSemantic.hudOverlay.borderStrong,
                                      ),
                                    ),
                                    child: selected
                                        ? Icon(
                                            Icons.check,
                                            size: 14,
                                            color: c.accentFg,
                                          )
                                        : null,
                                  ),
                                ),
                              if (beat.marker.isNotEmpty) ...[
                                const SizedBox(width: 4),
                                Tooltip(
                                  message: beat.marker.note.isEmpty
                                      ? (editorMarkerLabels[beat
                                                .marker
                                                .color] ??
                                            '已标记')
                                      : beat.marker.note,
                                  child: Container(
                                    width: 12,
                                    height: 12,
                                    decoration: BoxDecoration(
                                      color: markerColor,
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: AkSemantic.hudOverlay.fg,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        // 右上角能力角标与警告徽标
                        Positioned(
                          top: 4,
                          right: 4,
                          child: AkHudScope(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (beat.hasBranch)
                                  const Padding(
                                    padding: EdgeInsets.only(left: 3),
                                    child: AkTag(
                                      '分支',
                                      tone: AkTagTone.accentSoft,
                                    ),
                                  ),
                                if (beat.hasAudio)
                                  const Padding(
                                    padding: EdgeInsets.only(left: 3),
                                    child: AkTag(
                                      '音频',
                                      tone: AkTagTone.successSoft,
                                    ),
                                  ),
                                if (beat.hasFx)
                                  const Padding(
                                    padding: EdgeInsets.only(left: 3),
                                    child: AkTag(
                                      '特效',
                                      tone: AkTagTone.warningSoft,
                                    ),
                                  ),
                                if (warnings > 0)
                                  Padding(
                                    padding: const EdgeInsets.only(left: 3),
                                    child: AkTag(
                                      '!$warnings',
                                      tone: AkTagTone.dangerSoft,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  // 卡片信息行（桌面操作已整合至右键菜单，留出完整标题空间）
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          beat.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: AkTypography.sans,
                            fontSize: AkTypography.md,
                            fontWeight: FontWeight.w600,
                            color: c.fg,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${beat.commands.length} 条指令 · 约 ${formatEstimatedDuration(beat.estimatedSeconds)}'
                          '${visual.characterCount > 0 ? ' · ${visual.characterCount} 立绘' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: AkTypography.sans,
                            fontSize: AkTypography.overline,
                            color: c.fgMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (selected)
            Positioned(
              left: 0,
              top: 0,
              child: AkCornerMark(size: 10, color: c.accent),
            ),
          if (_hovered && onDoubleTap != null)
            Positioned(
              top: 26,
              right: 4,
              child: Container(
                decoration: BoxDecoration(
                  color: AkSemantic.hudOverlay.bgCanvas,
                  borderRadius: AkRadius.none,
                  border: Border.all(
                    color: AkSemantic.hudOverlay.borderStrong,
                  ),
                ),
                child: AkIconButton(
                  tooltip: '进入演出台播放',
                  size: AkControlSize.xs,
                  iconSize: 16,
                  color: AkSemantic.hudOverlay.accent,
                  icon: Icons.play_arrow,
                  onPressed: onDoubleTap,
                ),
              ),
            ),
        ],
      ),
      ),
    );
  }

  Widget _buildCharacterThumbnail(
    String slot,
    String keyName, {
    required bool focused,
  }) {
    final alignment = switch (slot) {
      'l' => const Alignment(-0.62, 1.0),
      'r' => const Alignment(0.62, 1.0),
      _ => Alignment.bottomCenter,
    };
    Widget child = Align(
      alignment: alignment,
      child: FractionallySizedBox(
        widthFactor: 0.54,
        heightFactor: 0.96,
        child: _BoardThumbnail(
          keyName: keyName,
          cg: false,
          isCharacter: true,
          localAsset: project.assets[keyName],
          resources: resources,
          story: project.derivedFrom,
          fit: BoxFit.contain,
          alignment: Alignment.bottomCenter,
        ),
      ),
    );
    if (!focused) {
      child = Opacity(opacity: 0.72, child: child);
    }
    return child;
  }
}

class _BoardThumbnail extends StatefulWidget {
  const _BoardThumbnail({
    required this.keyName,
    required this.cg,
    required this.isCharacter,
    required this.localAsset,
    required this.resources,
    required this.story,
    required this.fit,
    this.alignment = Alignment.center,
  });

  final String keyName;
  final bool cg;
  final bool isCharacter;
  final EditorAsset? localAsset;
  final EditorPreviewResources? resources;
  final String? story;
  final BoxFit fit;
  final Alignment alignment;

  @override
  State<_BoardThumbnail> createState() => _BoardThumbnailState();
}

class _BoardThumbnailState extends State<_BoardThumbnail> {
  ImageProvider? _provider;
  int _loadToken = 0;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(_BoardThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.keyName != widget.keyName ||
        oldWidget.cg != widget.cg ||
        oldWidget.isCharacter != widget.isCharacter ||
        oldWidget.localAsset != widget.localAsset ||
        oldWidget.resources != widget.resources ||
        oldWidget.story != widget.story) {
      _resolve();
    }
  }

  void _resolve() {
    final token = ++_loadToken;
    final local = widget.localAsset;
    if (local != null && local.isImage) {
      _provider = ResizeImage.resizeIfNeeded(
        widget.isCharacter ? 240 : 480,
        null,
        MemoryImage(local.bytes),
      );
      return;
    }
    final resources = widget.resources;
    if (resources == null) {
      _provider = null;
      return;
    }
    final cached = resources.peekThumbnail(
      widget.keyName,
      cg: widget.cg,
      isCharacter: widget.isCharacter,
    );
    if (cached != null) {
      _provider = cached;
      return;
    }
    _provider = null;
    resources
        .loadThumbnail(
          widget.keyName,
          cg: widget.cg,
          isCharacter: widget.isCharacter,
          story: widget.story,
        )
        .then((provider) {
          if (!mounted || token != _loadToken || provider == null) return;
          setState(() => _provider = provider);
        });
  }

  @override
  Widget build(BuildContext context) {
    final provider = _provider;
    if (provider == null) return const SizedBox.shrink();
    return Image(
      image: provider,
      fit: widget.fit,
      alignment: widget.alignment,
      filterQuality: FilterQuality.low,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    );
  }
}

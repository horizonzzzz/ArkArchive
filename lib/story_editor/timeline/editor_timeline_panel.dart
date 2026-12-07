import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/timeline/editor_timeline.dart';

/// 可拖拽的工作区面板分割手柄（使用直通指针监听消除拖动阈值延迟，支持双击复位）。
class EditorSplitHandle extends StatefulWidget {
  const EditorSplitHandle({
    super.key,
    required this.axis,
    this.onDragStart,
    required this.onDragDelta,
    this.onDragEnd,
    this.onDoubleTap,
    this.tooltip,
  });

  /// `Axis.vertical` 表示上下分栏之间的水平分割条（拖拽改变高度）；
  /// `Axis.horizontal` 表示左右分栏之间的垂直分割条（拖拽改变宽度）。
  final Axis axis;
  final VoidCallback? onDragStart;

  /// 自按下起点开始的累计位移（像素），避免多事件合帧时读到旧布局快照。
  final ValueChanged<double> onDragDelta;
  final VoidCallback? onDragEnd;
  final VoidCallback? onDoubleTap;
  final String? tooltip;

  @override
  State<EditorSplitHandle> createState() => _EditorSplitHandleState();
}

class _EditorSplitHandleState extends State<EditorSplitHandle> {
  static const double _hitThickness = 10;
  bool _hovered = false;
  bool _dragging = false;
  int? _pointer;
  Offset? _downPos;
  DateTime? _lastTapUp;
  Offset? _lastTapPos;

  void _onPointerDown(PointerDownEvent event) {
    if (_pointer != null) return;
    if (event.kind == PointerDeviceKind.mouse &&
        (event.buttons & kPrimaryButton) == 0) {
      return;
    }
    _pointer = event.pointer;
    _downPos = event.position;
    widget.onDragStart?.call();
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _pointer || _downPos == null) return;
    final offset = event.position - _downPos!;
    if (!_dragging && offset.distance >= 1.0) {
      setState(() => _dragging = true);
    }
    final delta = widget.axis == Axis.vertical ? offset.dy : offset.dx;
    if (_dragging || delta.abs() >= 1.0) {
      widget.onDragDelta(delta);
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    if (event.pointer != _pointer) return;
    final wasDragging = _dragging;
    final downPos = _downPos;
    _pointer = null;
    _downPos = null;
    if (wasDragging) {
      setState(() => _dragging = false);
      widget.onDragEnd?.call();
      return;
    }
    if (widget.onDoubleTap != null &&
        downPos != null &&
        (event.position - downPos).distance < 6) {
      final now = DateTime.now();
      if (_lastTapUp != null &&
          _lastTapPos != null &&
          now.difference(_lastTapUp!) < const Duration(milliseconds: 350) &&
          (event.position - _lastTapPos!).distance < 12) {
        _lastTapUp = null;
        _lastTapPos = null;
        widget.onDoubleTap!();
      } else {
        _lastTapUp = now;
        _lastTapPos = event.position;
      }
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _pointer) return;
    final wasDragging = _dragging;
    _pointer = null;
    _downPos = null;
    if (wasDragging) {
      setState(() => _dragging = false);
      widget.onDragEnd?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final verticalSplit = widget.axis == Axis.vertical;
    final active = _hovered || _dragging;
    final lineColor = active ? c.accent : c.border;
    final gripColor = active ? c.accent : c.borderStrong;

    final content = MouseRegion(
      cursor: verticalSplit
          ? SystemMouseCursors.resizeRow
          : SystemMouseCursors.resizeColumn,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        child: SizedBox(
          height: verticalSplit ? _hitThickness : double.infinity,
          width: verticalSplit ? double.infinity : _hitThickness,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Positioned.fill(
                child: Center(
                  child: Container(
                    height: verticalSplit ? (active ? 2 : 1) : double.infinity,
                    width: verticalSplit ? double.infinity : (active ? 2 : 1),
                    color: lineColor,
                  ),
                ),
              ),
              Container(
                width: verticalSplit ? 36 : 3,
                height: verticalSplit ? 3 : 36,
                decoration: BoxDecoration(
                  color: gripColor,
                  borderRadius: AkRadius.none,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (widget.tooltip == null || _dragging) return content;
    return Tooltip(message: widget.tooltip!, child: content);
  }
}

/// 编排台右侧通栏检视面板：上方为可交互 16:9 监视器与迷你走带条，
/// 下方集中展示来源片段上下文、整段高频操作（定位/分割/裁尾/固化）与完整检查器表单。
class EditorTimelineInspectorPanel extends StatelessWidget {
  const EditorTimelineInspectorPanel({
    super.key,
    required this.project,
    required this.timeline,
    required this.playhead,
    required this.sceneIndex,
    required this.beatIndex,
    required this.commandIndex,
    required this.source,
    required this.selectedSpan,
    required this.affectedCount,
    required this.playing,
    required this.busy,
    required this.monitor,
    required this.inspector,
    required this.onCollapse,
    required this.onTogglePlay,
    required this.onStepStop,
    required this.onFullscreenPreview,
    required this.onOpenInStage,
    required this.onSelectSource,
    required this.onOpenSource,
    required this.onSplit,
    required this.onTrim,
    required this.onFreeze,
  });

  final EditorProject project;
  final EditorTimeline timeline;
  final int playhead;
  final int sceneIndex;
  final int beatIndex;
  final int commandIndex;
  final TrackAddress? source;
  final TrackSpan? selectedSpan;
  final int affectedCount;
  final bool playing;
  final bool busy;
  final Widget monitor;
  final Widget? inspector;
  final VoidCallback onCollapse;
  final VoidCallback onTogglePlay;
  final ValueChanged<int> onStepStop;
  final VoidCallback onFullscreenPreview;
  final VoidCallback onOpenInStage;
  final void Function(TrackAddress cursor, TrackAddress source) onSelectSource;
  final ValueChanged<TrackAddress> onOpenSource;
  final void Function(TrackSpan span) onSplit;
  final void Function(TrackSpan span) onTrim;
  final VoidCallback onFreeze;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final beat = project.scenes[sceneIndex].beats[beatIndex];
    final hasCommands = beat.commands.isNotEmpty;
    final positionLabel = commandIndex < 0
        ? '${beat.title} · 末态'
        : '${beat.title} · 指令 ${commandIndex + 1}/${beat.commands.length}';

    return ColoredBox(
      key: const ValueKey('timeline-inspector-panel'),
      color: c.bgSurface,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxMonitorHeight = math.max(150.0, constraints.maxHeight * 0.42);
          final span = selectedSpan;
          final canSplit = span != null && playhead + 1 < span.end;
          final canTrim =
              span != null &&
              playhead + 1 < span.end &&
              clearTrack(span.slot) != null;

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 顶部栏：面板标题与折叠控制
              Container(
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: c.bgSurface2,
                  border: Border(bottom: BorderSide(color: c.borderSubtle)),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 3,
                      height: 14,
                      color: c.accent,
                      margin: const EdgeInsets.only(right: 8),
                    ),
                    Expanded(
                      child: Text(
                        source == null ? '轨道监视与状态' : '整段来源配置',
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
                    if (affectedCount > 0) ...[
                      AkTag(
                        '影响 $affectedCount 个分镜',
                        tone: AkTagTone.accentSoft,
                      ),
                      const SizedBox(width: 6),
                    ],
                    AkIconButton(
                      key: const ValueKey('timeline-panel-collapse'),
                      size: AkControlSize.xs,
                      tooltip: '收起检视面板',
                      icon: Icons.keyboard_double_arrow_right,
                      onPressed: onCollapse,
                    ),
                  ],
                ),
              ),
              // 交互式 16:9 舞台监视器
              ColoredBox(
                color: AkEditorStageTokens.stageBackdrop,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxMonitorHeight),
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: KeyedSubtree(
                      key: const ValueKey('timeline-monitor'),
                      child: monitor,
                    ),
                  ),
                ),
              ),
              // 迷你走带与试播条
              Container(
                height: 34,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                decoration: BoxDecoration(
                  color: c.bgSurface2,
                  border: Border(
                    top: BorderSide(color: c.borderSubtle),
                    bottom: BorderSide(color: c.border),
                  ),
                ),
                child: Row(
                  children: [
                    AkIconButton(
                      size: AkControlSize.xs,
                      tooltip: '上一句',
                      icon: Icons.skip_previous,
                      onPressed: busy || !hasCommands
                          ? null
                          : () => onStepStop(-1),
                    ),
                    AkIconButton(
                      size: AkControlSize.xs,
                      tooltip: playing ? '暂停' : '试播本镜',
                      selected: playing,
                      icon: playing ? Icons.pause : Icons.play_arrow,
                      onPressed: busy || !hasCommands ? null : onTogglePlay,
                    ),
                    AkIconButton(
                      size: AkControlSize.xs,
                      tooltip: '下一句',
                      icon: Icons.skip_next,
                      onPressed: busy || !hasCommands
                          ? null
                          : () => onStepStop(1),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        positionLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: AkTypography.sans,
                          fontSize: AkTypography.overline,
                          color: c.fgSecondary,
                        ),
                      ),
                    ),
                    AkIconButton(
                      size: AkControlSize.xs,
                      tooltip: '在演出台打开当前分镜',
                      icon: Icons.open_in_new,
                      onPressed: onOpenInStage,
                    ),
                    AkIconButton(
                      size: AkControlSize.xs,
                      tooltip: '全屏试播（含音频）',
                      icon: Icons.fullscreen,
                      onPressed: busy ? null : onFullscreenPreview,
                    ),
                  ],
                ),
              ),
              // 下方参数与状态区域
              Expanded(
                child: source == null
                    ? _EmptyPlayheadOverview(
                        project: project,
                        timeline: timeline,
                        playhead: playhead,
                        sceneIndex: sceneIndex,
                        beatIndex: beatIndex,
                        onSelectSource: onSelectSource,
                        onFreeze: onFreeze,
                      )
                    : _SourceInspectorBody(
                        project: project,
                        source: source!,
                        selectedSpan: span,
                        canSplit: canSplit,
                        canTrim: canTrim,
                        inspector: inspector ?? const SizedBox.shrink(),
                        onOpenSource: () => onOpenSource(source!),
                        onSplit: span == null ? null : () => onSplit(span),
                        onTrim: span == null ? null : () => onTrim(span),
                        onFreeze: onFreeze,
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SourceInspectorBody extends StatelessWidget {
  const _SourceInspectorBody({
    required this.project,
    required this.source,
    required this.selectedSpan,
    required this.canSplit,
    required this.canTrim,
    required this.inspector,
    required this.onOpenSource,
    required this.onSplit,
    required this.onTrim,
    required this.onFreeze,
  });

  final EditorProject project;
  final TrackAddress source;
  final TrackSpan? selectedSpan;
  final bool canSplit;
  final bool canTrim;
  final Widget inspector;
  final VoidCallback onOpenSource;
  final VoidCallback? onSplit;
  final VoidCallback? onTrim;
  final VoidCallback onFreeze;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final sourceScene = project.scenes[source.scene];
    final sourceBeat = sourceScene.beats[source.beat];
    final slotLabel = selectedSpan == null
        ? null
        : trackSlotLabel(selectedSpan!.slot);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: BoxDecoration(
            color: c.bgSurface2,
            border: Border(bottom: BorderSide(color: c.borderSubtle)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (slotLabel != null)
                    AkTag(slotLabel, tone: AkTagTone.accent),
                  const AkTag('修改来源会影响整段', tone: AkTagTone.warningSoft),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '${sourceScene.title} / ${sourceBeat.title} · 指令 ${source.command + 1}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.sm,
                  color: c.fgSecondary,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  AkButton(
                    size: AkControlSize.xs,
                    variant: AkButtonVariant.standard,
                    icon: Icons.my_location,
                    label: '定位来源',
                    tooltip: '在演出台定位来源指令',
                    onPressed: onOpenSource,
                  ),
                  AkButton(
                    size: AkControlSize.xs,
                    variant: AkButtonVariant.standard,
                    icon: Icons.call_split,
                    label: '分割更新',
                    tooltip: '在播放头后插入状态更新（分割区间）',
                    onPressed: canSplit ? onSplit : null,
                  ),
                  AkButton(
                    size: AkControlSize.xs,
                    variant: AkButtonVariant.standard,
                    icon: Icons.content_cut,
                    label: '裁尾',
                    tooltip: '在播放头后裁尾',
                    onPressed: canTrim ? onTrim : null,
                  ),
                  AkButton(
                    size: AkControlSize.xs,
                    variant: AkButtonVariant.ghost,
                    icon: Icons.push_pin_outlined,
                    label: '固化状态',
                    tooltip: '在此固化当前所有持续状态',
                    onPressed: onFreeze,
                  ),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(12),
            children: [inspector],
          ),
        ),
      ],
    );
  }
}

class _EmptyPlayheadOverview extends StatelessWidget {
  const _EmptyPlayheadOverview({
    required this.project,
    required this.timeline,
    required this.playhead,
    required this.sceneIndex,
    required this.beatIndex,
    required this.onSelectSource,
    required this.onFreeze,
  });

  final EditorProject project;
  final EditorTimeline timeline;
  final int playhead;
  final int sceneIndex;
  final int beatIndex;
  final void Function(TrackAddress cursor, TrackAddress source) onSelectSource;
  final VoidCallback onFreeze;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final activeSpans = timeline.activeSpansAt(playhead);
    final cursor = timeline.columns[playhead].address;
    final scene = project.scenes[sceneIndex];
    final beat = scene.beats[beatIndex];

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Text(
          '${scene.title} / ${beat.title}',
          style: TextStyle(
            fontFamily: AkTypography.sans,
            fontSize: AkTypography.base,
            fontWeight: FontWeight.w700,
            color: c.fg,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '点击左侧滑轨色块、立绘标记，或直接在上方监视器点选舞台对象即可编辑整段参数。',
          style: TextStyle(
            fontFamily: AkTypography.sans,
            fontSize: AkTypography.sm,
            color: c.fgMuted,
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: Text(
                '当前播放头激活轨道（${activeSpans.length}）',
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.sm,
                  fontWeight: FontWeight.w600,
                  color: c.fgSecondary,
                ),
              ),
            ),
            AkButton(
              size: AkControlSize.xs,
              variant: AkButtonVariant.ghost,
              icon: Icons.push_pin_outlined,
              label: '固化状态',
              tooltip: '在此固化状态',
              onPressed: onFreeze,
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (activeSpans.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(
              '当前播放头位置暂无持续状态；可从素材箱拖入背景、CG、立绘或 BGM。',
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: AkTypography.sm,
                color: c.fgMuted,
              ),
            ),
          )
        else
          for (final span in activeSpans)
            _ActiveSpanTile(
              project: project,
              sceneIndex: sceneIndex,
              span: span,
              playhead: playhead,
              onTap: () {
                final value = span.at(playhead);
                onSelectSource(cursor, value.source);
              },
            ),
      ],
    );
  }
}

class _ActiveSpanTile extends StatelessWidget {
  const _ActiveSpanTile({
    required this.project,
    required this.sceneIndex,
    required this.span,
    required this.playhead,
    required this.onTap,
  });

  final EditorProject project;
  final int sceneIndex;
  final TrackSpan span;
  final int playhead;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final value = span.at(playhead);
    final label = project.assets[value.label]?.name ?? value.label;
    final inherited = value.source.scene != sceneIndex;
    final sourceScene = project.scenes[value.source.scene];
    final sourceBeat = sourceScene.beats[value.source.beat];
    return AkListItem(
      dense: true,
      showBottomBorder: true,
      leading: AkTag(trackSlotLabel(span.slot), tone: AkTagTone.subtle),
      title: Text(
        label.isEmpty ? '（未命名）' : label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        '${inherited ? '跨幕继承 · ' : ''}${sourceBeat.title} · 指令 ${value.source.command + 1}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: AkTypography.overline, color: c.fgMuted),
      ),
      trailing: Icon(Icons.chevron_right, size: 16, color: c.fgMuted),
      onTap: onTap,
    );
  }
}

/// 编排台右侧检视面板折叠后的 32px 窄条，提供一键展开入口。
class EditorTimelineCollapsedStrip extends StatelessWidget {
  const EditorTimelineCollapsedStrip({
    super.key,
    required this.onExpand,
    this.hasSource = false,
  });

  final VoidCallback onExpand;
  final bool hasSource;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return Container(
      key: const ValueKey('timeline-panel-collapsed-strip'),
      width: 32,
      color: c.bgSurface2,
      child: Column(
        children: [
          const SizedBox(height: 6),
          AkIconButton(
            key: const ValueKey('timeline-panel-expand'),
            size: AkControlSize.xs,
            tooltip: '展开右侧检视面板',
            icon: Icons.keyboard_double_arrow_left,
            onPressed: onExpand,
          ),
          const SizedBox(height: 8),
          if (hasSource)
            Container(
              width: 6,
              height: 6,
              margin: const EdgeInsets.only(bottom: 6),
              decoration: BoxDecoration(
                color: c.accent,
                shape: BoxShape.circle,
              ),
            ),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onExpand,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: Center(
                  child: RotatedBox(
                    quarterTurns: 1,
                    child: Text(
                      '检视',
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.overline,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 2,
                        color: c.fgSecondary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/timeline/editor_timeline.dart';
import 'package:arknights_story_player/story_editor/timeline/editor_timeline_materials.dart';
import 'package:arknights_story_player/story_editor/timeline/editor_timeline_panel.dart';

class _ResizeSession {
  const _ResizeSession({
    required this.span,
    required this.edge,
    required this.bounds,
    required this.targetBoundary,
    required this.globalPosition,
    this.plan,
    this.blockedReason,
  });

  final TrackSpan span;
  final TimelineResizeEdge edge;
  final TimelineResizeBounds bounds;
  final int targetBoundary;
  final Offset globalPosition;
  final TimelineResizePlan? plan;
  final String? blockedReason;
}

class EditorTimelineView extends StatefulWidget {
  const EditorTimelineView({
    super.key,
    required this.timeline,
    required this.project,
    required this.playhead,
    required this.source,
    required this.affectedCount,
    required this.missing,
    required this.monitor,
    required this.materials,
    required this.inspector,
    required this.onSeek,
    required this.onSelectSource,
    required this.onOpen,
    required this.onInsert,
    required this.onSplit,
    required this.onResize,
    required this.onReplace,
    required this.onFreeze,
    this.onDeleteCommand,
    this.onPickReplaceMedia,
    this.onPickInsertMedia,
    this.onInsertBeatAfter,
    this.externalInspector = false,
    this.inspectorExpanded = false,
    this.onToggleInspector,
    this.boardCollapsed = false,
    this.onToggleBoardCollapsed,
  });

  final EditorProject project;
  final EditorTimeline timeline;
  final int playhead, affectedCount;
  final TrackAddress? source;
  final bool Function(TrackValue value, TrackKind kind) missing;
  final Widget monitor, materials, inspector;

  /// 为 true 时由外层工作区右侧通栏承载监视器与检查器，轨道区占满全部宽度。
  final bool externalInspector;
  final bool inspectorExpanded;
  final VoidCallback? onToggleInspector;
  final bool boardCollapsed;
  final VoidCallback? onToggleBoardCollapsed;
  final void Function(TrackAddress cursor) onSeek, onOpen;
  final void Function(TrackAddress cursor, TrackAddress source) onSelectSource;
  final void Function(
    TrackAddress address,
    List<EditCommand> commands, [
    EditorAsset? asset,
  ])
  onInsert;
  final void Function(TrackAddress address, EditCommand command) onSplit;
  final ValueChanged<TimelineResizePlan> onResize;
  final void Function(
    TrackAddress address,
    String field,
    TimelineMaterial material,
  )
  onReplace;
  final void Function(List<EditCommand>) onFreeze;

  /// 右键菜单删除指定来源或刻度指令。
  final ValueChanged<TrackAddress>? onDeleteCommand;

  /// 右键片段直接打开素材选择器替换素材。
  final Future<void> Function(
    TrackAddress address,
    String field,
    FieldType type,
  )?
  onPickReplaceMedia;

  /// 右键空白轨道列直接打开素材选择器插入素材。
  final Future<void> Function(TrackSlot slot, TrackAddress insertAt)?
  onPickInsertMedia;

  /// 右键标尺在目标分镜后插入新分镜。
  final ValueChanged<int>? onInsertBeatAfter;

  @override
  State<EditorTimelineView> createState() => _EditorTimelineViewState();
}

class _EditorTimelineViewState extends State<EditorTimelineView> {
  static const double _unit = 38, _row = 32;
  final _horizontal = ScrollController();
  final _horizontalRuler = ScrollController();
  final _vertical = ScrollController();
  final _verticalHeaders = ScrollController();
  bool _syncingScroll = false;
  int? _dropColumn;
  bool _onlyActiveTracks = false;
  final _boardKey = GlobalKey();
  final _viewportKey = GlobalKey();
  TrackKind? _filter;
  String? _role;
  TrackSlot? _slot;
  bool _showInspector = false;
  _ResizeSession? _resize;
  Timer? _autoScrollTimer;
  bool _keyboardListening = false;
  bool _cancelledByKey = false;

  EditorTimeline get _timeline => widget.timeline;

  @override
  void initState() {
    super.initState();
    _horizontal.addListener(() => _syncScroll(_horizontal, _horizontalRuler));
    _vertical.addListener(() => _syncScroll(_vertical, _verticalHeaders));
    _reveal();
  }

  @override
  void didUpdateWidget(EditorTimelineView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.timeline.scene != _timeline.scene) {
      _stopResizeCleanup();
      _resize = null;
      _slot = null;
      _role = null;
      _clipColumn = null;
    }
    if (oldWidget.playhead != widget.playhead ||
        oldWidget.timeline.scene != _timeline.scene) {
      _reveal();
    }
  }

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_horizontal.hasClients) return;
      final x = (widget.playhead + .5) * _unit;
      final viewport = _horizontal.position.viewportDimension;
      if (x < _horizontal.offset || x > _horizontal.offset + viewport) {
        _horizontal.jumpTo(
          (x - viewport / 2).clamp(0, _horizontal.position.maxScrollExtent),
        );
      }
    });
  }

  @override
  void dispose() {
    _stopResizeCleanup();
    _horizontal.dispose();
    _horizontalRuler.dispose();
    _vertical.dispose();
    _verticalHeaders.dispose();
    super.dispose();
  }

  void _syncScroll(ScrollController from, ScrollController to) {
    if (_syncingScroll || !from.hasClients || !to.hasClients) return;
    final target = from.offset.clamp(0.0, to.position.maxScrollExtent);
    if ((to.offset - target).abs() < 0.5) return;
    _syncingScroll = true;
    to.jumpTo(target);
    _syncingScroll = false;
  }

  String _label(TrackValue value) =>
      widget.project.assets[value.label]?.name ?? value.label;

  String _tooltip(TrackValue value, TrackKind kind, {bool inherited = false}) {
    final address = value.source;
    final beat = widget.project.scenes[address.scene].beats[address.beat];
    final command = beat.commands[address.command];
    return [
      '${inherited ? '继承 · ' : ''}${_label(value)}',
      if (widget.missing(value, kind)) '素材缺失',
      '${widget.project.scenes[address.scene].title} / ${beat.title} / 指令 ${address.command + 1}',
      ?command.raw,
      for (final entry in command.args.entries) '${entry.key} = ${entry.value}',
    ].join('\n');
  }

  Color _color(TrackKind kind) {
    final c = AkControlTheme.colorsOf(context);
    final palette = AkTrackPalette.of(c);
    return switch (kind) {
      TrackKind.background => c.accentMuted,
      TrackKind.cg => palette.cg,
      TrackKind.character || TrackKind.cutin => palette.character,
      TrackKind.subtitle => palette.subtitle,
      TrackKind.music || TrackKind.sound => palette.audio,
      TrackKind.effect || TrackKind.camera => palette.effect,
      TrackKind.curtain || TrackKind.blocker => c.bgSurface3,
      _ => c.bgSurface2,
    };
  }

  Iterable<TrackSlot> get _rows sync* {
    const fixed = <TrackSlot>[
      (kind: TrackKind.dialogue, id: ''),
      (kind: TrackKind.background, id: ''),
      (kind: TrackKind.cg, id: ''),
      (kind: TrackKind.character, id: 'l'),
      (kind: TrackKind.character, id: 'm'),
      (kind: TrackKind.character, id: 'r'),
      (kind: TrackKind.subtitle, id: ''),
      (kind: TrackKind.music, id: ''),
      (kind: TrackKind.blocker, id: ''),
    ];
    final dynamicRows =
        {
          ..._timeline.tracks.keys,
          ..._timeline.events.keys,
        }.where((s) => !fixed.contains(s)).toList()..sort(
          (a, b) => (a.kind.index - b.kind.index) == 0
              ? a.id.compareTo(b.id)
              : a.kind.index - b.kind.index,
        );
    for (final slot in [...fixed, ...dynamicRows]) {
      if (_filter != null && _filter != slot.kind) continue;
      if (_onlyActiveTracks &&
          (_timeline.tracks[slot]?.isEmpty ?? true) &&
          (_timeline.events[slot]?.isEmpty ?? true)) {
        continue;
      }
      if (_role != null &&
          slot.kind == TrackKind.character &&
          !(_timeline.tracks[slot] ?? []).any(_matchesRole)) {
        continue;
      }
      yield slot;
    }
  }

  bool _matchesRole(TrackSpan span) =>
      _role == null ||
      span.slot.kind != TrackKind.character ||
      [
        span.initial,
        for (final marker in span.markers) marker.$2,
      ].any((value) => characterTrackBase(value.label) == _role);

  int _columnAt(double x) =>
      (x / _unit).floor().clamp(0, _timeline.columns.length - 1);

  int _columnFromGlobal(Offset global, {int? min, int? max}) {
    final box = _boardKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return widget.playhead;
    final raw = (box.globalToLocal(global).dx / _unit).floor();
    final lo = min ?? 0;
    final hi = max ?? (_timeline.columns.length - 1);
    return raw.clamp(lo, hi);
  }

  /// 拖放落点位于列边界：写入该列之前，即上一列之后。
  TrackAddress _addressBefore(int column) => column <= 0
      ? _timeline.columns.first.address
      : _timeline.insertAfter(column - 1);

  TrackSpan? get _selectedSpan {
    final source = widget.source;
    if (source == null) return null;
    return _timeline.spanForSource(
      widget.playhead,
      source,
      preferredSlot: _slot,
    );
  }

  void _splitAt(TrackSpan span, int column) {
    final (address, command) = _timeline.splitOperation(span, column);
    widget.onSplit(address, command);
  }

  void _trimAt(TrackSpan span, int column) {
    final plan = _timeline.planResize(span, TimelineResizeEdge.end, column + 1);
    if (plan != null) widget.onResize(plan);
  }

  Future<void> _freezeAt(int column) async {
    final picked = await showTimelineFreezeDialog(
      context: context,
      timeline: _timeline,
      column: column,
    );
    if (!mounted || picked == null || picked.isEmpty) return;
    widget.onInsert(_timeline.insertAfter(column), picked);
  }

  Set<int> get _freezeColumns {
    final result = <int>{};
    for (var beat = 0; beat < _timeline.beats.length; beat++) {
      final scene = widget.project.scenes[_timeline.scene];
      if (beat >= scene.beats.length) continue;
      final commands = scene.beats[beat].commands;
      final hasStop = commands.any((c) => c.tag == 'stopsound');
      final hasEffect = commands.any((c) => c.tag == 'bgeffect');
      if (!hasStop || !hasEffect) continue;
      for (var i = 0; i < commands.length; i++) {
        final command = commands[i];
        if (command.tag == 'charslot' &&
            (command.args['slot'] == null || command.args['slot']!.isEmpty)) {
          result.add(_timeline.columnOf(beat, i));
        }
      }
    }
    return result;
  }

  Future<void> _showDropContextMenu(
    TrackSlot slot,
    TrackSpan span,
    int column,
    TimelineMaterial material,
    EditCommand command,
    Offset anchor,
  ) async {
    final origin = span.at(column).mediaOrigin ?? span.initial.mediaOrigin;
    final field = switch (slot.kind) {
      TrackKind.background || TrackKind.cg => 'image',
      TrackKind.character || TrackKind.cutin => 'name',
      TrackKind.music => 'key',
      _ => null,
    };
    final canReplace = origin != null && field != null;
    final picked = await showAkMenu<String>(
      context: context,
      anchorOffset: anchor,
      entries: [
        AkMenuEntry.header('${trackSlotLabel(slot)} · 第 ${column + 1} 列'),
        if (canReplace)
          const AkMenuEntry(
            value: 'replace',
            label: '替换该片段素材（保留原位置与过渡）',
            icon: Icons.swap_horiz,
          ),
        const AkMenuEntry(value: 'insert', label: '在此列插入状态更新', icon: Icons.add),
        const AkMenuEntry(
          value: 'append',
          label: '追加至当前片段之后',
          icon: Icons.skip_next,
        ),
      ],
    );
    if (!mounted || picked == null || origin == null) return;
    switch (picked) {
      case 'replace':
        widget.onReplace(origin.$1, field!, material);
      case 'insert':
        widget.onInsert(_timeline.columns[column].address, [
          command,
        ], material.asset);
      case 'append':
        widget.onInsert(_timeline.insertAfter(span.end - 1), [
          command,
        ], material.asset);
    }
  }

  void _split(TrackSpan span) => _splitAt(span, widget.playhead);

  void _trimAtPlayhead(TrackSpan span) => _trimAt(span, widget.playhead);

  double _rawBoundaryAt(Offset global) {
    final box = _boardKey.currentContext!.findRenderObject()! as RenderBox;
    return box.globalToLocal(global).dx / _unit;
  }

  void _startResize(
    TrackSpan span,
    TimelineResizeEdge edge,
    TimelineResizeBounds bounds,
    Offset global,
  ) {
    _cancelledByKey = false;
    _attachResizeKeyHandler();
    _updateResize(span, edge, bounds, global);
  }

  void _updateResize(
    TrackSpan span,
    TimelineResizeEdge edge,
    TimelineResizeBounds bounds,
    Offset global,
  ) {
    if (_cancelledByKey) return;
    final raw = _rawBoundaryAt(global);
    final target = bounds.snap(raw);
    final plan = target == bounds.originBoundary
        ? null
        : _timeline.planResize(span, edge, target);
    final blocked = bounds.blockedReasonFor(raw);
    setState(() {
      _resize = _ResizeSession(
        span: span,
        edge: edge,
        bounds: bounds,
        targetBoundary: target,
        globalPosition: global,
        plan: plan,
        blockedReason: blocked,
      );
    });
    _syncAutoScroll(global);
  }

  void _finishResize(
    TrackSpan span,
    TimelineResizeEdge edge,
    TimelineResizeBounds bounds,
    Offset global,
  ) {
    if (_cancelledByKey) {
      _cancelledByKey = false;
      _stopResizeCleanup();
      return;
    }
    final raw = _rawBoundaryAt(global);
    final target = bounds.snap(raw);
    final plan = target == bounds.originBoundary
        ? null
        : _timeline.planResize(span, edge, target);
    _stopResizeCleanup();
    setState(() => _resize = null);
    if (plan != null) {
      widget.onResize(plan);
    }
  }

  void _cancelResize() {
    _stopResizeCleanup();
    _cancelledByKey = false;
    if (_resize != null) {
      setState(() => _resize = null);
    }
  }

  void _attachResizeKeyHandler() {
    if (_keyboardListening) return;
    HardwareKeyboard.instance.addHandler(_handleResizeKey);
    _keyboardListening = true;
  }

  void _stopResizeCleanup() {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = null;
    if (_keyboardListening) {
      HardwareKeyboard.instance.removeHandler(_handleResizeKey);
      _keyboardListening = false;
    }
  }

  bool _handleResizeKey(KeyEvent event) {
    if (_resize == null) return false;
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      _cancelledByKey = true;
      _stopResizeCleanup();
      if (mounted) {
        setState(() => _resize = null);
      }
      return true;
    }
    return false;
  }

  double _autoScrollDelta(Offset global) {
    if (!_horizontal.hasClients) return 0;
    final ctx = _viewportKey.currentContext;
    if (ctx == null) return 0;
    final box = ctx.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return 0;
    const edgeZone = 48.0;
    final localX = box.globalToLocal(global).dx;
    final width = box.size.width;
    if (localX < edgeZone && _horizontal.offset > 0) {
      final ratio = ((edgeZone - localX) / edgeZone).clamp(0.2, 1.0);
      return -12.0 * ratio;
    }
    final maxExtent = _horizontal.position.maxScrollExtent;
    if (localX > width - edgeZone && _horizontal.offset < maxExtent) {
      final ratio = ((localX - (width - edgeZone)) / edgeZone).clamp(0.2, 1.0);
      return 12.0 * ratio;
    }
    return 0;
  }

  void _syncAutoScroll(Offset global) {
    final delta = _autoScrollDelta(global);
    if (delta == 0) {
      _autoScrollTimer?.cancel();
      _autoScrollTimer = null;
      return;
    }
    _autoScrollTimer ??= Timer.periodic(
      const Duration(milliseconds: 16),
      (_) => _tickAutoScroll(),
    );
  }

  void _tickAutoScroll() {
    final session = _resize;
    if (!mounted || session == null || !_horizontal.hasClients) {
      _autoScrollTimer?.cancel();
      _autoScrollTimer = null;
      return;
    }
    final delta = _autoScrollDelta(session.globalPosition);
    if (delta == 0) {
      _autoScrollTimer?.cancel();
      _autoScrollTimer = null;
      return;
    }
    final nextOffset = (_horizontal.offset + delta).clamp(
      0.0,
      _horizontal.position.maxScrollExtent,
    );
    if ((nextOffset - _horizontal.offset).abs() < 0.1) {
      _autoScrollTimer?.cancel();
      _autoScrollTimer = null;
      return;
    }
    _horizontal.jumpTo(nextOffset);
    _updateResize(
      session.span,
      session.edge,
      session.bounds,
      session.globalPosition,
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final wide = box.maxWidth >= 690;
      final useExternal = widget.externalInspector;
      final showSideColumn = wide && !useExternal;
      final compactInternal = !wide && !useExternal;
      final c = AkControlTheme.colorsOf(context);
      final roles = _roles;
      if (!roles.contains(_role)) _role = null;
      final rows = _rows.toList();
      // 投影与播放头共享地址。仅无外部检视面板的窄屏在轨道和来源参数间来回切换。
      final showInspector =
          compactInternal && _showInspector && widget.source != null;
      final toolbar = _toolbar(roles, useExternal: useExternal);
      return ColoredBox(
        color: c.bgSurface,
        child: Column(
          children: [
            if (!compactInternal)
              toolbar
            else
              SizedBox(
                height: 70,
                child: Row(
                  children: [
                    SizedBox(width: 124, child: Center(child: widget.monitor)),
                    Expanded(child: toolbar),
                  ],
                ),
              ),
            widget.materials,
            const AkDivider(),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: showInternalOrGrid(showInspector, rows)),
                  if (showSideColumn) ...[
                    const AkDivider(vertical: true),
                    SizedBox(
                      width: 230,
                      child: Column(
                        children: [
                          Flexible(
                            child: SizedBox(
                              height: _showInspector && widget.source != null
                                  ? 105
                                  : 135,
                              child: Center(child: widget.monitor),
                            ),
                          ),
                          if (_showInspector && widget.source != null)
                            Expanded(child: widget.inspector),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    },
  );

  Widget showInternalOrGrid(bool showInspector, List<TrackSlot> rows) =>
      showInspector ? widget.inspector : _grid(rows);

  Set<String> get _roles => {
    for (final entry in _timeline.tracks.entries)
      if (entry.key.kind == TrackKind.character)
        for (final span in entry.value) ...[
          characterTrackBase(span.initial.label),
          for (final marker in span.markers)
            characterTrackBase(marker.$2.label),
        ],
  };

  Widget _toolbar(Set<String> roles, {required bool useExternal}) {
    final c = AkControlTheme.colorsOf(context);
    final span = _selectedSpan;
    final useExternalPanel = useExternal;
    return SizedBox(
      height: 42,
      child: ListView(
        key: const ValueKey('timeline-toolbar'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        children: [
          Center(
            child: Text(
              '轨道 · 第 ${_timeline.scene + 1} 幕',
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: AkTypography.sm,
                fontWeight: FontWeight.w600,
                color: c.fg,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Center(
            child: AkSelect<String>(
              value: _filter?.name ?? '',
              size: AkControlSize.sm,
              onChanged: (value) => setState(
                () => _filter = (value == null || value.isEmpty)
                    ? null
                    : TrackKind.values.byName(value),
              ),
              items: [
                const AkMenuEntry(value: '', label: '全部类型'),
                for (final kind in TrackKind.values)
                  AkMenuEntry(value: kind.name, label: kind.label),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (roles.isNotEmpty)
            Center(
              child: AkSelect<String>(
                value: _role ?? '',
                size: AkControlSize.sm,
                onChanged: (value) => setState(
                  () => _role = (value == null || value.isEmpty) ? null : value,
                ),
                items: [
                  const AkMenuEntry(value: '', label: '全部角色'),
                  for (final role in roles)
                    AkMenuEntry(value: role, label: role),
                ],
              ),
            ),
          const SizedBox(width: 6),
          if (widget.affectedCount > 0 &&
              (!useExternalPanel || !widget.inspectorExpanded))
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  '影响 ${widget.affectedCount} 个分镜',
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.sm,
                    color: c.fgSecondary,
                  ),
                ),
              ),
            ),
          Center(
            child: AkIconButton(
              key: const ValueKey('timeline-only-active'),
              size: AkControlSize.sm,
              selected: _onlyActiveTracks,
              tooltip: _onlyActiveTracks ? '显示全部轨道' : '仅显示本幕有内容的轨道',
              onPressed: () =>
                  setState(() => _onlyActiveTracks = !_onlyActiveTracks),
              icon: _onlyActiveTracks
                  ? Icons.filter_alt
                  : Icons.filter_alt_outlined,
            ),
          ),
          Center(
            child: AkIconButton(
              key: const ValueKey('timeline-legend'),
              size: AkControlSize.sm,
              tooltip: '图例说明',
              onPressed: _showLegend,
              icon: Icons.info_outline,
            ),
          ),
          if (useExternalPanel) ...[
            if (widget.onToggleBoardCollapsed != null)
              Center(
                child: AkIconButton(
                  key: const ValueKey('timeline-focus-toggle'),
                  size: AkControlSize.sm,
                  selected: widget.boardCollapsed,
                  tooltip: widget.boardCollapsed ? '恢复故事板与滑轨分栏' : '专注滑轨（收起故事板）',
                  onPressed: widget.onToggleBoardCollapsed,
                  icon: widget.boardCollapsed
                      ? Icons.unfold_more
                      : Icons.vertical_align_top,
                ),
              ),
            if (widget.onToggleInspector != null)
              Center(
                child: AkIconButton(
                  key: const ValueKey('timeline-panel-toggle'),
                  size: AkControlSize.sm,
                  selected: widget.inspectorExpanded,
                  tooltip: widget.inspectorExpanded ? '收起右侧检视面板' : '展开右侧检视面板',
                  onPressed: widget.onToggleInspector,
                  icon: Icons.tune,
                ),
              ),
          ] else ...[
            if (widget.source != null)
              Center(
                child: AkIconButton(
                  size: AkControlSize.sm,
                  selected: _showInspector,
                  tooltip: _showInspector ? '收起来源参数' : '编辑来源参数（影响整段）',
                  onPressed: () =>
                      setState(() => _showInspector = !_showInspector),
                  icon: _showInspector
                      ? Icons.view_timeline_outlined
                      : Icons.tune,
                ),
              ),
            if (widget.source != null)
              Center(
                child: AkIconButton(
                  size: AkControlSize.sm,
                  tooltip: '在演出台定位来源',
                  onPressed: () => widget.onOpen(widget.source!),
                  icon: Icons.my_location,
                ),
              ),
            Center(
              child: AkIconButton(
                size: AkControlSize.sm,
                tooltip: '在播放头后插入状态更新（分割区间）',
                onPressed: span != null && widget.playhead + 1 < span.end
                    ? () => _split(span)
                    : null,
                icon: Icons.call_split,
              ),
            ),
            Center(
              child: AkIconButton(
                size: AkControlSize.sm,
                tooltip: '在播放头后裁尾',
                onPressed:
                    span != null &&
                        widget.playhead + 1 < span.end &&
                        clearTrack(span.slot) != null
                    ? () => _trimAtPlayhead(span)
                    : null,
                icon: Icons.content_cut,
              ),
            ),
            Center(
              child: AkIconButton(
                size: AkControlSize.sm,
                tooltip: '在此固化状态',
                onPressed: () => _freezeAt(widget.playhead),
                icon: Icons.push_pin_outlined,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _grid(List<TrackSlot> rows) {
    final c = AkControlTheme.colorsOf(context);
    return LayoutBuilder(
      builder: (context, box) {
        final headWidth = box.maxWidth < 400 ? 88.0 : 129.0;
        final width = math.max(
          _timeline.columns.length * _unit,
          box.maxWidth - headWidth,
        );
        final height = rows.length * _row;
        return Column(
          children: [
            SizedBox(
              height: _row,
              child: Row(
                children: [
                  SizedBox(
                    width: headWidth,
                    child: _header(
                      '分镜 / 指令',
                      '播放头 ${_timeline.columns[widget.playhead].globalEnd}',
                    ),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      controller: _horizontalRuler,
                      scrollDirection: Axis.horizontal,
                      physics: const NeverScrollableScrollPhysics(),
                      child: _ruler(width),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: headWidth,
                    child: SingleChildScrollView(
                      controller: _verticalHeaders,
                      physics: const NeverScrollableScrollPhysics(),
                      child: Column(
                        children: [
                          for (final slot in rows)
                            _header(trackSlotLabel(slot), switch (_timeline
                                .spanAt(slot, widget.playhead)
                                ?.at(widget.playhead)) {
                              final value? => _label(value),
                              _ => '—',
                            }, slot: slot),
                        ],
                      ),
                    ),
                  ),
                  Expanded(
                    child: Scrollbar(
                      controller: _horizontal,
                      thumbVisibility: true,
                      child: SingleChildScrollView(
                        key: _viewportKey,
                        controller: _horizontal,
                        scrollDirection: Axis.horizontal,
                        child: SizedBox(
                          key: _boardKey,
                          width: width,
                          child: SingleChildScrollView(
                            controller: _vertical,
                            child: SizedBox(
                              width: width,
                              height: height,
                              child: Stack(
                                clipBehavior: Clip.hardEdge,
                                children: [
                                  for (final (i, range)
                                      in _timeline.beats.indexed)
                                    Positioned(
                                      left: range.$1 * _unit,
                                      width: (range.$2 - range.$1) * _unit,
                                      top: 0,
                                      bottom: 0,
                                      child: IgnorePointer(
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            color: i.isEven
                                                ? c.bgSurface2
                                                : c.bgSurface,
                                            border: Border(
                                              left: BorderSide(
                                                color: c.borderSubtle,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  for (final (i, slot) in rows.indexed)
                                    Positioned(
                                      left: 0,
                                      right: 0,
                                      top: i * _row,
                                      height: _row,
                                      child: _track(slot),
                                    ),
                                  Positioned(
                                    left: (widget.playhead + .5) * _unit,
                                    top: 0,
                                    bottom: 0,
                                    child: IgnorePointer(
                                      child: ColoredBox(
                                        color: c.accent,
                                        child: const SizedBox(width: 2),
                                      ),
                                    ),
                                  ),
                                  if (_resize case final session?)
                                    ..._resizeOverlay(
                                      session,
                                      rows,
                                      width,
                                      height,
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _header(String name, String value, {TrackSlot? slot}) {
    final c = AkControlTheme.colorsOf(context);
    final Widget content = Container(
      height: _row,
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.borderSubtle)),
      ),
      child: Tooltip(
        message: '$name · $value',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: AkTypography.sm,
                fontWeight: FontWeight.w600,
                color: c.fg,
              ),
            ),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: 10,
                height: 1.1,
                color: c.fgMuted,
              ),
            ),
          ],
        ),
      ),
    );
    if (slot == null) return content;
    final activeChar = slot.kind == TrackKind.character
        ? _timeline.spanAt(slot, widget.playhead)?.at(widget.playhead)
        : null;
    final activeRole = activeChar == null
        ? null
        : characterTrackBase(activeChar.label);
    return AkContextMenuRegion<String>(
      key: ValueKey(('timeline-header', slot)),
      enableLongPress: true,
      itemBuilder: (_, _) => [
        AkMenuEntry.header(name),
        AkMenuEntry(
          value: 'filter_kind',
          label: _filter == slot.kind ? '显示全部轨道类型' : '仅看「${slot.kind.label}」轨道',
          icon: _filter == slot.kind
              ? Icons.filter_alt_off_outlined
              : Icons.filter_alt_outlined,
        ),
        if (activeRole != null && activeRole.isNotEmpty)
          AkMenuEntry(
            value: 'filter_role',
            label: _role == activeRole ? '显示全部角色' : '仅看角色「$activeRole」',
            icon: Icons.person_search_outlined,
          ),
        if (_filter != null || _role != null) ...[
          const AkMenuEntry.divider(),
          const AkMenuEntry(
            value: 'reset_filter',
            label: '重置全部筛选',
            icon: Icons.restart_alt,
          ),
        ],
      ],
      onSelected: (action) => setState(() {
        switch (action) {
          case 'filter_kind':
            _filter = _filter == slot.kind ? null : slot.kind;
          case 'filter_role':
            _role = _role == activeRole ? null : activeRole;
          case 'reset_filter':
            _filter = null;
            _role = null;
        }
      }),
      child: content,
    );
  }

  Future<void> _showLegend() => showAkDialog<void>(
    context: context,
    builder: (context) => AkDialog(
      title: '轨道图例',
      size: AkDialogSize.sm,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _legendRow(Icons.content_copy, '斜纹：状态从上一幕继承而来，本幕没有重新入场。'),
          _legendRow(Icons.change_circle_outlined, '圆点：片段内的状态更新点，点击可定位到对应指令。'),
          _legendRow(Icons.push_pin, '图钉：固化状态的写入位置，音乐与循环音效会从这里重新起播。'),
        ],
      ),
      actions: [
        AkButton(
          label: '知道了',
          variant: AkButtonVariant.primary,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    ),
  );

  Widget _legendRow(IconData icon, String text) {
    final c = AkControlTheme.colorsOf(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: c.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: AkTypography.sm,
                color: c.fgSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _ruler(double width) {
    final c = AkControlTheme.colorsOf(context);
    var contextColumn = widget.playhead;
    return SizedBox(
      width: width,
      height: _row,
      child: AkContextMenuRegion<String>(
        key: const ValueKey('timeline-ruler'),
        enableLongPress: true,
        onBeforeOpen: (global) {
          contextColumn = _columnFromGlobal(global);
          widget.onSeek(_timeline.columns[contextColumn].address);
        },
        itemBuilder: (_, _) {
          final address = _timeline.columns[contextColumn].address;
          final beatTitle =
              widget.project.scenes[_timeline.scene].beats[address.beat].title;
          return [
            AkMenuEntry.header('分镜 ${address.beat + 1} · $beatTitle'),
            const AkMenuEntry(
              value: 'open',
              label: '在演出台打开此分镜',
              icon: Icons.open_in_new,
            ),
            if (widget.onInsertBeatAfter != null)
              const AkMenuEntry(
                value: 'insert_beat',
                label: '在此镜后插入新分镜',
                icon: Icons.post_add,
              ),
            const AkMenuEntry(
              value: 'freeze',
              label: '在此处固化全部状态',
              icon: Icons.push_pin_outlined,
            ),
          ];
        },
        onSelected: (action) {
          final address = _timeline.columns[contextColumn].address;
          switch (action) {
            case 'open':
              widget.onOpen(address);
            case 'insert_beat':
              widget.onInsertBeatAfter?.call(address.beat);
            case 'freeze':
              _freezeAt(contextColumn);
          }
        },
        child: Stack(
          children: [
            for (final (index, range) in _timeline.beats.indexed)
              Positioned(
                left: range.$1 * _unit,
                width: (range.$2 - range.$1) * _unit,
                top: 0,
                bottom: 0,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '${index + 1} · ${widget.project.scenes[_timeline.scene].beats[index].title} · 约${(_timeline.secondsAt(range.$2) - _timeline.secondsAt(range.$1)).toStringAsFixed(1)}s',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.overline,
                        color: c.fgSecondary,
                      ),
                    ),
                  ),
                ),
              ),
            for (final column in _freezeColumns)
              Positioned(
                left: column * _unit,
                top: 1,
                child: IgnorePointer(
                  child: Tooltip(
                    message: '固化点',
                    child: Icon(Icons.push_pin, size: 12, color: c.accent),
                  ),
                ),
              ),
            Positioned.fill(child: _seekSurface()),
          ],
        ),
      ),
    );
  }

  Widget _seekSurface({TrackSlot? slot}) {
    final gesture = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: (event) => widget.onSeek(
        _timeline.columns[_columnAt(event.localPosition.dx)].address,
      ),
      onDoubleTapDown: (event) => widget.onOpen(
        _timeline.columns[_columnAt(event.localPosition.dx)].address,
      ),
      onDoubleTap: () {},
    );
    if (slot == null) return gesture;
    var contextColumn = widget.playhead;
    return AkContextMenuRegion<String>(
      enableLongPress: true,
      onBeforeOpen: (global) {
        contextColumn = _columnFromGlobal(global);
        widget.onSeek(_timeline.columns[contextColumn].address);
      },
      itemBuilder: (_, _) {
        final occupied = _timeline.spanAt(slot, contextColumn) != null;
        final mediaType = slot.kind.media;
        return [
          AkMenuEntry.header(trackSlotLabel(slot)),
          if (mediaType != null &&
              !occupied &&
              widget.onPickInsertMedia != null)
            AkMenuEntry(
              value: 'insert_media',
              label: '在此处插入${trackSlotLabel(slot)}…',
              icon: mediaType == FieldType.music
                  ? Icons.music_note_outlined
                  : Icons.add_photo_alternate_outlined,
            ),
          if (occupied && clearTrack(slot) != null)
            const AkMenuEntry(
              value: 'clear_here',
              label: '在此处退场 / 清场',
              icon: Icons.layers_clear_outlined,
            ),
          const AkMenuEntry(
            value: 'freeze',
            label: '在此处固化全部状态',
            icon: Icons.push_pin_outlined,
          ),
          const AkMenuEntry(
            value: 'open',
            label: '在演出台打开此处',
            icon: Icons.open_in_new,
          ),
        ];
      },
      onSelected: (action) {
        final address = _timeline.columns[contextColumn].address;
        switch (action) {
          case 'insert_media':
            unawaited(
              widget.onPickInsertMedia?.call(
                slot,
                _timeline.insertAfter(contextColumn),
              ),
            );
          case 'clear_here':
            final clearCmd = clearTrack(slot);
            if (clearCmd != null) {
              widget.onInsert(_timeline.insertAfter(contextColumn), [clearCmd]);
            }
          case 'freeze':
            _freezeAt(contextColumn);
          case 'open':
            widget.onOpen(address);
        }
      },
      child: gesture,
    );
  }

  Widget _track(TrackSlot slot) {
    final c = AkControlTheme.colorsOf(context);
    return DecoratedBox(
      key: ValueKey(('timeline-lane', slot)),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.borderSubtle)),
      ),
      child: Stack(
        children: [
          Positioned.fill(child: _seekSurface(slot: slot)),
          if (slot.kind == TrackKind.dialogue)
            for (final tick in _timeline.ticks)
              _tick(tick.column, tick.label, tick.speaker),
          for (final (column, event)
              in _timeline.events[slot] ?? const <(int, TrackValue)>[])
            _tick(
              column,
              _label(event),
              '',
              tooltip: _tooltip(event, slot.kind),
              source: event.source,
              missing:
                  event.mediaOrigin != null && widget.missing(event, slot.kind),
            ),
          for (final span in _timeline.tracks[slot] ?? const <TrackSpan>[])
            if (_matchesRole(span)) _clip(span),
          if (slot.kind.media case final type?)
            Positioned.fill(
              child: DragTarget<TimelineMaterial>(
                key: ValueKey(('timeline-drop', slot)),
                onWillAcceptWithDetails: (details) =>
                    details.data.type == type && _resize == null,
                onMove: (details) {
                  final column = _columnFromGlobal(details.offset);
                  if (_dropColumn != column) {
                    setState(() => _dropColumn = column);
                  }
                },
                onLeave: (_) {
                  if (_dropColumn != null) setState(() => _dropColumn = null);
                },
                onAcceptWithDetails: (details) {
                  final column = _columnFromGlobal(details.offset);
                  setState(() => _dropColumn = null);
                  final material = details.data;
                  final command = trackMaterialCommand(slot, material.key);
                  if (command == null) return;
                  final span = _timeline.spanAt(slot, column);
                  if (span == null) {
                    widget.onInsert(_addressBefore(column), [
                      command,
                    ], material.asset);
                    return;
                  }
                  unawaited(
                    _showDropContextMenu(
                      slot,
                      span,
                      column,
                      material,
                      command,
                      details.offset,
                    ),
                  );
                },
                builder: (context, candidates, rejected) {
                  final active =
                      candidates.isNotEmpty ||
                      rejected.whereType<TimelineMaterial>().any(
                        (m) => m.type == type,
                      );
                  final column = _dropColumn ?? widget.playhead;
                  final occupied = _timeline.spanAt(slot, column) != null;
                  final color = occupied ? c.warning : c.accent;
                  return IgnorePointer(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (active) ...[
                          ColoredBox(color: color.withValues(alpha: .18)),
                          Positioned(
                            left: column * _unit,
                            top: 0,
                            bottom: 0,
                            width: 2,
                            child: ColoredBox(
                              key: ValueKey((
                                'timeline-insertion',
                                slot,
                                occupied,
                              )),
                              color: color,
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _tick(
    int column,
    String label,
    String speaker, {
    String? tooltip,
    TrackAddress? source,
    bool missing = false,
  }) {
    final c = AkControlTheme.colorsOf(context);
    final palette = AkTrackPalette.of(c);
    final color = speaker.isEmpty
        ? c.bgSurface2
        : AkTrackPalette.speakerColor(speaker, isLight: c.isLight);
    final targetAddress = source ?? _addressBefore(column);
    final canDelete =
        widget.onDeleteCommand != null && targetAddress.command >= 0;
    return Positioned(
      left: column * _unit + 2,
      width: _unit - 3,
      top: 3,
      bottom: 3,
      child: AkContextMenuRegion<String>(
        enableLongPress: true,
        onBeforeOpen: (_) {
          final cursor = _timeline.columns[column].address;
          if (source == null) {
            widget.onSeek(cursor);
          } else {
            widget.onSelectSource(cursor, source);
            setState(() => _showInspector = true);
          }
        },
        itemBuilder: (_, _) => [
          AkMenuEntry.header(speaker.isEmpty ? label : '$speaker · $label'),
          const AkMenuEntry(
            value: 'open',
            label: '在演出台打开',
            icon: Icons.open_in_new,
          ),
          const AkMenuEntry(
            value: 'freeze',
            label: '在此处固化全部状态',
            icon: Icons.push_pin_outlined,
          ),
          if (canDelete) ...[
            const AkMenuEntry.divider(),
            const AkMenuEntry(
              value: 'delete',
              label: '删除此指令',
              icon: Icons.delete_outline,
              danger: true,
            ),
          ],
        ],
        onSelected: (action) {
          switch (action) {
            case 'open':
              widget.onOpen(targetAddress);
            case 'freeze':
              _freezeAt(column);
            case 'delete':
              widget.onDeleteCommand?.call(targetAddress);
          }
        },
        child: Tooltip(
          message: tooltip ?? (speaker.isEmpty ? label : '$speaker · $label'),
          child: Material(
            color: color,
            child: InkWell(
              onTap: () {
                final cursor = _timeline.columns[column].address;
                if (source == null) {
                  widget.onSeek(cursor);
                } else {
                  widget.onSelectSource(cursor, source);
                  setState(() => _showInspector = true);
                }
              },
              onDoubleTap: () =>
                  widget.onOpen(_timeline.columns[column].address),
              child: CustomPaint(
                painter: missing
                    ? AkHatchPainter(
                        color: c.danger,
                        stripeWidth: 1.5,
                        gap: 6.5,
                      )
                    : null,
                child: Center(
                  child: Text(
                    speaker.isEmpty ? label : speaker,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: 10,
                      color: speaker.isEmpty ? c.fgSecondary : palette.clipFg,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _resizeOverlay(
    _ResizeSession session,
    List<TrackSlot> rows,
    double boardWidth,
    double boardHeight,
  ) {
    final c = AkControlTheme.colorsOf(context);
    final plan = session.plan;
    final rowIndex = rows.indexOf(session.span.slot);
    final isWarning =
        plan != null && (plan.crossesBranch || plan.removesTimedClear);
    final lineColor = session.blockedReason != null
        ? c.danger
        : isWarning
        ? c.warning
        : plan?.actionKind == TimelineResizeActionKind.insertClear
        ? c.danger
        : c.accent;

    final overlays = <Widget>[];
    if (rowIndex >= 0) {
      final rowTop = rowIndex * _row + 3;
      const boxHeight = _row - 6;

      if (plan != null &&
          plan.adjacentPreviewStart != null &&
          plan.adjacentPreviewEnd != null &&
          plan.adjacentPreviewEnd! > plan.adjacentPreviewStart!) {
        final adjLeft = plan.adjacentPreviewStart! * _unit;
        final adjWidth =
            (plan.adjacentPreviewEnd! - plan.adjacentPreviewStart!) * _unit;
        overlays.add(
          Positioned(
            left: adjLeft,
            top: rowTop,
            width: adjWidth,
            height: boxHeight,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: c.accent.withValues(alpha: 0.14),
                  border: Border.all(
                    color: c.accent.withValues(alpha: 0.65),
                    width: 1.5,
                  ),
                ),
              ),
            ),
          ),
        );
      }

      final previewStart = plan?.previewStart ?? session.span.start;
      final previewEnd = plan?.previewEnd ?? session.span.end;
      final collapsedAtEnd = previewStart >= previewEnd;
      final previewLeft = collapsedAtEnd
          ? math.max(0.0, previewEnd * _unit - 8.0)
          : previewStart * _unit;
      final previewWidth = collapsedAtEnd
          ? 8.0
          : math.max(8.0, (previewEnd - previewStart) * _unit);
      overlays.add(
        Positioned(
          left: previewLeft,
          top: rowTop,
          width: previewWidth,
          height: boxHeight,
          child: IgnorePointer(
            child: DecoratedBox(
              key: const ValueKey('timeline-resize-preview'),
              decoration: BoxDecoration(
                color: lineColor.withValues(alpha: 0.22),
                border: Border.all(color: lineColor, width: 2),
              ),
            ),
          ),
        ),
      );
    }

    final lineX = (session.targetBoundary * _unit - 1)
        .clamp(0.0, math.max(0.0, boardWidth - 2))
        .toDouble();
    overlays.add(
      Positioned(
        left: lineX,
        top: 0,
        bottom: 0,
        child: IgnorePointer(
          child: ColoredBox(
            key: const ValueKey('timeline-resize-line'),
            color: lineColor,
            child: const SizedBox(width: 2),
          ),
        ),
      ),
    );

    final badgeText = switch ((session.blockedReason, plan)) {
      (final reason?, _) => reason,
      (_, final activePlan?) =>
        activePlan.crossesBranch
            ? '${activePlan.summary} · 覆盖 ${activePlan.previewEnd - activePlan.previewStart} 列 · 约${(_timeline.secondsAt(activePlan.previewEnd) - _timeline.secondsAt(activePlan.previewStart)).toStringAsFixed(1)}s · ⚠ 跨越分支/跳转'
            : '${activePlan.summary} · 覆盖 ${activePlan.previewEnd - activePlan.previewStart} 列 · 约${(_timeline.secondsAt(activePlan.previewEnd) - _timeline.secondsAt(activePlan.previewStart)).toStringAsFixed(1)}s',
      _ => null,
    };
    if (badgeText != null) {
      const badgeMaxWidth = 260.0;
      const badgeHeight = 24.0;
      final preferredLeft = session.targetBoundary * _unit + 6;
      final badgeLeft = preferredLeft + badgeMaxWidth > boardWidth
          ? math.max(4.0, session.targetBoundary * _unit - badgeMaxWidth - 6)
          : preferredLeft;
      final preferredTop = rowIndex >= 1
          ? rowIndex * _row + 4
          : math.min(boardHeight - badgeHeight - 4, (rowIndex + 2) * _row + 4);
      overlays.add(
        Positioned(
          left: badgeLeft,
          top: math.max(
            2.0,
            math.min(preferredTop, boardHeight - badgeHeight - 4),
          ),
          child: IgnorePointer(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: badgeMaxWidth),
              child: DecoratedBox(
                key: const ValueKey('timeline-resize-badge'),
                decoration: BoxDecoration(
                  color: c.bgOverlay,
                  border: Border.all(color: lineColor),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  child: Text(
                    badgeText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: c.fg,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return overlays;
  }

  Widget _clip(TrackSpan span) {
    final c = AkControlTheme.colorsOf(context);
    final palette = AkTrackPalette.of(c);
    final initial = span.initial;
    final inherited = initial.source.scene != _timeline.scene;
    final selected =
        widget.source != null &&
        (initial.dependsOn(widget.source!) ||
            span.markers.any((marker) => marker.$2.dependsOn(widget.source!)));
    final missing = widget.missing(initial, span.slot.kind);
    final type = span.slot.kind.media;
    final media = initial.mediaOrigin;
    final canReplace =
        media != null &&
        widget
                .project
                .scenes[media.$1.scene]
                .beats[media.$1.beat]
                .commands[media.$1.command]
                .raw ==
            null;
    final color = _color(span.slot.kind);
    final width = (span.end - span.start) * _unit;
    final fg = switch (span.slot.kind) {
      TrackKind.background => c.fg,
      TrackKind.blocker || TrackKind.curtain => c.fg,
      _ => palette.clipFg,
    };
    final startBounds = _timeline.resizeBounds(span, TimelineResizeEdge.start);
    final endBounds = _timeline.resizeBounds(span, TimelineResizeEdge.end);
    final canResizeStart = startBounds.canResize;
    final canResizeEnd = endBounds.canResize;
    final handleWidth = width <= _unit ? 8.0 : 10.0;
    final resizingThis = _resize != null && identical(_resize!.span, span);
    final content = Material(
      color: color,
      child: CustomPaint(
        painter: inherited || missing
            ? AkHatchPainter(
                color: missing ? c.danger : fg.withValues(alpha: 0.35),
                stripeWidth: 1.5,
                gap: 6.5,
              )
            : null,
        child: Listener(
          onPointerDown: (event) => _clipColumn =
              (span.start + (event.localPosition.dx / _unit).floor()).clamp(
                span.start,
                span.end - 1,
              ),
          onPointerCancel: (_) => _clipColumn = null,
          child: InkWell(
            onTap: () {
              final column =
                  _clipColumn ??
                  widget.playhead.clamp(span.start, span.end - 1);
              _clipColumn = null;
              widget.onSelectSource(
                _timeline.columns[column].address,
                initial.source,
              );
              setState(() {
                _slot = span.slot;
                _showInspector = true;
              });
            },
            onDoubleTap: () {
              final column =
                  _clipColumn ??
                  widget.playhead.clamp(span.start, span.end - 1);
              _clipColumn = null;
              widget.onOpen(_timeline.columns[column].address);
            },
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                canResizeStart ? handleWidth : 5,
                0,
                canResizeEnd ? handleWidth : 5,
                0,
              ),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '${missing
                      ? '缺失 · '
                      : inherited
                      ? '继承 · '
                      : ''}${_label(initial)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: fg, fontSize: 11),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    var clipContextColumn = widget.playhead.clamp(span.start, span.end - 1);
    final clipLabel = _label(initial).isEmpty
        ? trackSlotLabel(span.slot)
        : '${trackSlotLabel(span.slot)} · ${_label(initial)}';
    final clipInteractiveContent = AkContextMenuRegion<String>(
      key: ValueKey(('timeline-clip', span.slot, span.start)),
      enableLongPress: true,
      onBeforeOpen: (global) {
        clipContextColumn = _columnFromGlobal(
          global,
          min: span.start,
          max: span.end - 1,
        );
        widget.onSelectSource(
          _timeline.columns[clipContextColumn].address,
          initial.source,
        );
        setState(() {
          _slot = span.slot;
          _showInspector = true;
        });
      },
      itemBuilder: (_, _) {
        final canSplitHere = clipContextColumn + 1 < span.end;
        final canTrimHere = canSplitHere && clearTrack(span.slot) != null;
        final mergeAddress = _timeline.mergeAfterAddress(span);
        return [
          AkMenuEntry.header(clipLabel),
          const AkMenuEntry(
            value: 'open_source',
            label: '在演出台定位来源',
            icon: Icons.my_location,
          ),
          const AkMenuEntry(
            value: 'open_here',
            label: '在演出台打开此处',
            icon: Icons.open_in_new,
          ),
          const AkMenuEntry.divider(),
          AkMenuEntry(
            value: 'split',
            label: '在此处分割更新',
            icon: Icons.call_split,
            enabled: canSplitHere,
          ),
          AkMenuEntry(
            value: 'trim',
            label: '在此处裁尾',
            icon: Icons.content_cut,
            enabled: canTrimHere,
          ),
          AkMenuEntry(
            value: 'merge_after',
            label: '移除中间退场并合并区间',
            icon: Icons.merge,
            enabled: mergeAddress != null,
          ),
          if (type != null && canReplace && widget.onPickReplaceMedia != null)
            const AkMenuEntry(
              value: 'replace_media',
              label: '替换素材…',
              icon: Icons.swap_horiz,
            ),
          const AkMenuEntry(
            value: 'freeze',
            label: '在此处固化全部状态',
            icon: Icons.push_pin_outlined,
          ),
          if (!inherited && widget.onDeleteCommand != null) ...[
            const AkMenuEntry.divider(),
            const AkMenuEntry(
              value: 'delete_source',
              label: '删除来源指令',
              icon: Icons.delete_outline,
              danger: true,
            ),
          ],
        ];
      },
      onSelected: (action) {
        switch (action) {
          case 'open_source':
            widget.onOpen(initial.source);
          case 'open_here':
            widget.onOpen(_timeline.columns[clipContextColumn].address);
          case 'split':
            _splitAt(span, clipContextColumn);
          case 'trim':
            _trimAt(span, clipContextColumn);
          case 'merge_after':
            final mergeAddress = _timeline.mergeAfterAddress(span);
            if (mergeAddress != null) {
              widget.onDeleteCommand?.call(mergeAddress);
            }
          case 'replace_media':
            if (media != null && type != null) {
              unawaited(
                widget.onPickReplaceMedia?.call(media.$1, media.$2, type),
              );
            }
          case 'freeze':
            _freezeAt(clipContextColumn);
          case 'delete_source':
            widget.onDeleteCommand?.call(initial.source);
        }
      },
      child: content,
    );
    return Positioned(
      left: span.start * _unit,
      top: 3,
      bottom: 3,
      width: width,
      child: Opacity(
        opacity: resizingThis ? 0.45 : 1.0,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            border: selected ? Border.all(color: c.accent, width: 2) : null,
          ),
          child: Stack(
            children: [
              Positioned.fill(
                child: Tooltip(
                  message: _tooltip(
                    initial,
                    span.slot.kind,
                    inherited: inherited,
                  ),
                  child: type != null && canReplace
                      ? DragTarget<TimelineMaterial>(
                          onWillAcceptWithDetails: (details) =>
                              _resize == null && details.data.type == type,
                          onAcceptWithDetails: (details) => widget.onReplace(
                            media.$1,
                            media.$2,
                            details.data,
                          ),
                          builder: (context, candidates, rejected) =>
                              candidates.isEmpty
                              ? clipInteractiveContent
                              : ColoredBox(
                                  color: c.accent,
                                  child: Padding(
                                    padding: const EdgeInsets.all(2),
                                    child: clipInteractiveContent,
                                  ),
                                ),
                        )
                      : clipInteractiveContent,
                ),
              ),
              for (final (column, marker) in span.markers)
                Positioned(
                  left: (column - span.start) * _unit,
                  width: 13,
                  top: 0,
                  bottom: 0,
                  child: AkContextMenuRegion<String>(
                    enableLongPress: true,
                    onBeforeOpen: (_) {
                      widget.onSelectSource(
                        _timeline.columns[column].address,
                        marker.source,
                      );
                      setState(() {
                        _slot = span.slot;
                        _showInspector = true;
                      });
                    },
                    itemBuilder: (_, _) => [
                      const AkMenuEntry.header('立绘状态更新'),
                      const AkMenuEntry(
                        value: 'open_source',
                        label: '在演出台定位此更新',
                        icon: Icons.my_location,
                      ),
                      if (widget.onDeleteCommand != null) ...[
                        const AkMenuEntry.divider(),
                        const AkMenuEntry(
                          value: 'delete',
                          label: '删除此状态更新',
                          icon: Icons.delete_outline,
                          danger: true,
                        ),
                      ],
                    ],
                    onSelected: (action) {
                      switch (action) {
                        case 'open_source':
                          widget.onOpen(marker.source);
                        case 'delete':
                          widget.onDeleteCommand?.call(marker.source);
                      }
                    },
                    child: Tooltip(
                      message: '立绘状态更新 · ${_tooltip(marker, span.slot.kind)}',
                      child: InkWell(
                        onTap: () {
                          widget.onSelectSource(
                            _timeline.columns[column].address,
                            marker.source,
                          );
                          setState(() {
                            _slot = span.slot;
                            _showInspector = true;
                          });
                        },
                        child: Center(
                          child: ColoredBox(
                            color:
                                widget.source != null &&
                                        marker.dependsOn(widget.source!) ||
                                    widget.missing(marker, span.slot.kind)
                                ? c.danger
                                : fg,
                            child: const SizedBox(width: 3, height: 16),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (canResizeStart)
                _resizeHandle(
                  span: span,
                  edge: TimelineResizeEdge.start,
                  bounds: startBounds,
                  width: handleWidth,
                  fg: fg,
                  active:
                      resizingThis && _resize!.edge == TimelineResizeEdge.start,
                ),
              if (canResizeEnd)
                _resizeHandle(
                  span: span,
                  edge: TimelineResizeEdge.end,
                  bounds: endBounds,
                  width: handleWidth,
                  fg: fg,
                  active:
                      resizingThis && _resize!.edge == TimelineResizeEdge.end,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _resizeHandle({
    required TrackSpan span,
    required TimelineResizeEdge edge,
    required TimelineResizeBounds bounds,
    required double width,
    required Color fg,
    required bool active,
  }) {
    final c = AkControlTheme.colorsOf(context);
    final isStart = edge == TimelineResizeEdge.start;
    final tooltip = isStart
        ? (bounds.canMoveLeft && bounds.canMoveRight
              ? '拖动调整起点（提前或延后）'
              : bounds.canMoveLeft
              ? '向左拖动提前起点'
              : '向右拖动延后起点')
        : (bounds.canMoveLeft && bounds.canMoveRight
              ? '拖动调整终点（缩短或延长）'
              : bounds.canMoveRight
              ? '向右拖动延长区间'
              : '向左拖动裁尾');
    return Positioned(
      left: isStart ? 0 : null,
      right: isStart ? null : 0,
      top: 0,
      bottom: 0,
      width: width,
      child: Tooltip(
        message: tooltip,
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeColumn,
          child: GestureDetector(
            key: ValueKey((
              isStart ? 'timeline-trim-start' : 'timeline-trim',
              span.slot,
              span.start,
            )),
            dragStartBehavior: DragStartBehavior.down,
            behavior: HitTestBehavior.opaque,
            onHorizontalDragStart: (event) =>
                _startResize(span, edge, bounds, event.globalPosition),
            onHorizontalDragUpdate: (event) =>
                _updateResize(span, edge, bounds, event.globalPosition),
            onHorizontalDragEnd: (event) =>
                _finishResize(span, edge, bounds, event.globalPosition),
            onHorizontalDragCancel: _cancelResize,
            child: Center(
              child: ColoredBox(
                color: active ? c.accent : fg.withValues(alpha: .55),
                child: SizedBox(width: active ? 3 : 2, height: 12),
              ),
            ),
          ),
        ),
      ),
    );
  }

  int? _clipColumn;
}

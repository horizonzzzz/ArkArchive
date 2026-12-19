import 'dart:math' as math;

import 'package:arknights_story_player/story_player/script.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

typedef TrackAddress = ({int scene, int beat, int command});
typedef TrackSlot = ({TrackKind kind, String id});

enum TrackKind {
  dialogue('对白'),
  background('背景', FieldType.background),
  cg('CG', FieldType.cg),
  character('立绘', FieldType.character),
  cutin('切入', FieldType.character),
  subtitle('舞台文字'),
  music('BGM', FieldType.music),
  sound('音效'),
  effect('持续特效'),
  camera('镜头'),
  curtain('幕布'),
  blocker('遮罩');

  const TrackKind(this.label, [this.media]);
  final String label;
  final FieldType? media;
}

String trackSlotLabel(TrackSlot slot) {
  if (slot.id.isEmpty) return slot.kind.label;
  if (slot.kind == TrackKind.camera) {
    return switch (slot.id) {
      'grayscale' => '镜头 灰度',
      'inverse' => '镜头 反色',
      'shake' => '镜头 震动',
      'focus:bg' => '景深 背景',
      'focus:char' => '景深 立绘',
      'focus:cg' => '景深 CG',
      'focus:lbg' => '景深 大背景',
      final other when other.startsWith('focus:cgitem:') =>
        '景深 道具 ${other.substring('focus:cgitem:'.length)}',
      final other => '${slot.kind.label} $other',
    };
  }
  if (slot.kind == TrackKind.curtain) {
    return switch (slot.id) {
      '0' => '幕布 上',
      '1' => '幕布 右上',
      '2' => '幕布 右',
      '3' => '幕布 右下',
      '4' => '幕布 下',
      '5' => '幕布 左下',
      '6' => '幕布 左',
      '7' => '幕布 左上',
      final other => '${slot.kind.label} $other',
    };
  }
  return '${slot.kind.label} ${slot.kind == TrackKind.character ? slot.id.toUpperCase() : slot.id}';
}

class TrackValue {
  const TrackValue(
    this.label,
    this.source,
    this.field,
    this.command, {
    this.previousMedia,
    this.fieldSources = const {},
  });
  final String label;
  final TrackAddress source;
  final String? field;
  final EditCommand command;
  final (TrackAddress, String)? previousMedia;
  final Map<String, TrackAddress> fieldSources;

  (TrackAddress, String)? get mediaOrigin =>
      field == null ? previousMedia : (source, field!);

  bool dependsOn(TrackAddress address) =>
      source == address ||
      mediaOrigin?.$1 == address ||
      fieldSources.containsValue(address);
}

/// 轨道片段在右边界结束的原因，用于决定右柄能否向右延长覆盖范围。
enum SpanEndKind {
  /// 持续至本幕末尾并向下一幕继承。
  sceneEnd,

  /// 被一条仅关闭本槽位的专属清除指令截断。
  dedicatedClear,

  /// 被多轨批量清除或旧版双人立绘等耦合指令截断。
  sharedClear,

  /// 被同轨的下一条新片段（入场、切换、运镜或音量更新）截断。
  nextSpan,

  /// 被同轨的单次瞬时事件（非循环音效或有限时长震动）截断。
  trackEvent,
}

class SpanEndInfo {
  const SpanEndInfo(
    this.kind, {
    this.column,
    this.address,
    this.command,
    this.tag,
  });

  const SpanEndInfo.sceneEnd()
    : kind = SpanEndKind.sceneEnd,
      column = null,
      address = null,
      command = null,
      tag = null;

  final SpanEndKind kind;
  final int? column;
  final TrackAddress? address;
  final EditCommand? command;
  final String? tag;
}

enum TimelineResizeEdge { start, end }

enum TimelineResizeActionKind {
  insertClear,
  moveClear,
  removeClear,
  moveSource,
}

class TimelineResizeBounds {
  const TimelineResizeBounds({
    required this.edge,
    required this.originBoundary,
    required this.validBoundaries,
    required this.minBoundary,
    required this.maxBoundary,
    this.blockedBeforeReason,
    this.blockedAfterReason,
  });

  final TimelineResizeEdge edge;
  final int originBoundary;
  final List<int> validBoundaries;
  final int minBoundary;
  final int maxBoundary;
  final String? blockedBeforeReason;
  final String? blockedAfterReason;

  bool get canResize => validBoundaries.isNotEmpty;
  bool get canMoveLeft => validBoundaries.any((b) => b < originBoundary);
  bool get canMoveRight => validBoundaries.any((b) => b > originBoundary);

  /// 将浮点列坐标吸附到最近的合法边界（包含原位 [originBoundary]）。
  int snap(double rawBoundary) {
    final candidates = [...validBoundaries, originBoundary];
    var best = originBoundary;
    var bestDist = (originBoundary - rawBoundary).abs();
    for (final candidate in candidates) {
      final dist = (candidate - rawBoundary).abs();
      if (dist < bestDist ||
          (dist == bestDist &&
              (candidate - originBoundary).abs() <
                  (best - originBoundary).abs())) {
        best = candidate;
        bestDist = dist;
      }
    }
    return best;
  }

  /// 当指针越过可调极值时返回阻挡原因。
  String? blockedReasonFor(double rawBoundary) {
    if (rawBoundary < minBoundary - 0.35) return blockedBeforeReason;
    if (rawBoundary > maxBoundary + 0.35) return blockedAfterReason;
    return null;
  }
}

class TimelineResizePlan {
  const TimelineResizePlan({
    required this.span,
    required this.edge,
    required this.targetBoundary,
    required this.actionKind,
    required this.previewStart,
    required this.previewEnd,
    required this.summary,
    required this.nextSelectedSource,
    this.adjacentPreviewStart,
    this.adjacentPreviewEnd,
    this.removeAddress,
    this.insertAddress,
    this.insertCommand,
    this.stripNameReentries = const [],
    this.crossesBranch = false,
    this.removesTimedClear = false,
  });

  final TrackSpan span;
  final TimelineResizeEdge edge;
  final int targetBoundary;
  final TimelineResizeActionKind actionKind;
  final int previewStart;
  final int previewEnd;
  final int? adjacentPreviewStart;
  final int? adjacentPreviewEnd;
  final String summary;
  final TrackAddress nextSelectedSource;
  final TrackAddress? removeAddress;
  final TrackAddress? insertAddress;
  final EditCommand? insertCommand;
  final List<TrackAddress> stripNameReentries;
  final bool crossesBranch;
  final bool removesTimedClear;
}

class TrackSpan {
  TrackSpan(this.slot, this.start, this.initial);
  final TrackSlot slot;
  final int start;
  final TrackValue initial;
  final markers = <(int, TrackValue)>[];
  int end = 0;
  SpanEndInfo endInfo = const SpanEndInfo.sceneEnd();

  TrackValue at(int column) {
    var low = 0;
    var high = markers.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (markers[mid].$1 <= column) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low == 0 ? initial : markers[low - 1].$2;
  }
}

class TrackTick {
  const TrackTick(this.column, this.label, this.speaker);
  final int column;
  final String label;
  final String speaker;
}

class TrackColumn {
  const TrackColumn(this.address, this.globalEnd);
  final TrackAddress address;
  // 与 StoryEngine.rebuildBefore 一样，排除该索引处的指令。
  final int globalEnd;
}

class EditorTimeline {
  EditorTimeline._(
    this.scene,
    this.globalStart,
    this.incoming,
    this._incomingFocus,
  );

  final int scene, globalStart;
  final Map<TrackSlot, TrackValue> incoming;
  final columns = <TrackColumn>[];
  final beats = <(int, int)>[];
  final ticks = <TrackTick>[];
  final tracks = <TrackSlot, List<TrackSpan>>{};
  final events = <TrackSlot, List<(int, TrackValue)>>{};
  final _outgoing = <TrackSlot, TrackValue>{};
  final String _incomingFocus;
  final _focusChanges = <(int, String)>[];
  final _commands = <EditCommand?>[];
  final _commandTags = <String?>[];
  final _beatCommandCounts = <int>[];
  int _globalEnd = 0;

  static const _branchTags = {'decision', 'predicate', 'label', 'warp'};

  static final _sceneCache = Expando<EditorTimeline>();
  static final _projectCache = Expando<List<EditorTimeline>>();

  static EditorTimeline of(EditorProject project, int scene) {
    final timelines = _projectCache[project] ??= [];
    while (timelines.length <= scene) {
      final index = timelines.length;
      final data = project.scenes[index];
      final incoming = timelines.isEmpty
          ? const <TrackSlot, TrackValue>{}
          : timelines.last._outgoing;
      final start = timelines.isEmpty ? 0 : timelines.last._globalEnd;
      final focus = timelines.isEmpty
          ? 'all'
          : timelines.last._focusChanges.lastOrNull?.$2 ??
                timelines.last._incomingFocus;
      final cached = _sceneCache[data];
      final timeline =
          cached != null &&
              cached.scene == index &&
              cached.globalStart == start &&
              identical(cached.incoming, incoming) &&
              cached._incomingFocus == focus
          ? cached
          : (_sceneCache[data] = (EditorTimeline._(
              index,
              start,
              incoming,
              focus,
            ).._scan(data)));
      timelines.add(timeline);
    }
    return timelines[scene];
  }

  int columnOf(int beat, int command) {
    final (start, end) = beats[beat];
    return command < 0 ? end - 1 : (start + command).clamp(start, end - 1);
  }

  TrackAddress insertAfter(int column) {
    final address = columns[column].address;
    return (scene: scene, beat: address.beat, command: address.command + 1);
  }

  TrackSpan? spanAt(TrackSlot slot, int column) {
    final spans = tracks[slot];
    if (spans == null) return null;
    var low = 0;
    var high = spans.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (spans[mid].start <= column) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    if (low == 0 || spans[low - 1].end <= column) return null;
    return spans[low - 1];
  }

  /// 查找在 [column] 处处于激活状态且匹配 [source] 的轨道区间。
  TrackSpan? spanForSource(
    int column,
    TrackAddress source, {
    TrackSlot? preferredSlot,
  }) {
    bool matches(TrackSpan span) =>
        span.initial.source == source ||
        span.markers.any((m) => m.$2.source == source);

    if (preferredSlot != null) {
      final preferred = spanAt(preferredSlot, column);
      if (preferred != null && matches(preferred)) return preferred;
    }
    for (final slot in tracks.keys) {
      final span = spanAt(slot, column);
      if (span != null && matches(span)) return span;
    }
    return null;
  }

  /// 返回在 [column] 处所有正在持续的轨道区间（按轨道种类与槽位排序）。
  List<TrackSpan> activeSpansAt(int column) {
    final active = <TrackSpan>[
      for (final slot in tracks.keys) ?spanAt(slot, column),
    ];
    active.sort(
      (a, b) => a.slot.kind.index != b.slot.kind.index
          ? a.slot.kind.index - b.slot.kind.index
          : a.slot.id.compareTo(b.slot.id),
    );
    return active;
  }

  Set<int> affectedBeats(TrackAddress source) {
    final result = <int>{};
    void add(int start, int end) {
      if (start >= end) return;
      final first = columns[start].address.beat;
      final last = columns[end - 1].address.beat;
      for (var index = first; index <= last; index++) {
        result.add(index);
      }
    }

    for (final spans in tracks.values) {
      for (final span in spans) {
        if (span.initial.dependsOn(source)) {
          add(
            span.start,
            span.markers.isEmpty ? span.end : span.markers.first.$1,
          );
        }
        for (final (index, marker) in span.markers.indexed) {
          if (marker.$2.dependsOn(source)) {
            add(
              marker.$1,
              index + 1 < span.markers.length
                  ? span.markers[index + 1].$1
                  : span.end,
            );
          }
        }
      }
    }
    for (final row in events.values) {
      for (final (column, value) in row) {
        if (value.source == source) add(column, column + 1);
      }
    }
    return result;
  }

  Map<TrackSlot, TrackValue> stateBeforeBeat(int beat) {
    final column = beats[beat].$1 - 1;
    if (column < 0) return incoming;
    return {
      for (final slot in tracks.keys) slot: ?spanAt(slot, column)?.at(column),
    };
  }

  String focusAt(int column) {
    for (final (position, focus) in _focusChanges.reversed) {
      if (position <= column) return focus;
    }
    return _incomingFocus;
  }

  List<EditCommand> freeze(int column) {
    final state = {
      for (final slot in tracks.keys) slot: ?spanAt(slot, column)?.at(column),
    };
    final knownCameraSlots = {
      for (final slot in [...incoming.keys, ...tracks.keys])
        if (slot.kind == TrackKind.camera) slot,
    };
    final knownCutinSlots = {
      for (final slot in [...incoming.keys, ...tracks.keys])
        if (slot.kind == TrackKind.cutin) slot,
    };
    final hasCurtainHistory = [
      ...incoming.keys,
      ...tracks.keys,
    ].any((slot) => slot.kind == TrackKind.curtain);
    return [
      for (final kind in [
        TrackKind.background,
        TrackKind.cg,
        TrackKind.subtitle,
        TrackKind.music,
        TrackKind.blocker,
      ])
        if (!state.containsKey((kind: kind, id: '')))
          clearTrack((kind: kind, id: ''))!,
      const EditCommand('charslot'),
      const EditCommand('stopsound'),
      const EditCommand('bgeffect'),
      if (hasCurtainHistory) const EditCommand('curtain', {'fadetime': '0'}),
      for (final slot in knownCutinSlots)
        if (!state.containsKey(slot) && clearTrack(slot) != null)
          clearTrack(slot)!,
      for (final slot in knownCameraSlots)
        if (!state.containsKey(slot) && clearTrack(slot) != null)
          clearTrack(slot)!,
      for (final value in state.values)
        if (value.command.tag == 'charslot')
          settledTrackCommand(value.command)
              .withArgs({'focus': focusAt(column)})
        else
          settledTrackCommand(value.command),
    ];
  }

  /// 估算第 [column] 列指令的演出耗时（秒），用于编排台时长提示。
  double secondsAt(int column) {
    final command = column >= 0 && column < _commands.length
        ? _commands[column]
        : null;
    return command == null
        ? 0.4
        : math.max(0.2, estimateCommandSeconds(command));
  }

  /// 返回合并 [span] 右侧区间需要移除的指令地址。
  ///
  /// 专属退场指令会先截断本段；同槽位且同素材的下一段则通过删掉重复入场指令来衔接。
  TrackAddress? mergeAfterAddress(TrackSpan span) {
    if (span.endInfo.kind == SpanEndKind.dedicatedClear) {
      return span.endInfo.address;
    }
    if (span.endInfo.kind != SpanEndKind.nextSpan) return null;
    TrackSpan? next;
    for (final other in tracks[span.slot] ?? const <TrackSpan>[]) {
      if (other.start == span.end) {
        next = other;
        break;
      }
    }
    if (next == null) return null;
    final tail = span.at(span.end - 1);
    if (next.initial.command.tag != tail.command.tag ||
        next.initial.label != tail.label) {
      return null;
    }
    return next.initial.source;
  }

  String _friendlyCommandName(String? tag) => switch (tag) {
    'stopmusic' => '停止音乐',
    'background' => '清空背景',
    'image' => '清空 CG',
    'charslot' => '立绘退场',
    'subtitle' => '清空舞台文字',
    'stopsound' => '停止音效',
    'bgeffect' => '关闭特效',
    'blocker' => '撤回遮罩',
    'curtain' => '收幕',
    'charactercutin' => '关闭切入',
    'cameraeffect' || 'camerashake' || 'focusout' => '关闭镜头效果',
    _ => tag ?? '退场指令',
  };

  /// 生成在 [column] 后分割 [span] 所需的插入地址与指令。
  (TrackAddress, EditCommand) splitOperation(TrackSpan span, int column) {
    final command = settledTrackCommand(span.at(column).command);
    return (
      insertAfter(column),
      span.slot.kind == TrackKind.character
          ? command.withArgs({'focus': focusAt(column)})
          : command,
    );
  }

  /// 生成在 [boundary] 处裁尾 [span] 所需的地址、清除指令及需要剥离再入场的差分地址；
  /// 若边界无效或该轨道不支持清除则返回 null。
  (TrackAddress, EditCommand, List<TrackAddress>)? trimOperation(
    TrackSpan span,
    int boundary,
  ) {
    final clear = clearTrack(span.slot);
    if (clear == null || boundary <= span.start || boundary >= span.end) {
      return null;
    }
    final address = _addressBeforeBoundary(boundary);
    return (
      address,
      span.slot.kind == TrackKind.character
          ? clear.withArgs({'focus': focusAt(boundary - 1)})
          : clear,
      [
        for (final (column, value) in span.markers)
          if (column >= boundary && value.field == 'name') value.source,
      ],
    );
  }

  /// 计算 [span] 指定边界的可拖动范围与有效离散吸附点。
  TimelineResizeBounds resizeBounds(TrackSpan span, TimelineResizeEdge edge) {
    if (edge == TimelineResizeEdge.end) {
      return _endResizeBounds(span);
    }
    return _startResizeBounds(span);
  }

  /// 生成将 [span] 的 [edge] 调整至 [targetBoundary] 的完整变更计划与预览信息；
  /// 若目标未产生变化或不合法则返回 null。
  TimelineResizePlan? planResize(
    TrackSpan span,
    TimelineResizeEdge edge,
    int targetBoundary,
  ) {
    final bounds = resizeBounds(span, edge);
    if (!bounds.validBoundaries.contains(targetBoundary)) return null;
    if (edge == TimelineResizeEdge.end) {
      return _planEndResize(span, targetBoundary);
    }
    return _planStartResize(span, targetBoundary);
  }

  TrackAddress _addressBeforeBoundary(int boundary) {
    if (boundary < columns.length) {
      final address = columns[boundary].address;
      return (
        scene: address.scene,
        beat: address.beat,
        command: address.command < 0 ? 0 : address.command,
      );
    }
    return (
      scene: scene,
      beat: beats.length - 1,
      command: _beatCommandCounts.last,
    );
  }

  String _boundaryLabel(int boundary) {
    if (boundary >= columns.length) return '幕尾';
    final address = columns[boundary].address;
    if (address.command < 0) return '分镜 ${address.beat + 1}';
    return '分镜 ${address.beat + 1} · 指令 ${address.command + 1}';
  }

  bool _hasBranchInRange(int startColumn, int endColumn) {
    final from = math.max(0, startColumn);
    final to = math.min(_commandTags.length, endColumn);
    for (var col = from; col < to; col++) {
      final tag = _commandTags[col];
      if (tag != null && _branchTags.contains(tag)) return true;
    }
    return false;
  }

  bool _hasNonZeroTiming(EditCommand command) {
    final parsed = command.raw == null
        ? StoryCommand(command.tag, command.args, command.value('text'), 0, '')
        : command.parsedRaw;
    if (parsed == null) return false;
    return parsed.number('fadetime', 0) > 0 || parsed.number('duration', 0) > 0;
  }

  (int barrier, SpanEndKind kind) _rightBarrierAfterClear(TrackSpan span) {
    final clearCol = span.end;
    int? nextSpanStart;
    for (final other in tracks[span.slot] ?? const <TrackSpan>[]) {
      if (other.start > clearCol) {
        nextSpanStart = other.start;
        break;
      }
    }
    int? nextEventCol;
    for (final (col, _) in events[span.slot] ?? const <(int, TrackValue)>[]) {
      if (col > clearCol) {
        nextEventCol = col;
        break;
      }
    }
    final barrier = math.min(
      nextSpanStart ?? columns.length,
      nextEventCol ?? columns.length,
    );
    if (nextSpanStart != null && barrier == nextSpanStart) {
      return (barrier, SpanEndKind.nextSpan);
    }
    if (nextEventCol != null && barrier == nextEventCol) {
      return (barrier, SpanEndKind.trackEvent);
    }
    return (columns.length, SpanEndKind.sceneEnd);
  }

  TimelineResizeBounds _endResizeBounds(TrackSpan span) {
    final valid = <int>[];
    final canClear = clearTrack(span.slot) != null;
    if (canClear && span.end - span.start > 1) {
      for (var b = span.start + 1; b < span.end; b++) {
        valid.add(b);
      }
    }

    String? blockedAfterReason;
    if (span.endInfo.kind == SpanEndKind.dedicatedClear &&
        span.endInfo.address != null &&
        span.endInfo.command != null) {
      final clearCol = span.end;
      final (rightBarrier, barrierKind) = _rightBarrierAfterClear(span);
      if (rightBarrier == clearCol + 1) {
        // 清除指令紧邻幕尾或下一段，右拖 1 格即可移除该清除指令。
        valid.add(rightBarrier);
      } else if (rightBarrier > clearCol + 1) {
        // clearCol 本身将被移走，跳过 clearCol + 1（该落点等价于原地不动）。
        for (var b = clearCol + 2; b <= rightBarrier; b++) {
          valid.add(b);
        }
      }
      blockedAfterReason = switch (barrierKind) {
        SpanEndKind.nextSpan => '右侧已衔接同轨下一段，可拖到同轨退场指令上移除它，或点击『移除中间退场并合并区间』',
        SpanEndKind.trackEvent => '右侧遇到同轨瞬时事件，可先删除该事件或裁短片段后再延长',
        _ => '已到达本幕末尾，向左缩短或先延长本幕的分镜数量',
      };
    } else {
      blockedAfterReason = switch (span.endInfo.kind) {
        SpanEndKind.sceneEnd => '已到达本幕末尾，向左缩短或先延长本幕的分镜数量',
        SpanEndKind.sharedClear =>
          '右侧遇到全轨清除指令「${_friendlyCommandName(span.endInfo.tag)}」，只能整轨一起延长',
        SpanEndKind.nextSpan => '右侧紧接同轨下一段，可点击『移除中间退场并合并区间』衔接两段',
        SpanEndKind.trackEvent =>
          '右侧遇到同轨瞬时事件「${_friendlyCommandName(span.endInfo.tag)}」，可先删除该事件',
        SpanEndKind.dedicatedClear => '已到达该退场指令能移动的最远位置',
      };
    }

    final minBoundary = valid.isEmpty
        ? span.end
        : math.min(valid.first, span.end);
    final maxBoundary = valid.isEmpty
        ? span.end
        : math.max(valid.last, span.end);
    return TimelineResizeBounds(
      edge: TimelineResizeEdge.end,
      originBoundary: span.end,
      validBoundaries: valid,
      minBoundary: minBoundary,
      maxBoundary: maxBoundary,
      blockedBeforeReason: canClear ? '片段至少保留 1 列' : '该轨道不支持裁尾',
      blockedAfterReason: blockedAfterReason,
    );
  }

  TimelineResizePlan _planEndResize(TrackSpan span, int targetBoundary) {
    final dedicatedClear =
        span.endInfo.kind == SpanEndKind.dedicatedClear &&
        span.endInfo.address != null &&
        span.endInfo.command != null;

    if (targetBoundary < span.end) {
      final insertAddress = _addressBeforeBoundary(targetBoundary);
      final reentries = [
        for (final (col, value) in span.markers)
          if (col >= targetBoundary && value.field == 'name') value.source,
      ];
      if (dedicatedClear) {
        return TimelineResizePlan(
          span: span,
          edge: TimelineResizeEdge.end,
          targetBoundary: targetBoundary,
          actionKind: TimelineResizeActionKind.moveClear,
          previewStart: span.start,
          previewEnd: targetBoundary,
          summary: '缩短至「${_boundaryLabel(targetBoundary)}」前（前移退场指令）',
          nextSelectedSource: span.initial.source,
          removeAddress: span.endInfo.address,
          insertAddress: insertAddress,
          insertCommand: span.endInfo.command,
          stripNameReentries: reentries,
          crossesBranch: _hasBranchInRange(targetBoundary, span.end),
        );
      }
      final clear = clearTrack(span.slot)!;
      final command = span.slot.kind == TrackKind.character
          ? clear.withArgs({'focus': focusAt(targetBoundary - 1)})
          : clear;
      return TimelineResizePlan(
        span: span,
        edge: TimelineResizeEdge.end,
        targetBoundary: targetBoundary,
        actionKind: TimelineResizeActionKind.insertClear,
        previewStart: span.start,
        previewEnd: targetBoundary,
        summary: '裁尾至「${_boundaryLabel(targetBoundary)}」前（插入退场指令）',
        nextSelectedSource: span.initial.source,
        insertAddress: insertAddress,
        insertCommand: command,
        stripNameReentries: reentries,
        crossesBranch: _hasBranchInRange(targetBoundary, span.end),
      );
    }

    // 向右延长：此时必为 dedicatedClear。
    final clearCol = span.end;
    final clearCmd = span.endInfo.command!;
    final (rightBarrier, barrierKind) = _rightBarrierAfterClear(span);
    if (targetBoundary == rightBarrier) {
      final timed = _hasNonZeroTiming(clearCmd);
      final summary = switch (barrierKind) {
        SpanEndKind.nextSpan =>
          timed ? '衔接同轨下一段（移除带过渡退场指令）' : '衔接同轨下一段（移除退场指令）',
        SpanEndKind.trackEvent =>
          timed ? '延长至同轨事件前（移除带过渡退场指令）' : '延长至同轨事件前（移除退场指令）',
        _ => timed ? '延长至幕尾（移除带过渡退场指令并延续下幕）' : '延长至幕尾（移除退场指令）',
      };
      return TimelineResizePlan(
        span: span,
        edge: TimelineResizeEdge.end,
        targetBoundary: targetBoundary,
        actionKind: TimelineResizeActionKind.removeClear,
        previewStart: span.start,
        previewEnd: rightBarrier,
        summary: summary,
        nextSelectedSource: span.initial.source,
        removeAddress: span.endInfo.address,
        crossesBranch: _hasBranchInRange(clearCol + 1, rightBarrier),
        removesTimedClear: timed,
      );
    }

    final insertAddress = _addressBeforeBoundary(targetBoundary);
    return TimelineResizePlan(
      span: span,
      edge: TimelineResizeEdge.end,
      targetBoundary: targetBoundary,
      actionKind: TimelineResizeActionKind.moveClear,
      previewStart: span.start,
      previewEnd: targetBoundary,
      summary: '延长至「${_boundaryLabel(targetBoundary)}」前（后移退场指令）',
      nextSelectedSource: span.initial.source,
      removeAddress: span.endInfo.address,
      insertAddress: insertAddress,
      insertCommand: clearCmd,
      crossesBranch: _hasBranchInRange(clearCol + 1, targetBoundary),
    );
  }

  TrackSpan? _previousSpanOnSlot(TrackSpan span) {
    TrackSpan? previous;
    for (final other in tracks[span.slot] ?? const <TrackSpan>[]) {
      if (other.end <= span.start && !identical(other, span)) {
        previous = other;
      } else if (other.start >= span.start) {
        break;
      }
    }
    return previous;
  }

  int? _previousEventOnSlot(TrackSpan span) {
    int? previous;
    for (final (col, _) in events[span.slot] ?? const <(int, TrackValue)>[]) {
      if (col < span.start) {
        previous = col;
      } else {
        break;
      }
    }
    return previous;
  }

  TimelineResizeBounds _startResizeBounds(TrackSpan span) {
    final src = span.initial.source;
    if (src.scene != scene ||
        span.start >= columns.length ||
        columns[span.start].address != src ||
        _commands[span.start] == null ||
        _commandTags[span.start] == 'character') {
      return TimelineResizeBounds(
        edge: TimelineResizeEdge.start,
        originBoundary: span.start,
        validBoundaries: const [],
        minBoundary: span.start,
        maxBoundary: span.start,
        blockedBeforeReason: src.scene != scene
            ? '这段继承自上一幕，不能在本幕直接改起点；请到上一幕调整，或先在此处重新入场'
            : '这是旧版双人立绘指令，只能整条移动；请改为单人立绘后再调整',
        blockedAfterReason: src.scene != scene
            ? '这段继承自上一幕，不能在本幕直接改起点；请到上一幕调整，或先在此处重新入场'
            : '这是旧版双人立绘指令，只能整条移动；请改为单人立绘后再调整',
      );
    }

    final prevSpan = _previousSpanOnSlot(span);
    final prevEventCol = _previousEventOnSlot(span);
    final dependsOnPreviousMedia =
        span.initial.field == null && span.initial.previousMedia != null;

    var minLeft = span.start;
    String blockedBeforeReason;
    if (dependsOnPreviousMedia) {
      if (prevSpan != null && prevSpan.end == span.start) {
        minLeft = prevSpan.start + 1;
        if (prevSpan.markers.isNotEmpty) {
          minLeft = math.max(minLeft, prevSpan.markers.last.$1 + 1);
        }
        if (prevEventCol != null) {
          minLeft = math.max(minLeft, prevEventCol + 1);
        }
        minLeft = math.min(minLeft, span.start);
      }
      blockedBeforeReason = '不能再向左：这段依赖前一个素材，需要给它至少留 1 列';
    } else if (prevSpan != null && prevSpan.end == span.start) {
      minLeft = prevSpan.start + 1;
      if (prevSpan.markers.isNotEmpty) {
        minLeft = math.max(minLeft, prevSpan.markers.last.$1 + 1);
      }
      if (prevEventCol != null) {
        minLeft = math.max(minLeft, prevEventCol + 1);
      }
      minLeft = math.min(minLeft, span.start);
      blockedBeforeReason = '不能再向左：会越过前一段的起点或立绘状态更新';
    } else if (prevSpan != null) {
      minLeft = prevSpan.end + 1;
      if (prevEventCol != null) {
        minLeft = math.max(minLeft, prevEventCol + 1);
      }
      minLeft = math.min(minLeft, span.start);
      blockedBeforeReason = '不能再向左：左侧是上一段的退场指令';
    } else {
      minLeft = prevEventCol == null ? 0 : prevEventCol + 1;
      minLeft = math.min(minLeft, span.start);
      blockedBeforeReason = prevEventCol == null ? '已到达本幕开头' : '前方为同轨事件，不可越过';
    }

    final valid = <int>[for (var b = minLeft; b < span.start; b++) b];

    final effectiveEnd = span.markers.isEmpty
        ? span.end
        : span.markers.first.$1;
    // span.start 本身将被移走，跳过 span.start + 1（等价于原地不动）。
    if (effectiveEnd > span.start + 1) {
      for (var b = span.start + 2; b <= effectiveEnd; b++) {
        valid.add(b);
      }
    }
    final blockedAfterReason = span.markers.isEmpty
        ? '片段至少保留 1 列'
        : '不可晚于段内首个立绘状态更新';

    final minBoundary = valid.isEmpty
        ? span.start
        : math.min(valid.first, span.start);
    final maxBoundary = valid.isEmpty
        ? span.start
        : math.max(valid.last, span.start);
    return TimelineResizeBounds(
      edge: TimelineResizeEdge.start,
      originBoundary: span.start,
      validBoundaries: valid,
      minBoundary: minBoundary,
      maxBoundary: maxBoundary,
      blockedBeforeReason: blockedBeforeReason,
      blockedAfterReason: blockedAfterReason,
    );
  }

  TimelineResizePlan _planStartResize(TrackSpan span, int targetBoundary) {
    final srcAddress = span.initial.source;
    final srcCommand = _commands[span.start]!;
    final insertAddress = _addressBeforeBoundary(targetBoundary);
    final nextSelectedSource =
        insertAddress.beat == srcAddress.beat &&
            insertAddress.command > srcAddress.command
        ? (
            scene: insertAddress.scene,
            beat: insertAddress.beat,
            command: insertAddress.command - 1,
          )
        : insertAddress;

    final prevSpan = _previousSpanOnSlot(span);
    final contiguousWithPrev = prevSpan != null && prevSpan.end == span.start;

    if (targetBoundary < span.start) {
      return TimelineResizePlan(
        span: span,
        edge: TimelineResizeEdge.start,
        targetBoundary: targetBoundary,
        actionKind: TimelineResizeActionKind.moveSource,
        previewStart: targetBoundary,
        previewEnd: span.end,
        adjacentPreviewStart: contiguousWithPrev ? prevSpan.start : null,
        adjacentPreviewEnd: contiguousWithPrev ? targetBoundary : null,
        summary: contiguousWithPrev
            ? '提前至「${_boundaryLabel(targetBoundary)}」前（前段缩短）'
            : '提前至「${_boundaryLabel(targetBoundary)}」前',
        nextSelectedSource: nextSelectedSource,
        removeAddress: srcAddress,
        insertAddress: insertAddress,
        insertCommand: srcCommand,
        crossesBranch: _hasBranchInRange(targetBoundary, span.start),
      );
    }

    final atEnd = targetBoundary == span.end;
    final baseSummary = targetBoundary >= columns.length
        ? '延后至幕尾'
        : '延后至「${_boundaryLabel(targetBoundary)}」前';
    final suffix = contiguousWithPrev
        ? '（前段顺延）'
        : atEnd
        ? '（仅余来源指令 1 列）'
        : '';
    return TimelineResizePlan(
      span: span,
      edge: TimelineResizeEdge.start,
      targetBoundary: targetBoundary,
      actionKind: TimelineResizeActionKind.moveSource,
      previewStart: targetBoundary,
      previewEnd: span.end,
      adjacentPreviewStart: contiguousWithPrev ? prevSpan.start : null,
      adjacentPreviewEnd: contiguousWithPrev ? targetBoundary : null,
      summary: '$baseSummary$suffix',
      nextSelectedSource: nextSelectedSource,
      removeAddress: srcAddress,
      insertAddress: insertAddress,
      insertCommand: srcCommand,
      crossesBranch: _hasBranchInRange(span.start + 1, targetBoundary),
    );
  }

  void _scan(EditorScene data) {
    const characters = ['l', 'm', 'r'];
    final active = <TrackSlot, TrackSpan>{};
    var column = 0;
    var global = globalStart;
    for (final entry in incoming.entries) {
      active[entry.key] = TrackSpan(entry.key, 0, entry.value);
    }
    for (final (beatIndex, beat) in data.beats.indexed) {
      final start = column;
      _beatCommandCounts.add(beat.commands.length);
      if (beat.commands.isEmpty) {
        columns.add(
          TrackColumn((scene: scene, beat: beatIndex, command: -1), global),
        );
        _commands.add(null);
        _commandTags.add(null);
        column++;
      }
      for (final (index, edit) in beat.commands.indexed) {
        final address = (scene: scene, beat: beatIndex, command: index);
        columns.add(TrackColumn(address, ++global));
        _commands.add(edit);
        final command = edit.raw == null
            ? StoryCommand(
                edit.tag,
                EditCommand.normalizeArgs(edit.args),
                edit.value('text'),
                0,
                '',
              )
            : edit.parsedRaw;
        _commandTags.add(command?.tag);
        if (command == null) {
          column++;
          continue;
        }
        final c = command;
        final normalized = EditCommand(
          c.tag,
          EditCommand.normalizeArgs(c.args),
        );
        SpanEndInfo endInfo(SpanEndKind kind) => SpanEndInfo(
          kind,
          column: column,
          address: address,
          command: edit,
          tag: c.tag,
        );
        TrackValue value(String label, [String? field, EditCommand? state]) =>
            TrackValue(label, address, field, state ?? normalized);
        TrackValue update(TrackValue previous, Map<String, String> changes) =>
            TrackValue(
              previous.label,
              address,
              null,
              previous.command.withArgs(changes),
              previousMedia: previous.mediaOrigin,
              fieldSources: {
                ...previous.fieldSources,
                for (final key in changes.keys) key: address,
              },
            );
        TrackValue? current(TrackSlot slot) => active[slot]?.at(column);
        void close(TrackSlot slot, SpanEndInfo info) {
          final previous = active.remove(slot);
          final row = tracks.putIfAbsent(slot, () => []);
          if (previous != null && previous.start < column) {
            row.add(
              previous
                ..end = column
                ..endInfo = info,
            );
          }
        }

        void set(
          TrackKind kind,
          String label, {
          String id = '',
          String? field,
          EditCommand? state,
          TrackValue? updated,
          SpanEndKind? closeKind,
        }) {
          final slot = (kind: kind, id: id);
          final resolvedKind =
              closeKind ??
              (label.isNotEmpty
                  ? SpanEndKind.nextSpan
                  : SpanEndKind.dedicatedClear);
          close(slot, endInfo(resolvedKind));
          if (label.isNotEmpty) {
            active[slot] = TrackSpan(
              slot,
              column,
              updated ?? value(label, field, state),
            );
          }
        }

        void clearKind(TrackKind kind, SpanEndInfo info) {
          for (final slot
              in active.keys.where((s) => s.kind == kind).toList()) {
            close(slot, info);
          }
        }

        switch (c.tag) {
          case 'background':
          case 'image':
            set(
              c.tag == 'background' ? TrackKind.background : TrackKind.cg,
              c.value('image'),
              field: 'image',
            );
          case 'backgroundtween':
          case 'imagetween':
            final kind = c.tag == 'backgroundtween'
                ? TrackKind.background
                : TrackKind.cg;
            final previous = current((kind: kind, id: ''));
            if (previous != null) {
              set(
                kind,
                previous.label,
                updated: update(previous, {
                  for (final key in ['x', 'y', 'xscale', 'yscale'])
                    if (c.value('${key}to').isNotEmpty ||
                        c.value('${key}from').isNotEmpty)
                      key: c.flag('loop')
                          ? (c.value('${key}from').isNotEmpty
                                ? c.value('${key}from')
                                : previous.command.value(key))
                          : (c.value('${key}to').isNotEmpty
                                ? c.value('${key}to')
                                : c.value('${key}from')),
                }),
              );
            }
          case 'charslot':
            final rawSlot = c.value('slot').trim().toLowerCase();
            final id = switch (rawSlot) {
              'left' || 'l' || 'char_left' => 'l',
              'middle' || 'm' || 'center' || 'c' || 'char_middle' => 'm',
              'right' || 'r' || 'char_right' => 'r',
              _ => '',
            };
            final name = c.value('name');
            if (rawSlot.isEmpty) {
              clearKind(TrackKind.character, endInfo(SpanEndKind.sharedClear));
            } else if (id.isNotEmpty) {
              _focusChanges.add((column, c.value('focus', 'all')));
              final slot = (kind: TrackKind.character, id: id);
              final previous = current(slot);
              if (name == 'char_empty') {
                close(slot, endInfo(SpanEndKind.dedicatedClear));
              } else if (name.isNotEmpty || previous != null) {
                final label = name.isEmpty ? previous!.label : name;
                final state = EditCommand(
                  'charslot',
                  EditCommand.normalizeArgs({
                    if (name.isEmpty) ...previous!.command.args,
                    ...c.args,
                    'slot': id,
                    'name': label,
                    if (c.value('posfrom').isNotEmpty &&
                        c.value('posto').isEmpty)
                      'posto': '0,0',
                  }),
                );
                final next = name.isEmpty
                    ? update(previous!, state.args)
                    : value(label, 'name', state);
                if (previous != null &&
                    characterTrackBase(previous.label) ==
                        characterTrackBase(label) &&
                    (name.isEmpty ||
                        previous.label != label ||
                        c.args.containsKey('posto') ||
                        c.args.containsKey('posfrom'))) {
                  active[slot]!.markers.add((column, next));
                } else {
                  set(
                    TrackKind.character,
                    label,
                    id: id,
                    field: 'name',
                    state: state,
                  );
                }
              }
            }
          case 'character':
            final first = c.value('name');
            final second = c.value('name2');
            final focus = switch (c.number('focus').toInt()) {
              0 => 'all',
              <= 1 => second.isEmpty ? 'm' : 'l',
              2 => 'r',
              _ => 'none',
            };
            _focusChanges.add((column, focus));
            for (final id in characters) {
              final field = id == 'r' ? 'name2' : 'name';
              final label = id == 'r'
                  ? second
                  : id == (second.isEmpty ? 'm' : 'l')
                  ? first
                  : '';
              set(
                TrackKind.character,
                label,
                id: id,
                field: field,
                closeKind: label.isEmpty
                    ? SpanEndKind.sharedClear
                    : SpanEndKind.nextSpan,
                state: EditCommand('charslot', {
                  'slot': id,
                  'name': label,
                  'bstart': c.value(
                    id == 'r' ? 'blackstart2' : 'blackstart',
                    '-1',
                  ),
                  'bend': c.value(id == 'r' ? 'blackend2' : 'blackend', '-1'),
                  'focus': focus,
                }),
              );
            }
          case 'charactercutin':
            final widgetId = c.value('widgetid');
            if (widgetId.isEmpty) break;
            final name = c.value('name');
            final slot = (kind: TrackKind.cutin, id: widgetId);
            if (name.isEmpty) {
              close(slot, endInfo(SpanEndKind.dedicatedClear));
            } else {
              final previous = current(slot);
              final merged = previous == null
                  ? normalized
                  : EditCommand(
                      'charactercutin',
                      EditCommand.normalizeArgs({
                        ...previous.command.args,
                        ...c.args,
                        'widgetid': widgetId,
                        'name': name,
                      }),
                    );
              final isEmptyWindow = name == 'char_empty';
              set(
                TrackKind.cutin,
                isEmptyWindow ? '空切入' : name,
                id: widgetId,
                field: isEmptyWindow ? null : 'name',
                state: merged,
              );
            }
          case 'playmusic':
            if (c.value('key').isNotEmpty) {
              set(TrackKind.music, c.value('key'), field: 'key');
            }
          case 'stopmusic':
            events.putIfAbsent((kind: TrackKind.music, id: ''), () => []).add((
              column,
              value('停止 BGM'),
            ));
            set(TrackKind.music, '');
          case 'musicvolume':
          case 'soundvolume':
            final channel = c.tag == 'musicvolume'
                ? 'music'
                : c.value('channel', c.value('key'));
            final slot = channel == 'music'
                ? (kind: TrackKind.music, id: '')
                : (kind: TrackKind.sound, id: channel);
            final previous = current(slot);
            if (previous != null) {
              set(
                slot.kind,
                previous.label,
                id: slot.id,
                updated: update(previous, {'volume': c.value('volume', '1')}),
              );
            }
          case 'playsound':
            final key = c.value('key');
            if (key.isEmpty) break;
            final channel = c.value('channel', key);
            if (channel == 'music') {
              set(TrackKind.music, key, field: 'key');
            } else if (c.flag('loop')) {
              set(TrackKind.sound, key, id: channel, field: 'key');
            } else {
              close((
                kind: TrackKind.sound,
                id: channel,
              ), endInfo(SpanEndKind.trackEvent));
              events
                  .putIfAbsent((kind: TrackKind.sound, id: channel), () => [])
                  .add((column, value(key, 'key')));
            }
          case 'stopsound':
            final channel = c.value('channel', c.value('key'));
            if (channel.isEmpty) {
              events.putIfAbsent((kind: TrackKind.sound, id: ''), () => []).add(
                (column, value('停止全部音效')),
              );
              clearKind(TrackKind.sound, endInfo(SpanEndKind.sharedClear));
            } else if (channel == 'music') {
              events.putIfAbsent((kind: TrackKind.music, id: ''), () => []).add(
                (column, value('停止 BGM')),
              );
              set(TrackKind.music, '');
            } else {
              final slot = (kind: TrackKind.sound, id: channel);
              events.putIfAbsent(slot, () => []).add((column, value('停止音效')));
              close(slot, endInfo(SpanEndKind.dedicatedClear));
            }
          case 'bgeffect':
            final name = c.value('name');
            if (name.isEmpty && c.value('layer').trim().isEmpty) {
              clearKind(TrackKind.effect, endInfo(SpanEndKind.sharedClear));
            } else {
              set(
                TrackKind.effect,
                name,
                id: '${c.number('layer').toInt()}',
                field: 'name',
              );
            }
          case 'cameraeffect':
            final effect = c.value('effect');
            final keep = c.flag('keep');
            if (effect == 'Colorinverse') {
              set(TrackKind.camera, keep ? '反色' : '', id: 'inverse');
            } else if (effect == 'Grayscale') {
              final amount = c.number('amount', 1).clamp(0, 1);
              set(
                TrackKind.camera,
                keep && amount > 0 ? '灰度 ${(amount * 100).round()}%' : '',
                id: 'grayscale',
              );
            }
          case 'camerashake':
            const slot = (kind: TrackKind.camera, id: 'shake');
            if (c.flag('stop')) {
              events.putIfAbsent(slot, () => []).add((column, value('停止震动')));
              close(slot, endInfo(SpanEndKind.dedicatedClear));
            } else {
              final dur = c.number('duration', -1);
              if (dur < 0) {
                set(TrackKind.camera, '持续震动', id: 'shake');
              } else if (dur > 0) {
                close(slot, endInfo(SpanEndKind.trackEvent));
                events.putIfAbsent(slot, () => []).add((
                  column,
                  value('震动 ${dur}s'),
                ));
              }
            }
          case 'focusout':
            final type = c.value('type');
            final id = c.value('id');
            if (const ['char', 'bg', 'cg', 'lbg'].contains(type) ||
                (type == 'cgitem' && id.isNotEmpty)) {
              final key = type == 'cgitem' ? 'cgitem:$id' : type;
              final to = c.number('to', 0).clamp(0, 1);
              set(
                TrackKind.camera,
                to > 0 ? '模糊 ${(to * 100).round()}%' : '',
                id: 'focus:$key',
              );
            }
          case 'curtain':
            final rawDir = c.value('direction').trim();
            final dir = rawDir.isEmpty ? -1 : (int.tryParse(rawDir) ?? -1);
            if (dir < 0) {
              events
                  .putIfAbsent((kind: TrackKind.curtain, id: ''), () => [])
                  .add((column, value('清除全部幕布')));
              clearKind(TrackKind.curtain, endInfo(SpanEndKind.sharedClear));
            } else if (dir <= 7) {
              final fillTo = c.number('fillto', 0).clamp(0, 1);
              set(
                TrackKind.curtain,
                fillTo > 0 ? '占比 ${(fillTo * 100).round()}%' : '',
                id: '$dir',
              );
            }
          case 'blocker':
            final alpha = c.number('a', 1).clamp(0, 1);
            set(
              TrackKind.blocker,
              alpha > 0 ? '不透明度 ${(alpha * 100).round()}%' : '',
            );
          case 'subtitle':
            final label = c.value('text');
            final x = c.number('x'), y = c.number('y');
            if (label.isEmpty || (x >= 0 && x <= 1280 && y >= 0 && y <= 720)) {
              set(TrackKind.subtitle, label);
            }
          case 'dialogue':
          case 'dialog':
          case 'aside':
          case 'multiline':
          case 'endtip':
          case 'decision':
          case 'delay':
            ticks.add(
              TrackTick(
                column,
                switch (c.tag) {
                  'decision' => '选项 ${c.value('options')}',
                  'delay' => '等待 ${c.number('time')} 秒',
                  'endtip' => c.text.isEmpty ? '结束提示' : c.text,
                  _ => c.text.isEmpty ? '清除对白框' : c.text,
                },
                switch (c.tag) {
                  'dialogue' || 'dialog' || 'multiline' => c.value('name'),
                  _ => '',
                },
              ),
            );
        }
        column++;
      }
      beats.add((start, column));
    }
    for (final span in active.values) {
      _outgoing[span.slot] = span.at(column);
      if (span.start < column) {
        tracks
            .putIfAbsent(span.slot, () => [])
            .add(
              span
                ..end = column
                ..endInfo = const SpanEndInfo.sceneEnd(),
            );
      }
    }
    _globalEnd = global;
  }
}

EditCommand settledTrackCommand(EditCommand command) {
  final args = {...command.args};
  for (final key in [
    'fadetime',
    'crossfade',
    'delay',
    'duration',
    'isblock',
    'block',
    'posfrom',
  ]) {
    args.remove(key);
  }
  if (command.tag == 'character') args['fadetime'] = '0';
  if (command.tag == 'charactercutin') args['fadetime'] = '0';
  if (command.tag == 'blocker') args.remove('afrom');
  if (command.tag == 'cameraeffect') {
    args.remove('initamount');
    args['fadetime'] = '0';
  }
  if (command.tag == 'focusout') {
    args.remove('from');
    args['duration'] = '0';
  }
  if (command.tag == 'curtain') {
    args['fillfrom'] = args['fillto'] ?? '0';
    args.remove('afrom');
    args['fadetime'] = '0';
  }
  if (command.tag == 'charslot') {
    if (args['action'] != 'zoom') {
      args.remove('action');
      args.remove('power');
      args.remove('times');
    }
    if (args.containsKey('afrom') && args.containsKey('ato')) {
      args['afrom'] = args['ato']!;
    }
  }
  return EditCommand(command.tag, EditCommand.normalizeArgs(args));
}

String characterTrackBase(String value) =>
    value.split(RegExp(r'[#@$]')).first.toLowerCase();

EditCommand? clearTrack(TrackSlot slot) => switch (slot.kind) {
  TrackKind.background => const EditCommand('background'),
  TrackKind.cg => const EditCommand('image'),
  TrackKind.character => EditCommand('charslot', {
    'slot': slot.id,
    'name': 'char_empty',
  }),
  TrackKind.cutin => EditCommand('charactercutin', {
    'widgetid': slot.id,
    'fadetime': '0',
  }),
  TrackKind.subtitle => const EditCommand('subtitle'),
  TrackKind.music => const EditCommand('stopmusic'),
  TrackKind.sound when slot.id.isNotEmpty => EditCommand('stopsound', {
    'channel': slot.id,
  }),
  TrackKind.effect => EditCommand('bgeffect', {'layer': slot.id}),
  TrackKind.camera => switch (slot.id) {
    'grayscale' => const EditCommand('cameraeffect', {
      'effect': 'Grayscale',
      'amount': '0',
      'keep': 'false',
      'fadetime': '0',
    }),
    'inverse' => const EditCommand('cameraeffect', {
      'effect': 'Colorinverse',
      'keep': 'false',
    }),
    'shake' => const EditCommand('camerashake', {'stop': 'true'}),
    final id when id.startsWith('focus:cgitem:') => EditCommand('focusout', {
      'type': 'cgitem',
      'id': id.substring('focus:cgitem:'.length),
      'to': '0',
      'duration': '0',
    }),
    final id when id.startsWith('focus:') => EditCommand('focusout', {
      'type': id.substring('focus:'.length),
      'to': '0',
      'duration': '0',
    }),
    _ => null,
  },
  TrackKind.curtain =>
    slot.id.isEmpty
        ? const EditCommand('curtain', {'fadetime': '0'})
        : EditCommand('curtain', {
            'direction': slot.id,
            'fillfrom': '0',
            'fillto': '0',
            'fadetime': '0',
          }),
  TrackKind.blocker => const EditCommand('blocker', {'a': '0'}),
  _ => null,
};

EditCommand? trackMaterialCommand(TrackSlot slot, String key) =>
    switch (slot.kind) {
      TrackKind.background => EditCommand('background', {'image': key}),
      TrackKind.cg => EditCommand('image', {'image': key}),
      TrackKind.character => EditCommand('charslot', {
        'slot': slot.id,
        'name': key,
      }),
      TrackKind.cutin => EditCommand('charactercutin', {
        'widgetid': slot.id,
        'name': key,
      }),
      TrackKind.music => EditCommand('playmusic', {'key': key}),
      _ => null,
    };

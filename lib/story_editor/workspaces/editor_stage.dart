import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/gestures.dart';

import 'package:flutter/services.dart';

import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/runtime/story_engine.dart';
import 'package:arknights_story_player/story_player/stage_state.dart';
import 'package:arknights_story_player/story_player/ui/story_stage.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/timeline/editor_timeline.dart';

typedef _Handle = ({
  int index,
  int sourceScene,
  int sourceBeat,
  int sourceCommand,
  bool inherited,
  String tag,
  String label,
  String keyName,
  Offset anchor,
  Offset position,
  bool yUp,
  double? width,
  double? fontSize,
  void Function(Offset) update,
  void Function(double width, double fontSize)? updateSubtitleBox,
});

class _StageSnapshot {
  const _StageSnapshot({
    required this.project,
    required this.resources,
    required this.scene,
    required this.beat,
    required this.cursor,
    required this.textSignature,
    required this.branchSignature,
    required this.stage,
  });

  final EditorProject project;
  final EditorPreviewResources resources;
  final int scene, beat, cursor, textSignature;
  final String branchSignature;
  final PreparedStage stage;
}

/// 舞台继承对象覆盖请求（当前分镜拖动继承自前序分镜的对象时触发）。
typedef StageInheritedRequest = ({
  String tag,
  String label,
  String keyName,
  String slot,
  int sourceScene,
  int sourceBeat,
  int sourceCommand,
  Map<String, String> values,
});

/// 编辑器监视器：以「播放头」语义渲染舞台——
/// 选中第 n 条指令时重放到该指令执行后的状态（P0-1）；
/// [selected] 为 -1 时保持分镜末态。
/// 结构（资产引用）变化才重新准备引擎；坐标类参数变化仅重放；
/// 对白文本/说话人变化就地更新对白框，打字时不闪屏（P0-1 伴生）。
class EditorStage extends StatefulWidget {
  const EditorStage({
    super.key,
    required this.project,
    required this.scene,
    required this.beat,
    required this.selected,
    required this.resources,
    required this.onMove,
    required this.onIssues,
    this.playing = false,
    this.loop = false,
    this.speed = 1,
    this.snapEnabled = true,
    this.settings = const PlaybackSettings(),
    this.active = true,
    this.onPlayhead,
    this.onPlaybackEnded,
    this.onSelectCommand,
    this.onSkippedCommandsChanged,
    this.onInheritedDrag,
    this.onGotoInheritedSource,
    this.onOverrideInherited,
    this.onDeleteCommand,
    this.onAddCommand,
    this.onFullscreenPreview,
  });

  final EditorProject project;
  final int scene, beat, selected;
  final EditorPreviewResources resources;
  final void Function(int index, Map<String, String> values) onMove;
  final Future<bool> Function(
    List<String> issues, {
    String title,
    bool allowExport,
  })
  onIssues;

  /// 传输条驱动的播放状态；播放沿当前分镜的停顿点推进。
  final bool playing;

  /// 只循环当前分镜。
  final bool loop;

  /// 播放节奏倍率：1 / 2 / 4。
  final int speed;

  /// 是否启用舞台拖动吸附对齐；关闭后不再吸附参考线与其他对象。
  final bool snapEnabled;

  /// 用户播放偏好（博士称呼、打字速度、音量比例），与试播及播放器一致。
  final PlaybackSettings settings;

  /// 舞台是否处于当前激活工作区；切走时立即停止单条试放与临时音频。
  final bool active;

  /// 播放推进时同步页面播放头高亮（分镜内指令索引）。
  final void Function(int index)? onPlayhead;

  /// 非循环播放自然结束（播放到分镜末）时回调，页面复位播放按钮。
  final void Function()? onPlaybackEnded;

  /// 点击舞台未选中对象或左上角对象列表时选中对应指令。
  final void Function(int index)? onSelectCommand;

  /// 当前分支下被 `predicate` 门控跳过的本分镜指令索引集合变化回调。
  final ValueChanged<Set<int>>? onSkippedCommandsChanged;

  /// 拖动继承自前序分镜的对象时通知页面弹出二选一（跳到来源/在当前分镜插入覆盖）。
  final Future<void> Function(StageInheritedRequest request)? onInheritedDrag;

  /// 右键继承对象直接跳转到来源指令。
  final void Function(int scene, int beat, int command)? onGotoInheritedSource;

  /// 右键继承对象直接在当前分镜插入覆盖指令。
  final void Function(StageInheritedRequest request)? onOverrideInherited;

  /// 右键本镜舞台对象删除对应指令。
  final ValueChanged<int>? onDeleteCommand;

  /// 右键舞台空白处添加演出指令。
  final VoidCallback? onAddCommand;

  /// 右键舞台空白处启动全屏试播。
  final VoidCallback? onFullscreenPreview;
  @override
  State<EditorStage> createState() => _EditorStageState();
}

class _EditorStageState extends State<EditorStage> {
  static const _maxStageSnapshots = 8;

  PreparedStage? _stage;

  final List<_StageSnapshot> _stageSnapshots = [];
  final Map<(String, int, int), Map<int, String>> _branchChoices = {};
  List<StageDecisionNode> _decisionNodes = const [];
  Set<int> _skippedCommands = const {};
  Set<int> _reportedSkippedCommands = const {};
  bool _microPlaying = false;
  int _microPlayToken = 0;
  Timer? _microPlayTimeout;
  StoryEngine? _microPlayEngine;
  EditorProject? _stageProject;
  EditorPreviewResources? _stageResources;
  int _stageScene = -1, _stageBeat = -1;
  PreparedStage? _handlesForStage;
  EditorProject? _handlesForProject;
  StageState? _handlesForState;
  List<_Handle>? _cachedHandles;
  int _handlesScene = -1, _handlesBeat = -1, _handlesCursor = -1;
  Timer? _refresh;
  int _generation = 0;
  int _seekRevision = 0;
  Timer? _seekDebounce;
  Future<void> _seekQueue = Future.value();
  int _playToken = 0;
  Timer? _paceTimer;
  Completer<void>? _paceWaiter;
  int _beatStart = 0, _beatEnd = 0;
  String? _error;
  bool _loading = true;
  _Handle? _drag;
  Offset _point = Offset.zero;
  Offset _dragOrigin = Offset.zero;
  double? _dragWidth;
  double? _dragFontSize;
  String? _dragBubble;
  double? _snapGuideX;
  double? _snapGuideY;
  int? _hoveredHandle;
  double _zoom = 1.0;
  Offset _pan = Offset.zero;
  bool _panKeyDown = false;
  int _panPointers = 0;
  bool _showObjects = false;
  int? _selectedInherited;
  late final FocusNode _focusNode;

  /// 播放推进同步给页面的播放头，避免页面重建被误判为用户 seek。
  int? _syncedPlayhead;

  /// 引擎构建时的文本签名；与 [_textSignature] 不一致说明脚本正文已落后。
  int _stageTextSignature = 0;
  String _stageBranchSignature = '';
  bool _stageCanSnapshot = false;

  static int _settingsSignature(PlaybackSettings settings) => Object.hash(
    settings.master,
    settings.bgm,
    settings.sfx,
    settings.typingMs,
    settings.autoDelay,
    settings.effectiveDoctorName,
  );

  static bool _hasAudioCommands(EditorStage stage) => _prefixCommands(stage).any(
    (c) => const {
      'playmusic',
      'playsound',
      'musicvolume',
      'soundvolume',
    }.contains(c.tag),
  );

  Map<int, String> _choicesForBeat(List<StageDecisionNode> nodes) {
    final saved = _branchChoices[(widget.project.id, widget.scene, widget.beat)];
    if (saved == null || saved.isEmpty || nodes.isEmpty) return const {};
    final valid = <int, String>{};
    for (final node in nodes) {
      final preferred = saved[node.commandIndex];
      if (preferred == null || preferred.isEmpty) continue;
      final exists = node.options.any(
        (opt) => !opt.disabled && opt.value == preferred,
      );
      if (exists) valid[node.commandIndex] = preferred;
    }
    return valid;
  }

  static String _branchSignature(Map<int, String> choices) {
    if (choices.isEmpty) return '';
    final keys = choices.keys.toList()..sort();
    return [for (final k in keys) '$k=${choices[k]}'].join(';');
  }

  void _refreshBranchMetadata(CompiledProject compiled) {
    final nodes = scanPrecedingDecisions(
      widget.project,
      compiled,
      widget.scene,
      widget.beat,
    );
    final choices = _choicesForBeat(nodes);
    final skipped = computeSkippedBeatCommands(
      compiled,
      widget.scene,
      widget.beat,
      choices,
    );
    _decisionNodes = nodes;
    _skippedCommands = skipped;
    if (!setEquals(_reportedSkippedCommands, skipped)) {
      _reportedSkippedCommands = Set.of(skipped);
      final callback = widget.onSkippedCommandsChanged;
      if (callback != null) {
        final snapshot = Set<int>.unmodifiable(skipped);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) callback(snapshot);
        });
      }
    }
  }

  void _selectBranchOption(int commandIndex, String value) {
    _stopMicroPlay();
    final key = (widget.project.id, widget.scene, widget.beat);
    final next = Map<int, String>.from(_branchChoices[key] ?? const {});
    next[commandIndex] = value;
    _branchChoices[key] = next;
    _discardStageSnapshots();
    _prepare(immediate: true);
  }

  @override
  void initState() {
    super.initState();
    _focusNode = FocusNode(debugLabel: '剧情舞台');
    _prepare();
  }

  @override
  void didUpdateWidget(EditorStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final projectChanged = oldWidget.project != widget.project;
    final positionChanged =
        oldWidget.scene != widget.scene || oldWidget.beat != widget.beat;
    final settingsChanged =
        _settingsSignature(oldWidget.settings) !=
        _settingsSignature(widget.settings);
    if (oldWidget.active != widget.active && !widget.active) {
      _stopMicroPlay();
      _pausePlayback();
      if (_stage?.audio != null) unawaited(_stage!.audio!.pause());
    }
    if (positionChanged ||
        oldWidget.resources != widget.resources ||
        settingsChanged ||
        (projectChanged &&
            _assetSignature(oldWidget) != _assetSignature(widget))) {
      _stopMicroPlay();
      if (oldWidget.resources != widget.resources ||
          settingsChanged ||
          (projectChanged &&
              (_assetSignature(oldWidget) != _assetSignature(widget) ||
                  _replaySignature(oldWidget) != _replaySignature(widget)))) {
        _discardStageSnapshots();
      }
      _prepare();
      return;
    }
    if (projectChanged) {
      _stopMicroPlay();
      if (_replaySignature(oldWidget) != _replaySignature(widget)) {
        _discardStageSnapshots();
        // 参数/结构变化需要引擎执行新脚本：重建（100ms 防抖）。
        // 对白/舞台文字正文不在此列，走 [_syncTextsInPlace] 零重建。
        if (_syncVisualEdit(oldWidget)) {
          _refreshBranchMetadata(widget.project.compile());
          return;
        }
        _prepare();
        return;
      } else {
        _syncTextsInPlace();
      }
    }
    if (oldWidget.selected != widget.selected) {
      _stopMicroPlay();
      if (_syncedPlayhead == widget.selected) {
        _syncedPlayhead = null;
      } else {
        _scheduleSeek();
      }
    }
    if (oldWidget.playing != widget.playing) {
      _stopMicroPlay();
      if (widget.playing) {
        if (_hasAudioCommands(widget) && _stage?.audio == null) {
          _prepare(immediate: true);
        } else {
          _startPlayback();
        }
      } else {
        _pausePlayback();
        if (_stage?.audio != null) unawaited(_stage!.audio!.pause());
      }
    }
  }

  void _discardStageSnapshots() {
    for (final snapshot in _stageSnapshots) {
      snapshot.stage.dispose();
    }
    _stageSnapshots.clear();
  }

  /// 影响当前舞台重放的前缀指令（当前分镜含之前全部）。
  static Iterable<EditCommand> _prefixCommands(EditorStage stage) sync* {
    for (var s = 0; s <= stage.scene; s++) {
      final scene = stage.project.scenes[s];
      for (var b = 0; b < scene.beats.length; b++) {
        if (s == stage.scene && b > stage.beat) break;
        yield* scene.beats[b].commands;
      }
    }
  }

  /// 资产引用签名：决定是否重新准备引擎（纹理收集、引擎重建）。
  static String _assetPart(EditCommand command) => switch (command.tag) {
    'background' || 'image' => command.value('image'),
    'charslot' => command.value('name'),
    'character' => '${command.value('name')}\u0001${command.value('name2')}',
    'playmusic' => '${command.value('key')}\u0001${command.value('intro')}',
    'playsound' => command.value('key'),
    'bgeffect' || 'effect' => command.value('name'),
    _ => '',
  };

  static int _assetSignature(EditorStage stage) => Object.hashAll([
    for (final c in _prefixCommands(stage)) (c.tag, c.raw, _assetPart(c)),
  ]);

  /// 重放签名：除表单对白（文本/说话人）与舞台文字正文外，任何参数变化都需要重放。
  /// 这些正文变化走 [_syncTextsInPlace]，避免打字时反复重放闪屏。
  static int _replaySignature(EditorStage stage) => Object.hashAll([
    for (final c in _prefixCommands(stage))
      (
        c.tag,
        c.raw,
        c.tag == 'dialogue' && c.raw == null
            ? 'dialogue'
            : [
                for (final e in c.args.entries)
                  if (!(c.tag == 'subtitle' &&
                      c.raw == null &&
                      e.key == 'text'))
                    '${e.key}=${e.value}',
              ].join('\u0001'),
      ),
  ]);

  bool _syncVisualEdit(EditorStage oldWidget) {
    final stage = _stage;
    if (stage == null ||
        widget.scene != oldWidget.scene ||
        widget.beat != oldWidget.beat ||
        !identical(_handlesForStage, stage) ||
        !identical(_handlesForProject, oldWidget.project) ||
        !identical(_handlesForState, stage.engine.state) ||
        _handlesCursor != stage.engine.cursor) {
      return false;
    }
    final oldCommands =
        oldWidget.project.scenes[widget.scene].beats[widget.beat].commands;
    final newCommands =
        widget.project.scenes[widget.scene].beats[widget.beat].commands;
    if (oldCommands.length != newCommands.length) return false;
    var changedIndex = -1;
    late EditCommand changed;
    for (var i = 0; i < oldCommands.length; i++) {
      final before = oldCommands[i];
      final after = newCommands[i];
      if (before.tag != after.tag || before.raw != after.raw) return false;
      final keys = {...before.args.keys, ...after.args.keys};
      final changedKeys = {
        for (final key in keys)
          if (before.value(key) != after.value(key)) key,
      };
      if (changedKeys.isEmpty) continue;
      final allowed = switch (after.tag) {
        'background' || 'image' => const {
          'x',
          'y',
          'xscale',
          'yscale',
          'alpha',
          'a',
        },
        'charslot' => const {'posto', 'alpha', 'a', 'xscale', 'yscale'},
        'subtitle' => const {'x', 'y', 'width', 'size', 'alpha', 'a'},
        'blocker' => const {'a', 'alpha'},
        _ => const <String>{},
      };
      if (changedIndex >= 0 ||
          changedKeys.isEmpty ||
          !allowed.containsAll(changedKeys)) {
        return false;
      }
      changedIndex = i;
      changed = after;
    }
    if (changedIndex < 0 || changedIndex != widget.selected) return false;
    double? number(String key) {
      final value = double.tryParse(changed.value(key));
      return value != null && value.isFinite ? value : null;
    }

    double? currentNumber(String key, double? current) =>
        changed.args.containsKey(key) ? number(key) : current;

    if (changed.tag == 'blocker') {
      final raw = changed.args.containsKey('a')
          ? number('a')
          : number('alpha');
      if (raw == null) return false;
      stage.engine.state.blockerAlpha = raw.clamp(0.0, 1.0).toDouble();
      stage.engine.markVisualDirty();
      return true;
    }

    final handle = _cachedHandles
        ?.where((item) => item.index == changedIndex && item.tag == changed.tag)
        .firstOrNull;
    if (handle == null) return false;

    if (changed.tag == 'background' || changed.tag == 'image') {
      final layer =
          (changed.tag == 'image'
                  ? stage.engine.state.images
                  : stage.engine.state.backgrounds)
              .lastOrNull;
      if (layer == null) return false;
      final x = currentNumber('x', handle.position.dx);
      final y = currentNumber('y', handle.position.dy);
      final sx = currentNumber('xscale', layer.scaleX);
      final sy = currentNumber('yscale', layer.scaleY);
      final alpha = changed.args.containsKey('a')
          ? number('a')
          : currentNumber('alpha', layer.alpha);
      if (x == null || y == null || sx == null || sy == null || alpha == null) {
        return false;
      }
      handle.update(Offset(x, y));
      layer.scaleX = sx;
      layer.scaleY = sy;
      layer.alpha = alpha.clamp(0.0, 1.0).toDouble();
      _cacheDraggedHandle(handle, Offset(x, y));
      stage.engine.markVisualDirty();
      return true;
    }

    if (changed.tag == 'charslot') {
      final slot = _slot(changed.value('slot'));
      final node = stage.engine.state.characters
          .where((item) => item.slot == slot)
          .lastOrNull;
      if (node == null) return false;
      if (changed.args.containsKey('posto')) {
        final point = changed.value('posto').split(',');
        if (point.length != 2) return false;
        final x = double.tryParse(point[0]), y = double.tryParse(point[1]);
        if (x == null || y == null || !x.isFinite || !y.isFinite) return false;
        handle.update(Offset(x, y));
        _cacheDraggedHandle(handle, Offset(x, y));
      }
      final sx = currentNumber('xscale', node.scaleX);
      final sy = currentNumber('yscale', node.scaleY);
      final alpha = changed.args.containsKey('a')
          ? number('a')
          : currentNumber('alpha', node.contentAlpha);
      if (sx == null || sy == null || alpha == null) return false;
      node.scaleX = sx;
      node.scaleY = sy;
      node.contentAlpha = alpha.clamp(0.0, 1.0).toDouble();
      stage.engine.markVisualDirty();
      return true;
    }

    final x = currentNumber('x', handle.position.dx),
        y = currentNumber('y', handle.position.dy);
    if (x == null || y == null) return false;
    final subtitle = stage.engine.state.subtitle;
    final alpha = changed.args.containsKey('a')
        ? number('a')
        : (subtitle == null ? 1.0 : currentNumber('alpha', subtitle.alpha));
    if (alpha == null) return false;
    handle.update(Offset(x, y));
    _cacheDraggedHandle(handle, Offset(x, y));
    if (subtitle != null) {
      final width = currentNumber('width', handle.width);
      final size = currentNumber('size', handle.fontSize);
      if (width != null && size != null) {
        handle.updateSubtitleBox?.call(width, size);
      }
      subtitle.alpha = alpha.clamp(0.0, 1.0).toDouble();
    }
    stage.engine.markVisualDirty();
    return true;
  }

  /// 文本签名：对白/舞台文字正文的项目快照。引擎创建时脚本已固定，
  /// 就地同步只更新显示；播放前检测签名落后则重建引擎（完成后自动续播），
  /// 保证「改完马上复看」读的是当前文本。
  static int _textSignature(EditorStage stage) => Object.hashAll([
    for (final c in _prefixCommands(stage))
      (c.tag, c.raw, c.value('name'), c.value('text')),
  ]);

  void _prepare({bool immediate = false}) {
    _refresh?.cancel();
    _seekDebounce?.cancel();
    _seekRevision++;
    _playToken++;
    _cancelPace();
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _drag = null;
    });
    if (immediate) {
      unawaited(_prepareNow(generation));
    } else {
      _refresh = Timer(
        const Duration(milliseconds: 100),
        () => _prepareNow(generation),
      );
    }
  }

  void _stashCurrentStage() {
    final stage = _stage;
    _stage = null;
    _cachedHandles = null;
    _handlesForStage = null;
    _handlesForProject = null;
    _handlesForState = null;
    if (stage == null) return;
    final project = _stageProject;
    final resources = _stageResources;
    if (project == null ||
        resources == null ||
        !identical(project, widget.project) ||
        !identical(resources, widget.resources) ||
        !_stageCanSnapshot ||
        stage.engine.running ||
        stage.engine.hasActiveTicker) {
      stage.dispose();
      _stageSnapshots.removeWhere((snapshot) {
        final obsolete =
            !identical(snapshot.project, widget.project) ||
            !identical(snapshot.resources, widget.resources);
        if (obsolete) snapshot.stage.dispose();
        return obsolete;
      });
      return;
    }
    _stageSnapshots.removeWhere((snapshot) {
      final duplicate =
          identical(snapshot.project, project) &&
          identical(snapshot.resources, resources) &&
          snapshot.scene == _stageScene &&
          snapshot.beat == _stageBeat &&
          snapshot.cursor == stage.engine.cursor;
      if (duplicate) snapshot.stage.dispose();
      return duplicate;
    });
    _stageSnapshots.add(
      _StageSnapshot(
        project: project,
        resources: resources,
        scene: _stageScene,
        beat: _stageBeat,
        cursor: stage.engine.cursor,
        textSignature: _stageTextSignature,
        branchSignature: _stageBranchSignature,
        stage: stage,
      ),
    );
    while (_stageSnapshots.length > _maxStageSnapshots) {
      _stageSnapshots.removeAt(0).stage.dispose();
    }
  }

  Future<void> _prepareNow(int generation) async {
    bool active() => mounted && generation == _generation;
    PreparedStage? prepared;
    try {
      final textSignature = _textSignature(widget);
      final compiled = widget.project.compile();
      _refreshBranchMetadata(compiled);
      final branchChoices = _choicesForBeat(_decisionNodes);
      final branchSignature = _branchSignature(branchChoices);
      _stashCurrentStage();
      final range = compiled.ranges[(widget.scene, widget.beat)]!;
      final beatEnd = range.$2;
      final target = _targetEnd(range);
      final candidates = _stageSnapshots
          .where(
            (snapshot) =>
                identical(snapshot.project, widget.project) &&
                identical(snapshot.resources, widget.resources) &&
                snapshot.branchSignature == branchSignature &&
                snapshot.stage.audio == null,
          )
          .toList();
      final exactIndex = candidates.indexWhere(
        (snapshot) =>
            snapshot.scene == widget.scene &&
            snapshot.beat == widget.beat &&
            snapshot.cursor == target &&
            snapshot.textSignature == textSignature,
      );
      var reached = false;
      if (!widget.playing && exactIndex >= 0) {
        final snapshot = candidates[exactIndex];
        _stageSnapshots.remove(snapshot);
        prepared = snapshot.stage;
        reached = true;
      } else if (!widget.playing && branchChoices.isEmpty) {
        candidates.sort((a, b) => b.cursor.compareTo(a.cursor));
        for (final snapshot in candidates) {
          final engine = snapshot.stage.engine;
          if (!engine.canContinueStaticPreview(
            compiled.script,
            beatEnd,
            target,
          )) {
            continue;
          }
          _stageSnapshots.remove(snapshot);
          prepared = snapshot.stage;
          reached = await engine.extendStaticPreview(
            compiled.script,
            beatEnd,
            target,
          );
          if (!active()) throw StateError('预览已取消');
          if (reached) break;
          prepared.dispose();
          prepared = null;
        }
      }
      if (prepared == null) {
        prepared = await widget.resources.prepare(
          widget.project,
          compiled,
          end: beatEnd,
          audible: widget.playing,
          settings: widget.settings,
          active: active,
        );
        if (!active()) throw StateError('预览已取消');
        reached = await prepared.engine.rebuildBefore(
          target,
          revealText: !widget.playing,
          resumeAudio: widget.playing,
          choiceOverrides: branchChoices,
        );
      }
      if (!active()) throw StateError('预览已取消');
      _stage?.dispose();
      setState(() {
        _beatStart = range.$1;
        _beatEnd = beatEnd;
        _stage = prepared;
        _error = reached ? null : '无法重建此分镜的舞台';
        _loading = false;
      });
      _stageProject = widget.project;
      _stageResources = widget.resources;
      _stageScene = widget.scene;
      _stageBeat = widget.beat;
      // 记录引擎构建时的文本与分支快照签名。
      _stageTextSignature = textSignature;
      _stageBranchSignature = branchSignature;
      _stageCanSnapshot =
          reached &&
          !widget.playing &&
          prepared.audio == null &&
          !prepared.engine.hasActiveTicker;
      if (textSignature != _textSignature(widget)) {
        prepared = null;
        _prepare();
        return;
      }
      prepared = null;
      if (widget.playing) _startPlayback();
    } catch (e) {
      if (active()) {
        setState(() {
          _error = '舞台加载失败，请检查素材或脚本后重试';
          _loading = false;
        });
      }
    } finally {
      prepared?.dispose();
    }
  }

  /// 播放头目标：选中指令执行后的位置；未选中 = 分镜末态。
  int _targetEnd((int, int) range) {
    if (widget.selected < 0) return range.$2;
    return math.min(range.$1 + widget.selected + 1, range.$2);
  }

  void _scheduleSeek() {
    _seekDebounce?.cancel();
    _seekDebounce = Timer(const Duration(milliseconds: 100), _seekToPlayhead);
  }

  void _seekToPlayhead() {
    if (_stage == null || _loading) return;
    if (_stageTextSignature != _textSignature(widget)) {
      _prepare(immediate: true);
      return;
    }
    unawaited(_enqueueSeek(_targetEnd((_beatStart, _beatEnd))));
  }

  /// 串行化 seek：引擎重放不可并发，旧结果按修订号丢弃。
  Future<bool> _enqueueSeek(int target) {
    _seekRevision++;
    final revision = _seekRevision;
    final operation = _seekQueue.then(
      (_) => _performSeek(target, revision),
      onError: (_) => false,
    );
    _seekQueue = operation.then((_) {}, onError: (_) {});
    return operation;
  }

  Future<bool> _performSeek(int target, int revision) async {
    final stage = _stage;
    if (stage == null || revision != _seekRevision || !mounted) return false;
    final branchChoices = _choicesForBeat(_decisionNodes);
    final canContinue =
        _stageCanSnapshot &&
        !widget.playing &&
        branchChoices.isEmpty &&
        identical(_stageProject, widget.project);
    _stageCanSnapshot = false;
    final reached = await stage.engine.rebuildBefore(
      target,
      revealText: !widget.playing,
      // 跳转重放需恢复循环音轨；音频处于暂停态时由输出只加载不起播，续播再统一激活。
      resumeAudio: true,
      continueStaticPreview: canContinue,
      choiceOverrides: branchChoices,
    );
    if (revision != _seekRevision || !mounted) return false;
    _stageCanSnapshot =
        reached &&
        !widget.playing &&
        stage.audio == null &&
        !stage.engine.hasActiveTicker;
    setState(() => _error = reached ? null : '无法重建此分镜的舞台');
    return reached;
  }

  // —— 单条演出即时试放（Micro-Play）—— //

  EditCommand? get _selectedCommand {
    final scenes = widget.project.scenes;
    if (widget.scene < 0 || widget.scene >= scenes.length) return null;
    final beats = scenes[widget.scene].beats;
    if (widget.beat < 0 || widget.beat >= beats.length) return null;
    final commands = beats[widget.beat].commands;
    if (widget.selected < 0 || widget.selected >= commands.length) return null;
    return commands[widget.selected];
  }

  bool get _canMicroPlay {
    final command = _selectedCommand;
    return command != null &&
        !widget.playing &&
        !_loading &&
        _stage != null &&
        !_skippedCommands.contains(widget.selected) &&
        isDynamicPreviewCommand(command);
  }

  Future<void> _startMicroPlay() async {
    final stage = _stage;
    final command = _selectedCommand;
    if (stage == null || command == null || !_canMicroPlay) return;
    _stopMicroPlay();
    final targetIndex = _beatStart + widget.selected;
    if (targetIndex < _beatStart || targetIndex >= _beatEnd) return;
    final token = ++_microPlayToken;
    _stageCanSnapshot = false;
    setState(() => _microPlaying = true);
    final reached = await _enqueueSeek(targetIndex);
    if (!mounted || token != _microPlayToken || !reached) {
      if (token == _microPlayToken) _stopMicroPlay(restoreStatic: true);
      return;
    }
    final engine = stage.engine;
    _microPlayEngine = engine..addListener(_onMicroPlayTick);
    _microPlayTimeout = Timer(
      estimateMicroPlayDuration(command),
      () => _finishMicroPlay(token),
    );
    unawaited(engine.executeSingleForPreview(targetIndex));
  }

  void _onMicroPlayTick() {
    final engine = _microPlayEngine;
    if (!_microPlaying || engine == null) return;
    if (!engine.running && !engine.hasActivePreviewMotion) {
      _finishMicroPlay(_microPlayToken);
    }
  }

  void _finishMicroPlay(int token) {
    if (token != _microPlayToken) return;
    _stopMicroPlay(restoreStatic: true);
  }

  void _stopMicroPlay({bool restoreStatic = false}) {
    _microPlayTimeout?.cancel();
    _microPlayTimeout = null;
    final engine = _microPlayEngine;
    _microPlayEngine = null;
    engine?.removeListener(_onMicroPlayTick);
    _microPlayToken++;
    final wasPlaying = _microPlaying;
    if (wasPlaying) {
      _microPlaying = false;
      final activeStage = _stage;
      activeStage?.engine.stopPreviewMotion();
      if (activeStage?.audio != null && !widget.playing) {
        unawaited(activeStage!.audio!.stop());
      }
      if (mounted) {
        setState(() {});
        if (restoreStatic) {
          unawaited(_enqueueSeek(_targetEnd((_beatStart, _beatEnd))));
        }
      }
    }
  }

  /// 表单正文变化（对白/舞台文字）：不重放，直接同步显示。
  void _syncTextsInPlace() {
    final stage = _stage;
    final index = widget.selected;
    if (stage == null || index < 0 || _loading) return;
    final commands =
        widget.project.scenes[widget.scene].beats[widget.beat].commands;
    if (index >= commands.length) return;
    final command = commands[index];
    if (command.raw != null) return;
    switch (command.tag) {
      case 'dialogue':
        final text = command.value('text').replaceAll(r'\n', '\n');
        final speaker = command.value('name');
        final state = stage.engine.state;
        if (state.text == text && state.speaker == speaker) return;
        state.speaker = speaker;
        state.text = text;
        state.dialogueVisible = text.isNotEmpty;
        state.revealed = stage.engine.totalCharacters;
      case 'subtitle':
        _syncSubtitleInPlace(stage, command, commands, index);
    }
  }

  /// 舞台文字正文就地更新：播放头重放到选中指令执行后，
  /// state.subtitle 必然来自选中的这条指令（此前同名指令已被它覆盖），
  /// 可直接按项目当前值同步；布局参数变化仍走重放（重放签名含布局）。
  void _syncSubtitleInPlace(
    PreparedStage stage,
    EditCommand command,
    List<EditCommand> commands,
    int index,
  ) {
    final state = stage.engine.state;
    final text = command.value('text').replaceAll(r'\n', '\n');
    if (text.isEmpty) {
      state.subtitle = null; // 与引擎清除语义一致。
      return;
    }
    var overlay = state.subtitle;
    if (overlay == null || overlay.id != 'subtitle') {
      // 从清除状态恢复：按项目当前值就地重建覆盖层（与引擎 _subtitle 同规则）。
      double parse(String key, double fallback) =>
          double.tryParse(command.value(key)) ?? fallback;
      final x = parse('x', 240), y = parse('y', 300);
      if (x < 0 || x > 1280 || y < 0 || y > 720) return;
      final alignment = command.value('alignment').trim().toLowerCase();
      overlay =
          OverlayText(
              'subtitle',
              x: x,
              y: y,
              width: math.min(parse('width', 1280), 1280 - x),
              size: parse('size', 24),
              alignment: const ['left', 'center', 'right'].contains(alignment)
                  ? alignment
                  : 'left',
            )
            ..alpha = 1
            ..visible = true
            ..typingTime = 0;
      state.subtitle = overlay;
    }
    if (overlay.text == text && overlay.revealed >= text.runes.length) return;
    overlay.text = text;
    overlay.revealed = text.runes.length;
  }

  // —— 播放（P0-2）：沿停顿点推进，循环本段支持 —— //

  void _startPlayback() {
    _stageCanSnapshot = false;
    if (_stage != null && _stageTextSignature != _textSignature(widget)) {
      // 就地编辑的正文未进入引擎脚本：先重建引擎，完成后自动续播。
      _prepare();
      return;
    }
    // 暂停只置了音频暂停标记；复用同一舞台续播时必须显式清除，否则后续音效一并静音。
    final stage = _stage;
    if (stage?.audio != null) unawaited(stage!.audio!.resume());
    final token = ++_playToken;
    unawaited(_playLoop(token));
  }

  void _pausePlayback() {
    _playToken++;
    _cancelPace();
  }

  /// 播放节奏等待：显式管理 Timer，暂停/销毁时立即取消并唤醒循环。
  Future<void> _pace(Duration duration) {
    final waiter = Completer<void>();
    _paceWaiter = waiter;
    _paceTimer = Timer(duration, () {
      _paceWaiter = null;
      if (!waiter.isCompleted) waiter.complete();
    });
    return waiter.future;
  }

  void _cancelPace() {
    _paceTimer?.cancel();
    _paceTimer = null;
    final waiter = _paceWaiter;
    _paceWaiter = null;
    if (waiter != null && !waiter.isCompleted) waiter.complete();
  }

  Future<void> _playLoop(int token) async {
    final stage = _stage;
    if (stage == null || token != _playToken) return;
    final engine = stage.engine;
    // 启动时已在末尾：无论是否循环都从头播放（「播放到末停止，再按从头」）；
    // 播放推进中到达末尾：循环则回绕，否则自然结束。
    var firstIteration = true;
    while (mounted && token == _playToken && widget.playing) {
      final finished = engine.finished || engine.cursor >= _beatEnd;
      if (finished) {
        if (widget.loop || firstIteration) {
          if (!await _enqueueSeek(_beatStart)) return;
        } else {
          // 自然结束：重放回分镜末态，保留对白框（advance 结束会清除对白框）。
          await _enqueueSeek(_beatEnd);
          _notifyPlayhead(math.max(0, _beatEnd - _beatStart - 1));
          widget.onPlaybackEnded?.call();
          return;
        }
      }
      firstIteration = false;
      await engine.advance();
      if (token != _playToken || !mounted) return;
      // 常驻监视器为无声预览：遇分支沿静态定位相同的 choiceOverrides 选路线，
      // 避免同分镜内「静态预览乙线、播放却走甲线」；分支交互保留给全屏试播。
      if (engine.state.choices.isNotEmpty) {
        final enabled = engine.state.choices
            .where((choice) => !choice.disabled)
            .toList();
        if (enabled.isEmpty) {
          setState(() => _error = '没有可用的分支选项');
          widget.onPlaybackEnded?.call();
          return;
        }
        // advance 停在 decision 后 cursor 恰好是决策索引 +1，与静态定位共用全局索引。
        final preferred =
            _branchChoices[(
              widget.project.id,
              widget.scene,
              widget.beat,
            )]?[engine.cursor - 1];
        final chosen = preferred == null
            ? enabled.first
            : enabled.where((choice) => choice.value == preferred).firstOrNull ??
                  enabled.first;
        await engine.choose(chosen.value);
        if (token != _playToken || !mounted) return;
      }
      final played = (engine.cursor - 1).clamp(_beatStart, _beatEnd - 1);
      _notifyPlayhead(played - _beatStart);
      await _pace(Duration(milliseconds: (400 / widget.speed).round()));
    }
  }

  void _notifyPlayhead(int index) {
    _syncedPlayhead = index;
    widget.onPlayhead?.call(index);
  }

  @override
  void deactivate() {
    _stopMicroPlay();
    super.deactivate();
  }

  @override
  void dispose() {
    _stopMicroPlay();
    _refresh?.cancel();
    _seekDebounce?.cancel();
    _playToken++;
    _cancelPace();
    _focusNode.dispose();
    _stage?.dispose();
    for (final snapshot in _stageSnapshots) {
      snapshot.stage.dispose();
    }
    _stageSnapshots.clear();
    super.dispose();
  }

  String _slot(String slot) => switch (slot.trim().toLowerCase()) {
    'left' || 'l' || 'char_left' => 'l',
    'right' || 'r' || 'char_right' => 'r',
    'm' || 'middle' || 'center' || 'c' || 'char_middle' => 'm',
    _ => '',
  };

  List<_Handle> _handles(PreparedStage stage) {
    final engine = stage.engine;
    final state = engine.state;
    final cacheable =
        !widget.playing && !engine.running && state.effects.isEmpty;
    if (cacheable &&
        _cachedHandles != null &&
        identical(_handlesForStage, stage) &&
        identical(_handlesForProject, widget.project) &&
        identical(_handlesForState, state) &&
        _handlesScene == widget.scene &&
        _handlesBeat == widget.beat &&
        _handlesCursor == engine.cursor) {
      return _cachedHandles!;
    }
    final handles = <_Handle>[];
    final seen = <String>{};
    var clearedSlots = false;

    void appendHandle({
      required int localIndex,
      required int s,
      required int b,
      required int c,
      required bool inherited,
      required String tag,
      required String keyName,
      String slotValue = '',
      String subtitleText = '',
    }) {
      switch (tag) {
        case 'background':
        case 'image':
          if (!seen.add(tag)) return;
          final layer = (tag == 'image' ? state.images : state.backgrounds)
              .lastOrNull;
          if (layer == null || layer.key != keyName) return;
          final origin = tag == 'image'
              ? const Offset(690, 360)
              : const Offset(590, 360);
          handles.add((
            index: localIndex,
            sourceScene: s,
            sourceBeat: b,
            sourceCommand: c,
            inherited: inherited,
            tag: tag,
            label: editorFields[tag]!.$1,
            keyName: keyName,
            anchor: origin + Offset(layer.x, -layer.y),
            position: Offset(layer.x, layer.y),
            yUp: true,
            width: null,
            fontSize: null,
            update: (p) {
              layer.x = p.dx;
              layer.y = p.dy;
            },
            updateSubtitleBox: null,
          ));
        case 'charslot':
          final slot = _slot(slotValue);
          if (slot.isEmpty) {
            clearedSlots = true;
            return;
          }
          if (clearedSlots || !seen.add(slot)) return;
          final node = state.characters
              .where((node) => node.slot == slot)
              .lastOrNull;
          if (node == null || (keyName.isNotEmpty && node.name != keyName)) {
            return;
          }
          final art = stage.catalog.character(node.name);
          final x = switch (slot) {
            'l' => 440.0,
            'r' => 840.0,
            _ => 640.0,
          };
          final y =
              720 - (art?.size.height ?? 440) / 2 - (art?.position.dy ?? 0);
          final slotLabel = switch (slot) {
            'l' => '左',
            'r' => '右',
            _ => '中',
          };
          handles.add((
            index: localIndex,
            sourceScene: s,
            sourceBeat: b,
            sourceCommand: c,
            inherited: inherited,
            tag: 'charslot',
            label: '立绘（$slotLabel）',
            keyName: '$slot:${node.name}',
            anchor: Offset(x + node.actionX, y - node.actionY),
            position: Offset(node.actionX, node.actionY),
            yUp: true,
            width: null,
            fontSize: null,
            update: (p) {
              node.actionX = p.dx;
              node.actionY = p.dy;
            },
            updateSubtitleBox: null,
          ));
        case 'subtitle':
          if (!seen.add(tag)) return;
          final subtitle = state.subtitle;
          if (subtitle == null || subtitleText.isEmpty) return;
          handles.add((
            index: localIndex,
            sourceScene: s,
            sourceBeat: b,
            sourceCommand: c,
            inherited: inherited,
            tag: 'subtitle',
            label: '舞台文字',
            keyName: subtitleText,
            anchor: Offset(subtitle.x, subtitle.y),
            position: Offset(subtitle.x, subtitle.y),
            yUp: false,
            width: subtitle.width,
            fontSize: subtitle.size,
            update: (p) {
              subtitle.x = p.dx;
              subtitle.y = p.dy;
            },
            updateSubtitleBox: (w, fs) {
              subtitle.width = w;
              subtitle.size = fs;
            },
          ));
      }
    }

    // 1. 先倒序扫描当前分镜内已执行的命令，记录本地对象与清场槽位。
    final currentCommands =
        widget.project.scenes[widget.scene].beats[widget.beat].commands;
    final localLimit = (engine.cursor - _beatStart).clamp(
      0,
      currentCommands.length,
    );
    for (var c = localLimit - 1; c >= 0; c--) {
      final command = currentCommands[c];
      if (command.raw != null) continue;
      if (_skippedCommands.contains(c)) continue;
      appendHandle(
        localIndex: c,
        s: widget.scene,
        b: widget.beat,
        c: c,
        inherited: false,
        tag: command.tag,
        keyName: command.tag == 'charslot'
            ? command.value('name')
            : command.value('image'),
        slotValue: command.value('slot'),
        subtitleText: command.value('text'),
      );
    }

    // 2. 跨分镜继承对象统一消费 resolveInheritedStageObjects（与编排台继承条单一真源）。
    final inheritedObjects = resolveInheritedStageObjects(
      widget.project,
      widget.scene,
      widget.beat,
    );
    for (var i = 0; i < inheritedObjects.length; i++) {
      final item = inheritedObjects[i];
      if (!item.isStageHandle) continue;
      if (item.value.command.raw != null) continue;
      appendHandle(
        localIndex: -(i + 1),
        s: item.sourceScene,
        b: item.sourceBeat,
        c: item.sourceCommand,
        inherited: true,
        tag: item.tag,
        keyName: item.value.label,
        slotValue: item.slot.kind == TrackKind.character ? item.slot.id : '',
        subtitleText: item.value.label,
      );
    }
    final result = handles.reversed.toList();
    if (cacheable) {
      _handlesForStage = stage;
      _handlesForProject = widget.project;
      _handlesForState = state;
      _handlesScene = widget.scene;
      _handlesBeat = widget.beat;
      _handlesCursor = engine.cursor;
      _cachedHandles = result;
    } else {
      _cachedHandles = null;
    }
    return result;
  }

  String _format(double value) => value.toStringAsFixed(1);

  void _nudge(KeyEvent event) {
    if (event.logicalKey == LogicalKeyboardKey.keyH) {
      final down = event is KeyDownEvent || event is KeyRepeatEvent;
      if (_panKeyDown != down) setState(() => _panKeyDown = down);
      return;
    }
    if (event is! KeyDownEvent || widget.selected < 0) return;
    final commands =
        widget.project.scenes[widget.scene].beats[widget.beat].commands;
    if (widget.selected >= commands.length) return;
    final command = commands[widget.selected];
    final step = HardwareKeyboard.instance.isShiftPressed ? 10.0 : 1.0;
    final key = event.logicalKey;
    var dx = 0.0;
    var dy = 0.0;
    if (key == LogicalKeyboardKey.arrowLeft) dx = -step;
    if (key == LogicalKeyboardKey.arrowRight) dx = step;
    if (key == LogicalKeyboardKey.arrowUp) dy = step;
    if (key == LogicalKeyboardKey.arrowDown) dy = -step;
    if (dx == 0 && dy == 0) return;
    if (command.tag == 'charslot') {
      final parts = command.value('posto').split(',');
      final x = double.tryParse(parts.firstOrNull ?? '') ?? 0;
      final y = double.tryParse(parts.length > 1 ? parts[1] : '') ?? 0;
      widget.onMove(widget.selected, {
        'posto': '${_format(x + dx)},${_format(y + dy)}',
      });
    } else if (command.tag == 'background' ||
        command.tag == 'image' ||
        command.tag == 'subtitle') {
      final x = double.tryParse(command.value('x')) ?? 0;
      final y = double.tryParse(command.value('y')) ?? 0;
      final nextY = command.tag == 'subtitle' ? y - dy : y + dy;
      widget.onMove(widget.selected, {
        'x': _format(x + dx),
        'y': _format(nextY),
      });
    }
  }

  /// 计算吸附后的逻辑坐标及辅助线（舞台中心线、三分线、安全框与同台其他对象对齐，阈值 6px；Alt 临时关闭）。
  (Offset snapped, double? guideX, double? guideY) _applySnap(
    _Handle drag,
    Offset raw,
    List<_Handle> allHandles,
  ) {
    if (!widget.snapEnabled || HardwareKeyboard.instance.isAltPressed) {
      return (raw, null, null);
    }
    const threshold = 6.0;
    final anchorOffset =
        drag.anchor -
        Offset(
          drag.position.dx,
          drag.yUp ? -drag.position.dy : drag.position.dy,
        );
    var stageX = anchorOffset.dx + raw.dx;
    var stageY = anchorOffset.dy + (drag.yUp ? -raw.dy : raw.dy);

    final candidatesX = <double>[
      640.0,
      1280.0 / 3,
      2560.0 / 3,
      64.0,
      1216.0,
      for (final other in allHandles)
        if (other.index != drag.index) other.anchor.dx,
    ];
    final candidatesY = <double>[
      360.0,
      240.0,
      480.0,
      36.0,
      684.0,
      for (final other in allHandles)
        if (other.index != drag.index) other.anchor.dy,
    ];

    double? hitX;
    var bestDx = threshold + 1;
    for (final c in candidatesX) {
      final d = (stageX - c).abs();
      if (d <= threshold && d < bestDx) {
        bestDx = d;
        hitX = c;
      }
    }
    double? hitY;
    var bestDy = threshold + 1;
    for (final c in candidatesY) {
      final d = (stageY - c).abs();
      if (d <= threshold && d < bestDy) {
        bestDy = d;
        hitY = c;
      }
    }

    var sx = raw.dx;
    var sy = raw.dy;
    if (hitX != null) sx = hitX - anchorOffset.dx;
    if (hitY != null) {
      final deltaY = hitY - anchorOffset.dy;
      sy = drag.yUp ? -deltaY : deltaY;
    }
    return (Offset(sx, sy), hitX, hitY);
  }

  void _cacheDraggedHandle(_Handle drag, Offset position) {
    final cached = _cachedHandles;
    if (cached == null) return;
    final index = cached.indexWhere((handle) => handle.index == drag.index);
    if (index < 0) return;
    final handle = cached[index];
    final delta = position - handle.position;
    cached[index] = (
      index: handle.index,
      sourceScene: handle.sourceScene,
      sourceBeat: handle.sourceBeat,
      sourceCommand: handle.sourceCommand,
      inherited: handle.inherited,
      tag: handle.tag,
      label: handle.label,
      keyName: handle.keyName,
      anchor:
          handle.anchor + Offset(delta.dx, handle.yUp ? -delta.dy : delta.dy),
      position: position,
      yUp: handle.yUp,
      width: handle.width,
      fontSize: handle.fontSize,
      update: handle.update,
      updateSubtitleBox: handle.updateSubtitleBox,
    );
  }

  void _finishDrag(_Handle drag) {
    final x = _format(_point.dx);
    final y = _format(_point.dy);
    final values = drag.tag == 'charslot'
        ? {'posto': '$x,$y'}
        : {'x': x, 'y': y};
    if (drag.inherited) {
      // 先复原本地预览坐标，再让页面决定跳转到来源还是在当前分镜插入覆盖。
      drag.update(drag.position);
      final parts = drag.keyName.split(':');
      final slot = drag.tag == 'charslot' ? parts.first : '';
      final keyName = drag.tag == 'charslot' && parts.length > 1
          ? parts.sublist(1).join(':')
          : drag.keyName;
      widget.onInheritedDrag?.call((
        tag: drag.tag,
        label: drag.label,
        keyName: keyName,
        slot: slot,
        sourceScene: drag.sourceScene,
        sourceBeat: drag.sourceBeat,
        sourceCommand: drag.sourceCommand,
        values: values,
      ));
      return;
    }
    widget.onMove(drag.index, values);
  }

  Widget _outline(_Handle handle, Size size, double scale, bool selected) {
    final hovered = _hoveredHandle == handle.index;
    const hud = AkSemantic.hudOverlay;
    // 舞台文字（subtitle）具备 width/size，按真实排版区域绘制变换框；立绘/背景/CG 仅绘制定位框。
    if (handle.tag == 'subtitle' && handle.width != null) {
      final w = (handle.width! * scale).clamp(48.0, size.width).toDouble();
      final h = ((handle.fontSize ?? 36) * 2.2 * scale)
          .clamp(32.0, size.height)
          .toDouble();
      final left = (handle.anchor.dx * scale)
          .clamp(0.0, math.max(0.0, size.width - w))
          .toDouble();
      final top = (handle.anchor.dy * scale)
          .clamp(0.0, math.max(0.0, size.height - h))
          .toDouble();
      return Positioned(
        left: left,
        top: top,
        width: w,
        height: h,
        child: IgnorePointer(
          child: Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.none,
            children: [
              if (handle.inherited)
                CustomPaint(
                  painter: _DashedOutlinePainter(
                    color: selected
                        ? hud.accent
                        : AkEditorStageTokens.inheritedHighlight,
                    strokeWidth: selected ? 2 : 1,
                  ),
                )
              else
                DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: selected
                          ? hud.accent
                          : hovered
                          ? hud.accent.withValues(alpha: 0.65)
                          : Colors.white.withValues(alpha: 0.18),
                      width: selected ? 2 : 1,
                    ),
                    borderRadius: AkRadius.none,
                  ),
                ),
              if (handle.inherited)
                Positioned(left: 0, top: -15, child: _inheritedBadge(handle)),
            ],
          ),
        ),
      );
    }
    return Positioned(
      left: (handle.anchor.dx * scale - 30).clamp(
        0.0,
        math.max(0.0, size.width - 60),
      ),
      top: (handle.anchor.dy * scale - 30).clamp(
        0.0,
        math.max(0.0, size.height - 60),
      ),
      child: IgnorePointer(
        child: SizedBox(
          width: 60,
          height: 60,
          child: Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.none,
            children: [
              if (handle.inherited)
                CustomPaint(
                  painter: _DashedOutlinePainter(
                    color: selected
                        ? hud.accent
                        : AkEditorStageTokens.inheritedHighlight,
                    strokeWidth: selected ? 2 : 1,
                  ),
                )
              else
                DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: selected
                          ? hud.accent
                          : hovered
                          ? hud.accent.withValues(alpha: 0.65)
                          : Colors.white.withValues(alpha: 0.16),
                      width: selected ? 2 : 1,
                    ),
                    borderRadius: AkRadius.none,
                  ),
                ),
              if (handle.inherited)
                Positioned(left: 0, top: -15, child: _inheritedBadge(handle)),
            ],
          ),
        ),
      ),
    );
  }

  /// 继承对象角标：标出来源幕/镜，提示拖动会触发覆盖或改来源选择。
  Widget _inheritedBadge(_Handle handle) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
    color: AkEditorStageTokens.inheritedHighlight,
    child: Text(
      '继承 · 第${handle.sourceScene + 1}幕/第${handle.sourceBeat + 1}镜',
      style: TextStyle(
        fontSize: 9,
        color: AkSemantic.hudOverlay.accentFg,
        height: 1.2,
      ),
    ),
  );

  /// 仅对选中中的舞台文字（subtitle）提供右边缘调宽、右下角调字号的变换手柄（P0-4）。
  List<Widget> _subtitleTransformHandles(
    _Handle handle,
    Size size,
    double scale,
  ) {
    if (handle.tag != 'subtitle' ||
        handle.inherited ||
        handle.width == null ||
        handle.updateSubtitleBox == null) {
      return const [];
    }
    final width = _drag?.index == handle.index && _dragWidth != null
        ? _dragWidth!
        : handle.width!;
    final fontSize = _drag?.index == handle.index && _dragFontSize != null
        ? _dragFontSize!
        : (handle.fontSize ?? 36.0);
    final boxW = (width * scale).clamp(48.0, size.width).toDouble();
    final boxH = (fontSize * 2.2 * scale).clamp(32.0, size.height).toDouble();
    final left = (handle.anchor.dx * scale)
        .clamp(0.0, math.max(0.0, size.width - boxW))
        .toDouble();
    final top = (handle.anchor.dy * scale)
        .clamp(0.0, math.max(0.0, size.height - boxH))
        .toDouble();
    final primary = AkSemantic.hudOverlay.accent;
    return [
      // 右边缘：调宽度
      Positioned(
        key: ValueKey(('subtitle-width', handle.index)),
        left: (left + boxW - 8).clamp(0.0, math.max(0.0, size.width - 16)),
        top: (top + boxH / 2 - 12).clamp(0.0, math.max(0.0, size.height - 24)),
        child: Semantics(
          label: '调整文字宽度',
          child: MouseRegion(
            cursor: SystemMouseCursors.resizeLeftRight,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (_) {
                setState(() {
                  _drag = handle;
                  _stageCanSnapshot = false;
                  _dragWidth = width;
                  _dragFontSize = fontSize;
                  _dragBubble = '宽 ${_format(width)}';
                });
              },
              onPanUpdate: (d) {
                final nextW = ((_dragWidth ?? width) + d.delta.dx / scale)
                    .clamp(120.0, 1280.0 - handle.anchor.dx);
                setState(() {
                  _dragWidth = nextW;
                  _dragBubble = '宽 ${_format(nextW)}';
                  handle.updateSubtitleBox!(nextW, _dragFontSize ?? fontSize);
                });
              },
              onPanEnd: (_) {
                final w = _dragWidth ?? width;
                setState(() {
                  _drag = null;
                  _dragWidth = null;
                  _dragFontSize = null;
                  _dragBubble = null;
                });
                widget.onMove(handle.index, {'width': _format(w)});
              },
              child: Container(
                width: 16,
                height: 24,
                alignment: Alignment.center,
                child: Container(
                  width: 6,
                  height: 18,
                  decoration: BoxDecoration(
                    color: primary,
                    borderRadius: AkRadius.none,
                    border: Border.all(color: Colors.white, width: 1),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      // 右下角：调字号
      Positioned(
        key: ValueKey(('subtitle-size', handle.index)),
        left: (left + boxW - 8).clamp(0.0, math.max(0.0, size.width - 16)),
        top: (top + boxH - 8).clamp(0.0, math.max(0.0, size.height - 16)),
        child: Semantics(
          label: '调整文字字号',
          child: MouseRegion(
            cursor: SystemMouseCursors.resizeUpLeftDownRight,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (_) {
                setState(() {
                  _drag = handle;
                  _stageCanSnapshot = false;
                  _dragWidth = width;
                  _dragFontSize = fontSize;
                  _dragBubble = '字号 ${fontSize.round()}';
                });
              },
              onPanUpdate: (d) {
                final delta = (d.delta.dx + d.delta.dy) * 0.25 / scale;
                final nextSize = ((_dragFontSize ?? fontSize) + delta).clamp(
                  14.0,
                  96.0,
                );
                setState(() {
                  _dragFontSize = nextSize;
                  _dragBubble = '字号 ${nextSize.round()}';
                  handle.updateSubtitleBox!(_dragWidth ?? width, nextSize);
                });
              },
              onPanEnd: (_) {
                final fs = _dragFontSize ?? fontSize;
                setState(() {
                  _drag = null;
                  _dragWidth = null;
                  _dragFontSize = null;
                  _dragBubble = null;
                });
                widget.onMove(handle.index, {'size': _format(fs)});
              },
              child: Container(
                width: 16,
                height: 16,
                alignment: Alignment.center,
                child: Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: primary,
                    border: Border.all(color: Colors.white, width: 1.5),
                    borderRadius: AkRadius.none,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ];
  }

  StageInheritedRequest _inheritedRequestFor(_Handle h) {
    final parts = h.keyName.split(':');
    final slot = h.tag == 'charslot' ? parts.first : '';
    final keyName = h.tag == 'charslot' && parts.length > 1
        ? parts.sublist(1).join(':')
        : h.keyName;
    return (
      tag: h.tag,
      label: h.label,
      keyName: keyName,
      slot: slot,
      sourceScene: h.sourceScene,
      sourceBeat: h.sourceBeat,
      sourceCommand: h.sourceCommand,
      values: h.tag == 'charslot'
          ? {'posto': '${_format(h.position.dx)},${_format(h.position.dy)}'}
          : {'x': _format(h.position.dx), 'y': _format(h.position.dy)},
    );
  }

  Widget _handle(
    _Handle handle,
    List<_Handle> allHandles,
    Size size,
    double scale,
  ) {
    final index = handle.index;
    final tag = handle.tag;
    final label = handle.label;
    final selected =
        (!handle.inherited && widget.selected == index) ||
        _drag?.index == index;
    final hovered = _hoveredHandle == index;
    // P0-4：默认只显示选中对象的手柄；未选中对象保留可点击命中区并在 hover 时显形。
    final showGrip = selected || hovered;
    return Positioned(
      key: ValueKey(('drag', index)),
      left: (handle.anchor.dx * scale - 22).clamp(
        0.0,
        math.max(0.0, size.width - 44),
      ),
      top: (handle.anchor.dy * scale - 22).clamp(
        0.0,
        math.max(0.0, size.height - 44),
      ),
      child: AkContextMenuRegion<String>(
        onBeforeOpen: (_) {
          _focusNode.requestFocus();
          if (!handle.inherited) widget.onSelectCommand?.call(index);
        },
        itemBuilder: (_, _) {
          if (handle.inherited) {
            return [
              AkMenuEntry.header('$label（跨镜继承）'),
              if (widget.onGotoInheritedSource != null)
                const AkMenuEntry(
                  value: 'goto_source',
                  label: '跳转到来源指令',
                  icon: Icons.my_location,
                ),
              if (widget.onOverrideInherited != null)
                const AkMenuEntry(
                  value: 'override_here',
                  label: '在当前分镜插入覆盖指令',
                  icon: Icons.add_box_outlined,
                ),
            ];
          }
          return [
            AkMenuEntry.header(label),
            const AkMenuEntry(
              value: 'select',
              label: '选中此指令',
              icon: Icons.my_location,
            ),
            const AkMenuEntry(
              value: 'center_x',
              label: '水平居中',
              icon: Icons.align_horizontal_center,
            ),
            const AkMenuEntry(
              value: 'reset_pos',
              label: '重置坐标',
              icon: Icons.restart_alt,
            ),
            if (widget.onDeleteCommand != null) ...[
              const AkMenuEntry.divider(),
              const AkMenuEntry(
                value: 'delete',
                label: '删除此指令',
                icon: Icons.delete_outline,
                danger: true,
              ),
            ],
          ];
        },
        onSelected: (action) {
          switch (action) {
            case 'goto_source':
              widget.onGotoInheritedSource?.call(
                handle.sourceScene,
                handle.sourceBeat,
                handle.sourceCommand,
              );
            case 'override_here':
              widget.onOverrideInherited?.call(_inheritedRequestFor(handle));
            case 'select':
              widget.onSelectCommand?.call(index);
            case 'center_x':
              if (tag == 'subtitle') {
                final w = handle.width ?? 800.0;
                final cx = ((1280.0 - w) / 2).clamp(0.0, 1279.0);
                widget.onMove(index, {'x': _format(cx)});
              } else if (tag == 'charslot') {
                widget.onMove(index, {
                  'posto': '0,${_format(handle.position.dy)}',
                });
              } else {
                widget.onMove(index, {'x': '0'});
              }
            case 'reset_pos':
              if (tag == 'subtitle') {
                widget.onMove(index, {'x': '240', 'y': '300'});
              } else if (tag == 'charslot') {
                widget.onMove(index, {'posto': '0,0'});
              } else {
                widget.onMove(index, {'x': '0', 'y': '0'});
              }
            case 'delete':
              widget.onDeleteCommand?.call(index);
          }
        },
        child: Semantics(
          label: handle.inherited ? '拖动继承对象$label' : '拖动$label',
          child: MouseRegion(
            cursor: SystemMouseCursors.move,
            onEnter: (_) => setState(() => _hoveredHandle = index),
            onExit: (_) {
              if (_hoveredHandle == index) {
                setState(() => _hoveredHandle = null);
              }
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                _focusNode.requestFocus();
                if (!handle.inherited) widget.onSelectCommand?.call(index);
              },
              onPanStart: (_) {
                _drag = handle;
                _stageCanSnapshot = false;
                _point = handle.position;
                _dragOrigin = handle.position;
                setState(() {
                  _dragBubble =
                      'X ${_format(_point.dx)}  Y ${_format(_point.dy)}';
                });
              },
              onPanUpdate: (d) {
                final drag = _drag;
                if (drag == null) return;
                var raw =
                    _point +
                    Offset(d.delta.dx, drag.yUp ? -d.delta.dy : d.delta.dy) /
                        scale;
                // Shift 锁定单轴（水平或垂直）。
                if (HardwareKeyboard.instance.isShiftPressed) {
                  final diff = raw - _dragOrigin;
                  if (diff.dx.abs() >= diff.dy.abs()) {
                    raw = Offset(raw.dx, _dragOrigin.dy);
                  } else {
                    raw = Offset(_dragOrigin.dx, raw.dy);
                  }
                }
                final min = drag.yUp ? -1.0 : 0.0;
                raw = Offset(
                  raw.dx.clamp(
                    min * 1280,
                    tag == 'subtitle' ? 1279.0 : 1280.0,
                  ),
                  raw.dy.clamp(min * 720, 720.0),
                );
                final (snapped, guideX, guideY) = _applySnap(
                  drag,
                  raw,
                  allHandles,
                );
                _point = snapped;
                _cacheDraggedHandle(drag, snapped);
                setState(() {
                  _snapGuideX = guideX;
                  _snapGuideY = guideY;
                  _dragBubble =
                      'X ${_format(_point.dx)}  Y ${_format(_point.dy)}'
                      '${drag.inherited ? ' · 继承' : ''}';
                  drag.update(_point);
                });
              },
              onPanCancel: () {
                final drag = _drag;
                if (drag != null) {
                  setState(() {
                    drag.update(drag.position);
                    _drag = null;
                    _snapGuideX = null;
                    _snapGuideY = null;
                    _dragBubble = null;
                  });
                }
              },
              onPanEnd: (_) {
                final drag = _drag;
                if (drag == null) return;
                setState(() {
                  _drag = null;
                  _snapGuideX = null;
                  _snapGuideY = null;
                  _dragBubble = null;
                });
                _finishDrag(drag);
              },
              child: SizedBox.square(
                dimension: 44,
                child: Center(
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 120),
                    opacity: showGrip ? 1.0 : 0.0,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: handle.inherited
                            ? AkEditorStageTokens.inheritedHighlight
                            : selected
                            ? AkSemantic.hudOverlay.accent
                            : AkSemantic.hudOverlay.bgSurface,
                        shape: BoxShape.circle,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(3),
                        child: Icon(
                          Icons.open_with,
                          color: handle.inherited || selected
                              ? AkSemantic.hudOverlay.accentFg
                              : AkSemantic.hudOverlay.fg,
                          size: 16,
                        ),
                      ),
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

  void _setZoom(double next) {
    final clamped = next.clamp(0.5, 2.0);
    setState(() {
      _zoom = clamped;
      if ((clamped - 1.0).abs() < 0.01) _pan = Offset.zero;
    });
  }

  void _resetViewport() {
    setState(() {
      _zoom = 1.0;
      _pan = Offset.zero;
    });
  }

  Widget _buildBranchSwitcher() {
    const hud = AkSemantic.hudOverlay;
    final activeChoices = _choicesForBeat(_decisionNodes);
    final entries = <AkMenuEntry<String>>[];
    String buttonLabel;
    if (_decisionNodes.length == 1) {
      final node = _decisionNodes.single;
      final effective =
          activeChoices[node.commandIndex] ??
          node.options
              .firstWhere(
                (o) => !o.disabled,
                orElse: () => const StageDecisionOption(label: '无', value: ''),
              )
              .value;
      final activeOpt = node.options.firstWhere(
        (o) => o.value == effective,
        orElse: () => node.options.first,
      );
      final shortLabel = activeOpt.label.length > 8
          ? '${activeOpt.label.substring(0, 8)}…'
          : activeOpt.label;
      buttonLabel = '分支路线：$shortLabel';
      entries.add(
        AkMenuEntry.header(
          node.prompt.isEmpty
              ? '分镜 ${node.beatIndex + 1} · 选择路线'
              : '「${node.prompt}」',
        ),
      );
      for (final opt in node.options) {
        entries.add(
          AkMenuEntry(
            value: '${node.commandIndex}\u0001${opt.value}',
            label: opt.label.isEmpty ? '选项 ${opt.value}' : opt.label,
            selected: !opt.disabled && opt.value == effective,
            enabled: !opt.disabled,
          ),
        );
      }
    } else {
      buttonLabel = '分支路线（${_decisionNodes.length}）';
      for (var i = 0; i < _decisionNodes.length; i++) {
        final node = _decisionNodes[i];
        if (i > 0) entries.add(const AkMenuEntry.divider());
        final effective =
            activeChoices[node.commandIndex] ??
            node.options
                .firstWhere(
                  (o) => !o.disabled,
                  orElse: () =>
                      const StageDecisionOption(label: '无', value: ''),
                )
                .value;
        entries.add(
          AkMenuEntry.header(
            node.prompt.isEmpty
                ? '分镜 ${node.beatIndex + 1} · 分支 ${i + 1}'
                : '分镜 ${node.beatIndex + 1} · ${node.prompt}',
          ),
        );
        for (final opt in node.options) {
          entries.add(
            AkMenuEntry(
              value: '${node.commandIndex}\u0001${opt.value}',
              label: opt.label.isEmpty ? '选项 ${opt.value}' : opt.label,
              selected: !opt.disabled && opt.value == effective,
              enabled: !opt.disabled,
            ),
          );
        }
      }
    }

    return AkMenuButton<String>(
      key: const ValueKey('stage-branch-switcher'),
      tooltip: '切换分支路线预览',
      size: AkControlSize.xs,
      itemBuilder: (_) => entries,
      onSelected: (encoded) {
        final sep = encoded.indexOf('\u0001');
        if (sep <= 0) return;
        final cmdIndex = int.tryParse(encoded.substring(0, sep));
        if (cmdIndex == null) return;
        final value = encoded.substring(sep + 1);
        _selectBranchOption(cmdIndex, value);
      },
      child: Container(
        decoration: BoxDecoration(
          color: hud.bgCanvas,
          borderRadius: AkRadius.none,
          border: Border.all(
            color: activeChoices.isNotEmpty ? hud.accent : hud.borderSubtle,
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.alt_route,
              size: 14,
              color: activeChoices.isNotEmpty ? hud.accent : hud.fg,
            ),
            const SizedBox(width: 4),
            Text(
              buttonLabel,
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: 11,
                color: activeChoices.isNotEmpty ? hud.accent : hud.fg,
              ),
            ),
            const SizedBox(width: 2),
            Icon(Icons.arrow_drop_down, size: 14, color: hud.fgMuted),
          ],
        ),
      ),
    );
  }

  List<(int index, String label)> _skippedObjectEntries() {
    if (_skippedCommands.isEmpty) return const [];
    final commands =
        widget.project.scenes[widget.scene].beats[widget.beat].commands;
    final items = <(int, String)>[];
    final sorted = _skippedCommands.toList()..sort();
    for (final index in sorted) {
      if (index < 0 || index >= commands.length) continue;
      final cmd = commands[index];
      if (cmd.raw != null) continue;
      final label = switch (cmd.tag) {
        'background' => editorFields['background']!.$1,
        'image' => editorFields['image']!.$1,
        'charslot' =>
          '立绘（${switch (_slot(cmd.value('slot'))) {
            'l' => '左',
            'r' => '右',
            _ => '中',
          }}）',
        'subtitle' => '舞台文字',
        _ => '',
      };
      if (label.isNotEmpty) items.add((index, label));
    }
    return items;
  }

  Widget _hudOverlay(List<_Handle> handles) {
    const hud = AkSemantic.hudOverlay;
    final zoomPct = '${(_zoom * 100).round()}%';
    final skippedObjects = _skippedObjectEntries();
    final showObjectTrigger = handles.isNotEmpty || skippedObjects.isNotEmpty;
    final showMicroPlay = _canMicroPlay || _microPlaying;
    return AkHudScope(
      child: Stack(
        children: [
          // 左上角：舞台对象列表浮层按钮与分支路线选择器（P0-4 / L-02）
          if (showObjectTrigger || _decisionNodes.isNotEmpty)
            Positioned(
              top: 6,
              left: 6,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (showObjectTrigger)
                        Container(
                          decoration: BoxDecoration(
                            color: hud.bgCanvas,
                            borderRadius: AkRadius.none,
                            border: Border.all(color: hud.borderSubtle),
                          ),
                          child: Material(
                            color: Colors.transparent,
                            child: InkWell(
                              borderRadius: AkRadius.none,
                              onTap: () =>
                                  setState(() => _showObjects = !_showObjects),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.layers_outlined,
                                      size: 14,
                                      color: hud.fg,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      '对象 ${handles.length}',
                                      style: TextStyle(
                                        fontFamily: AkTypography.sans,
                                        fontSize: 11,
                                        color: hud.fg,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (showObjectTrigger && _decisionNodes.isNotEmpty)
                        const SizedBox(width: 6),
                      if (_decisionNodes.isNotEmpty) _buildBranchSwitcher(),
                    ],
                  ),
                  if (_showObjects && showObjectTrigger)
                    Container(
                      margin: const EdgeInsets.only(top: 4),
                      constraints: const BoxConstraints(
                        maxWidth: 240,
                        maxHeight: 190,
                      ),
                      decoration: BoxDecoration(
                        color: hud.bgSurface,
                        borderRadius: AkRadius.none,
                        border: Border.all(color: hud.border),
                      ),
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        children: [
                          for (final h in handles)
                            InkWell(
                              onTap: () {
                                if (!h.inherited) {
                                  setState(() => _selectedInherited = null);
                                  widget.onSelectCommand?.call(h.index);
                                } else {
                                  setState(
                                    () => _selectedInherited =
                                        _selectedInherited == h.index
                                        ? null
                                        : h.index,
                                  );
                                }
                              },
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 5,
                                ),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 6,
                                      height: 6,
                                      decoration: BoxDecoration(
                                        color: h.inherited
                                            ? AkEditorStageTokens
                                                  .inheritedHighlight
                                            : h.index == widget.selected
                                            ? hud.accent
                                            : hud.fgMuted,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        h.inherited
                                            ? '${h.label}（继承）'
                                            : h.label,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontFamily: AkTypography.sans,
                                          fontSize: 11,
                                          color: h.index == widget.selected
                                              ? hud.accent
                                              : hud.fg,
                                        ),
                                      ),
                                    ),
                                    if (h.inherited &&
                                        _selectedInherited == h.index) ...[
                                      AkIconButton(
                                        tooltip: '跳转来源指令',
                                        size: AkControlSize.xs,
                                        iconSize: 12,
                                        color: hud.fg,
                                        icon: Icons.my_location,
                                        onPressed: () =>
                                            widget.onGotoInheritedSource?.call(
                                              h.sourceScene,
                                              h.sourceBeat,
                                              h.sourceCommand,
                                            ),
                                      ),
                                      AkIconButton(
                                        tooltip: '在当前分镜插入覆盖指令',
                                        size: AkControlSize.xs,
                                        iconSize: 12,
                                        color: hud.accent,
                                        icon: Icons.add_box_outlined,
                                        onPressed: () => widget.onInheritedDrag
                                            ?.call(_inheritedRequestFor(h)),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          for (final item in skippedObjects)
                            InkWell(
                              onTap: () =>
                                  widget.onSelectCommand?.call(item.$1),
                              child: Opacity(
                                opacity: 0.55,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 5,
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        width: 6,
                                        height: 6,
                                        decoration: BoxDecoration(
                                          color: hud.warning,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          item.$2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontFamily: AkTypography.sans,
                                            fontSize: 11,
                                            color: hud.fgMuted,
                                          ),
                                        ),
                                      ),
                                      const AkTag(
                                        '当前分支不执行',
                                        tone: AkTagTone.warningSoft,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          // 左下角：单条演出即时试放（Micro-Play）悬浮按钮（L-02）
          if (showMicroPlay)
            Positioned(
              left: 6,
              bottom: 6,
              child: AkButton(
                key: const ValueKey('stage-micro-play-button'),
                size: AkControlSize.xs,
                variant: _microPlaying
                    ? AkButtonVariant.primary
                    : AkButtonVariant.standard,
                icon: _microPlaying ? Icons.stop : Icons.play_arrow,
                label: _microPlaying ? '停止试放' : '试放本条动态',
                onPressed: _microPlaying
                    ? () => _stopMicroPlay(restoreStatic: true)
                    : () => unawaited(_startMicroPlay()),
              ),
            ),
          // 右下角：50%–200% 缩放与适配控件（P0-4）
          Positioned(
            right: 6,
            bottom: 6,
            child: Container(
              decoration: BoxDecoration(
                color: hud.bgCanvas,
                borderRadius: AkRadius.none,
                border: Border.all(color: hud.borderSubtle),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(left: 6, right: 2),
                    child: Text(
                      'H/中键拖动平移',
                      style: AkTypography.tabular.copyWith(
                        fontSize: 10,
                        color: hud.fgMuted,
                      ),
                    ),
                  ),
                  AkIconButton(
                    tooltip: '缩小舞台',
                    size: AkControlSize.xs,
                    iconSize: 14,
                    color: hud.fg,
                    onPressed: _zoom > 0.5
                        ? () => _setZoom(_zoom - 0.25)
                        : null,
                    icon: Icons.remove,
                  ),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _resetViewport,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Text(
                        zoomPct,
                        style: AkTypography.tabular.copyWith(
                          fontSize: 11,
                          color: hud.fg,
                        ),
                      ),
                    ),
                  ),
                  AkIconButton(
                    tooltip: '放大舞台',
                    size: AkControlSize.xs,
                    iconSize: 14,
                    color: hud.fg,
                    onPressed: _zoom < 2.0
                        ? () => _setZoom(_zoom + 0.25)
                        : null,
                    icon: Icons.add,
                  ),
                  if (_zoom != 1.0 || _pan != Offset.zero)
                    AkIconButton(
                      tooltip: '适配窗口（双击舞台）',
                      size: AkControlSize.xs,
                      iconSize: 14,
                      color: hud.accent,
                      onPressed: _resetViewport,
                      icon: Icons.fit_screen,
                    ),
                ],
              ),
            ),
          ),
          // 拖动数值气泡
          if (_dragBubble != null)
            Positioned(
              top: 8,
              left: 0,
              right: 0,
              child: Center(
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: hud.bgSurface,
                      borderRadius: AkRadius.none,
                      border: Border.all(color: hud.accent),
                    ),
                    child: Text(
                      _dragBubble!,
                      style: AkTypography.tabular.copyWith(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: hud.fg,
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

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final baseScale = math.min(box.maxWidth / 1280, box.maxHeight / 720);
      if (baseScale <= 0 || !baseScale.isFinite) return const SizedBox.shrink();
      final viewport = Size(1280 * baseScale, 720 * baseScale);
      final scale = baseScale * _zoom;
      final size = Size(1280 * scale, 720 * scale);
      final stage = _stage;
      final warnings = [?_error, ...?stage?.engine.warnings];
      final handles = stage != null && !_loading
          ? _handles(stage)
          : const <_Handle>[];
      return KeyboardListener(
        focusNode: _focusNode,
        onKeyEvent: _nudge,
        child: SizedBox.fromSize(
          size: viewport,
          child: ClipRect(
            child: ColoredBox(
              color: AkEditorStageTokens.stageBackdrop,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fill(
                    child: AkContextMenuRegion<String>(
                      key: const ValueKey('stage-bg-context'),
                      behavior: HitTestBehavior.opaque,
                      onBeforeOpen: (_) => _focusNode.requestFocus(),
                      itemBuilder: (_, _) => [
                        const AkMenuEntry.header('预览舞台'),
                        AkMenuEntry(
                          value: 'fit',
                          label: '适配窗口（100%）',
                          icon: Icons.fit_screen,
                          enabled: _zoom != 1.0 || _pan != Offset.zero,
                        ),
                        AkMenuEntry(
                          value: 'zoom_in',
                          label: '放大舞台',
                          icon: Icons.zoom_in,
                          enabled: _zoom < 2.0,
                        ),
                        AkMenuEntry(
                          value: 'zoom_out',
                          label: '缩小舞台',
                          icon: Icons.zoom_out,
                          enabled: _zoom > 0.5,
                        ),
                        if (handles.isNotEmpty)
                          AkMenuEntry(
                            value: 'toggle_objects',
                            label: _showObjects
                                ? '隐藏对象列表'
                                : '显示对象列表（${handles.length}）',
                            icon: Icons.layers_outlined,
                          ),
                        if (widget.onAddCommand != null ||
                            widget.onFullscreenPreview != null) ...[
                          const AkMenuEntry.divider(),
                          if (widget.onAddCommand != null)
                            const AkMenuEntry(
                              value: 'add_command',
                              label: '添加演出指令…',
                              icon: Icons.add,
                            ),
                          if (widget.onFullscreenPreview != null)
                            const AkMenuEntry(
                              value: 'fullscreen',
                              label: '全屏试播',
                              icon: Icons.fullscreen,
                            ),
                        ],
                      ],
                      onSelected: (action) {
                        switch (action) {
                          case 'fit':
                            _resetViewport();
                          case 'zoom_in':
                            _setZoom(_zoom + 0.25);
                          case 'zoom_out':
                            _setZoom(_zoom - 0.25);
                          case 'toggle_objects':
                            setState(() => _showObjects = !_showObjects);
                          case 'add_command':
                            widget.onAddCommand?.call();
                          case 'fullscreen':
                            widget.onFullscreenPreview?.call();
                        }
                      },
                      child: Listener(
                        onPointerDown: (e) {
                          if (e.buttons & kMiddleMouseButton != 0) {
                            setState(() => _panPointers++);
                          }
                        },
                        onPointerUp: (_) {
                          if (_panPointers > 0) setState(() => _panPointers--);
                        },
                        onPointerCancel: (_) {
                          if (_panPointers > 0) setState(() => _panPointers--);
                        },
                        onPointerMove: (e) {
                          if (_panPointers > 0) {
                            setState(() => _pan += e.delta);
                          }
                        },
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: _focusNode.requestFocus,
                          onDoubleTap: _resetViewport,
                          // 空格交给全局播放/暂停；按住 H 或中键拖拽才平移舞台。
                          onPanUpdate: _panKeyDown || _zoom > 1.0
                              ? (d) => setState(() => _pan += d.delta)
                              : null,
                          child: const SizedBox.expand(),
                        ),
                      ),
                    ),
                  ),
                  Center(
                    child: Transform.translate(
                      offset: _pan,
                      child: OverflowBox(
                        maxWidth: size.width,
                        maxHeight: size.height,
                        child: SizedBox.fromSize(
                          size: size,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              if (stage != null)
                                IgnorePointer(
                                  child: StoryStage(
                                    engine: stage.engine,
                                    catalog: stage.catalog,
                                    textures: stage.textures,
                                  ),
                                ),
                              // 吸附参考线
                              if (_snapGuideX != null)
                                Positioned(
                                  left: (_snapGuideX! * scale).clamp(
                                    0.0,
                                    size.width - 1,
                                  ),
                                  top: 0,
                                  bottom: 0,
                                  child: IgnorePointer(
                                    child: Container(
                                      width: 1,
                                      color: AkEditorStageTokens.snapGuide,
                                    ),
                                  ),
                                ),
                              if (_snapGuideY != null)
                                Positioned(
                                  top: (_snapGuideY! * scale).clamp(
                                    0.0,
                                    size.height - 1,
                                  ),
                                  left: 0,
                                  right: 0,
                                  child: IgnorePointer(
                                    child: Container(
                                      height: 1,
                                      color: AkEditorStageTokens.snapGuide,
                                    ),
                                  ),
                                ),
                              for (final handle in handles)
                                _outline(
                                  handle,
                                  size,
                                  scale,
                                  !handle.inherited &&
                                      handle.index == widget.selected,
                                ),
                              for (final handle in handles)
                                if (!handle.inherited &&
                                    handle.index == widget.selected)
                                  ..._subtitleTransformHandles(
                                    handle,
                                    size,
                                    scale,
                                  ),
                              for (final handle in handles)
                                _handle(handle, handles, size, scale),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  _hudOverlay(handles),
                  if (_loading)
                    const Align(
                      alignment: Alignment.topCenter,
                      child: AkHudScope(
                        child: AkProgress(value: null, height: 2),
                      ),
                    ),
                  if (!_loading && warnings.isNotEmpty)
                    Positioned(
                      top: 4,
                      right: 4,
                      child: AkHudScope(
                        child: AkIconButton(
                          tooltip: '舞台提示',
                          size: AkControlSize.sm,
                          color: AkSemantic.hudOverlay.warning,
                          icon: Icons.warning_amber,
                          onPressed: () => widget.onIssues(warnings),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// 绘制虚线矩形轮廓，用于区分继承对象与本地对象。
class _DashedOutlinePainter extends CustomPainter {
  const _DashedOutlinePainter({required this.color, required this.strokeWidth});

  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;
    final path = Path()..addRect(Offset.zero & size);
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final end = math.min(distance + 6, metric.length);
        canvas.drawPath(metric.extractPath(distance, end), paint);
        distance += 10;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedOutlinePainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.strokeWidth != strokeWidth;
}

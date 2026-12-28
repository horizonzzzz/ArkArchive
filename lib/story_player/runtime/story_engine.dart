import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../script.dart';
import '../stage_state.dart';
import '../fx/fx_asset.dart';
import '../fx/fx_loader.dart';
import '../fx/fx_simulation.dart';
import 'story_audio.dart';
import 'story_video.dart';
import 'playback_checkpoint.dart';
import '../../story_editor/preview_runner/story_engine_observer.dart';

part 'story_engine_scene_commands.dart';
part 'story_engine_character_commands.dart';
part 'story_engine_overlay_commands.dart';

typedef CommandHandler = Future<void> Function(StoryCommand command);

/// 停顿点缩影里仅保留基础背景与立绘槽位，不模拟复杂演出层。
class StoryPreviewCharacter {
  const StoryPreviewCharacter(this.slot, this.name, {this.brightness = 1});

  final String slot, name;

  /// 立绘压暗：focus 语义下非聚焦槽位为 0.5，缩影如实还原。
  final double brightness;
}

/// 进度条可跳转的剧情停顿点。commandIndex 是脚本命令索引，而不是行号。
class StoryStopPoint {
  const StoryStopPoint({
    required this.commandIndex,
    required this.line,
    required this.speaker,
    required this.text,
    required this.kind,
    this.ordinal = 0,
    this.background = '',
    this.backgroundFit = '',
    this.blockerDark = false,
    this.characters = const [],
  });

  final int commandIndex;

  /// 1 起始的停顿点序号，供缩影卡「第 X / N 句」显示。
  final int ordinal;
  final int line;
  final String speaker;
  final String text;
  final String kind;
  final String background;

  /// 背景 screenadapt 缺省为空串（不缩放），与运行时 _image 语义一致。
  final String backgroundFit;

  /// 停顿点时刻处于全黑 blocker 的黑幕演出段。
  final bool blockerDark;
  final List<StoryPreviewCharacter> characters;

  bool get isChoice => kind == 'choice';
}

/// 播放速度档位；数值与参考端 button_auto / quick_play 的档位逐项一致。
class PlaySpeed {
  const PlaySpeed({
    required this.typingMs,
    required this.animateRatio,
    required this.autoWaitBase,
    required this.autoWaitPerChar,
  });
  final double typingMs;
  final double animateRatio;
  final double autoWaitBase;
  final double autoWaitPerChar;
}

const buttonSpeeds = [
  PlaySpeed(
    typingMs: 40,
    animateRatio: 1,
    autoWaitBase: 1.5,
    autoWaitPerChar: .03,
  ),
  PlaySpeed(
    typingMs: 10,
    animateRatio: 1,
    autoWaitBase: .5,
    autoWaitPerChar: .015,
  ),
  PlaySpeed(
    typingMs: 10,
    animateRatio: 1,
    autoWaitBase: .25,
    autoWaitPerChar: .01,
  ),
];

const quickSpeeds = [
  PlaySpeed(
    typingMs: 10,
    animateRatio: 0,
    autoWaitBase: .2,
    autoWaitPerChar: 0,
  ),
  PlaySpeed(typingMs: 5, animateRatio: 0, autoWaitBase: .1, autoWaitPerChar: 0),
  PlaySpeed(
    typingMs: 2.5,
    animateRatio: 0,
    autoWaitBase: .05,
    autoWaitPerChar: 0,
  ),
  PlaySpeed(
    typingMs: 1.25,
    animateRatio: 0,
    autoWaitBase: .025,
    autoWaitPerChar: 0,
  ),
];

/// 默认打字间隔（毫秒），参考端以 40ms 为基准换算贴纸与 multiline 的 delay 参数。
const baseTypingMs = 40.0;

class _Animation {
  _Animation(
    this.durationMs,
    this.update, {
    this.loop = false,
    double delayMs = 0,
  }) : elapsed = -delayMs;
  final double durationMs;
  final void Function(double) update;
  final bool loop;
  double elapsed;
  final done = Completer<void>();
}

/// 镜头或立绘震动的随机折线；复刻参考端 hr/gr 的分段算法。
class ShakePath {
  ShakePath(this.segments);
  final List<({double ratio, double x, double y})> segments;

  Offset at(double t) {
    final c = t.clamp(0.0, 1.0);
    var start = 0.0, x = 0.0, y = 0.0;
    for (final seg in segments) {
      final end = start + seg.ratio;
      if (c <= end || identical(seg, segments.last)) {
        final local = seg.ratio > 0
            ? ((c - start) / seg.ratio).clamp(0.0, 1.0)
            : 1.0;
        return Offset(x + (seg.x - x) * local, y + (seg.y - y) * local);
      }
      start = end;
      x = seg.x;
      y = seg.y;
    }
    return Offset.zero;
  }
}

ShakePath buildShakePath({
  required double durationMs,
  required double vibrato,
  required double randomness,
  required double xStrength,
  required double yStrength,
  required bool fadeOut,
  bool vectorBased = true,
  math.Random? random,
}) {
  final rng = random ?? math.Random();
  final seconds = math.max(0, durationMs) / 1000;
  final count = math.max(2, (math.max(0, vibrato) * seconds).truncate());
  final rand = math.max(0.0, randomness);
  double rr(double a, double b) => a + (b - a) * rng.nextDouble();
  final strengths = List.generate(count, (i) => fadeOut ? i + 1.0 : 1.0);
  final total = strengths.fold<double>(0, (a, b) => a + b);
  var angle = rr(0, 360);
  Offset clamp3(Offset v, double max) {
    final n = v.distance;
    if (n <= max || n <= 1e-5) return v;
    return v / n * max;
  }

  final segments = <({double ratio, double x, double y})>[];
  for (var r = 0; r < count; r++) {
    final weight = strengths[r];
    if (r == count - 1) {
      segments.add((ratio: weight / total, x: 0, y: 0));
      continue;
    }
    if (r > 0) angle = angle - 180 + rr(-rand, rand);
    final theta = angle * math.pi / 180;
    final phi = rr(-rand, rand) * math.pi / 180;
    final d = math.cos(theta);
    final f = Offset(
      d * xStrength * math.cos(phi),
      math.sin(theta) * xStrength,
    );
    final damp = fadeOut ? 1 - r / count : 1.0;
    if (!vectorBased) {
      segments.add((ratio: weight / total, x: f.dx * damp, y: f.dy * damp));
      continue;
    }
    final m = clamp3(f, xStrength);
    final h = clamp3(Offset(m.dx, f.dy), yStrength);
    final n = Offset(m.dx, h.dy).distance;
    final dir = n <= 1e-5 ? Offset.zero : Offset(m.dx / n, h.dy / n);
    segments.add((
      ratio: weight / total,
      x: dir.dx * xStrength * damp,
      y: dir.dy * xStrength * damp,
    ));
  }
  return ShakePath(segments);
}

/// 命名缓动，与参考端 V 目录同名同式；未知名字回退 OutQuad。
double applyEase(String? name, double t) {
  final x = t.clamp(0.0, 1.0);
  double i;
  switch (name?.trim()) {
    case null:
    case '':
    case 'Linear':
      i = x;
    case 'OutQuad':
      i = 1 - (1 - x) * (1 - x);
    case 'InQuad':
      i = x * x;
    case 'InOutQuad':
      i = x < .5 ? 2 * x * x : 1 - (-2 * x + 2) * (-2 * x + 2) / 2;
    case 'InCubic':
      i = x * x * x;
    case 'OutCubic':
      i = 1 - (1 - x) * (1 - x) * (1 - x);
    case 'InOutCubic':
      i = x < .5
          ? 4 * x * x * x
          : 1 - (-2 * x + 2) * (-2 * x + 2) * (-2 * x + 2) / 2;
    case 'InSine':
      i = 1 - math.cos(x * math.pi / 2);
    case 'OutSine':
      i = math.sin(x * math.pi / 2);
    case 'InOutSine':
      i = -(math.cos(math.pi * x) - 1) / 2;
    case 'InQuart':
      i = x * x * x * x;
    case 'OutQuart':
      i = 1 - (1 - x) * (1 - x) * (1 - x) * (1 - x);
    case 'InOutQuart':
      i = x < .5
          ? 8 * x * x * x * x
          : 1 - (-2 * x + 2) * (-2 * x + 2) * (-2 * x + 2) * (-2 * x + 2) / 2;
    case 'InQuint':
      i = x * x * x * x * x;
    case 'OutQuint':
      i = 1 - (1 - x) * (1 - x) * (1 - x) * (1 - x) * (1 - x);
    case 'InOutQuint':
      i = x < .5
          ? 16 * x * x * x * x * x
          : 1 -
                (-2 * x + 2) *
                    (-2 * x + 2) *
                    (-2 * x + 2) *
                    (-2 * x + 2) *
                    (-2 * x + 2) /
                    2;
    case 'InExpo':
      i = x == 0 ? 0 : math.pow(2, 10 * x - 10).toDouble();
    case 'OutExpo':
      i = x == 1 ? 1 : 1 - math.pow(2, -10 * x).toDouble();
    case 'InOutExpo':
      i = x == 0
          ? 0
          : x == 1
          ? 1
          : x < .5
          ? math.pow(2, 20 * x - 10) / 2
          : (2 - math.pow(2, -20 * x + 10)) / 2;
    case 'InCirc':
      i = 1 - math.sqrt(1 - x * x);
    case 'OutCirc':
      i = math.sqrt(1 - (x - 1) * (x - 1));
    case 'InOutCirc':
      i = x < .5
          ? (1 - math.sqrt(1 - (2 * x) * (2 * x))) / 2
          : (math.sqrt(1 - (-2 * x + 2) * (-2 * x + 2)) + 1) / 2;
    case 'InBounce':
      i = 1 - _outBounce(1 - x);
    case 'OutBounce':
      i = _outBounce(x);
    case 'InOutBounce':
      i = x < .5
          ? (1 - _outBounce(1 - 2 * x)) / 2
          : (1 + _outBounce(2 * x - 1)) / 2;
    case 'InBack':
      i = 2.70158 * x * x * x - 1.70158 * x * x;
    case 'OutBack':
      i =
          1 +
          2.70158 * (x - 1) * (x - 1) * (x - 1) +
          1.70158 * (x - 1) * (x - 1);
    case 'Flash':
      i = x;
    case 'InFlash':
      i = x * x;
    case 'OutFlash':
      i = -x * (x - 2);
    case 'InOutFlash':
      i = x < .5 ? 2 * x * x : 1 - (-2 * x + 2) * (-2 * x + 2) / 2;
    default:
      i = 1 - (1 - x) * (1 - x);
  }
  return i.clamp(0.0, 1.0);
}

double _outBounce(double x) {
  const n = 2.75;
  if (x < 1 / n) return 7.5625 * x * x;
  if (x < 2 / n) {
    final e = x - 1.5 / n;
    return 7.5625 * e * e + .75;
  }
  if (x < 2.5 / n) {
    final e = x - 2.25 / n;
    return 7.5625 * e * e + .9375;
  }
  final e = x - 2.625 / n;
  return 7.5625 * e * e + .984375;
}

double _lerp(double a, double b, double t) => a + (b - a) * t;
double _easeOutCubic(double t) => 1 - (1 - t) * (1 - t) * (1 - t);
double _easeOutQuad(double t) => 1 - (1 - t) * (1 - t);
double _smoothstep(double t) => t * t * (3 - 2 * t);

class _Motion {
  ShakePath? shake;
  double shakeStartUs = -1, shakeDurationMs = 0;
  double jumpStartUs = -1, jumpPower = 0, jumpCycle = 1, jumpDurationMs = 0;
}

class _StickerStep {
  _StickerStep(
    this.kind,
    this.durationMs,
    this.join,
    this.fromPos,
    this.toPos, {
    this.from = 0,
    this.to = 0,
  });
  final String kind; // position | rotation | alpha
  final double durationMs;
  final bool join;
  final Offset? fromPos, toPos;
  final double from, to;
}

/// 指令与可见状态分离；所有等待都能由重播或 dispose 取消。
/// 指令语义对齐 PRTS 生产播放器 StoryPlayer.DH9HUkmm.js（2026-11-03 审计版）。
class StoryEngine extends ChangeNotifier {
  StoryEngine(
    StoryScript script, {
    StoryAudio? audio,
    StoryVideo? video,
    this.elapsed,
    this.variables = const {},
    this.typingInterval = const Duration(milliseconds: 40),
    this.autoWaitSeconds,
    this.firstRead = true,
    this.doctorName = '博士',
    this.characterArtSize,
    this.imageNaturalWidth,
    this.effectAssets = const {},
    this.manualClock = false,
    this.observer,
    int? randomSeed,
  }) : _script = script,
       audio = audio ?? SilentStoryAudio(),
       video = video ?? NoopStoryVideo(),
       _random = randomSeed == null ? math.Random() : math.Random(randomSeed) {
    // 默认注入的 Noop 输出把警告回传引擎诊断，与旧版跳过行为一致。
    if (video == null) {
      (this.video as NoopStoryVideo).onWarning = warn;
    }
    defaultSpeed = PlaySpeed(
      typingMs: typingInterval.inMicroseconds / 1000,
      animateRatio: 1,
      autoWaitBase: 1.5,
      autoWaitPerChar: .03,
    );
    _parseHeader();
    _collectSkipNodes();
    _registerBuiltins();
    if (!manualClock) {
      _clock.start();
    }
    _syncTicker();
  }

  StoryScript _script;
  StoryScript get script => _script;
  final StoryAudio audio;
  final StoryVideo video;
  final Map<String, dynamic> variables;
  final Duration typingInterval;
  final double? autoWaitSeconds;
  final Duration Function()? elapsed;
  final bool firstRead;

  /// 手动步进模式：禁用内部 16ms 定时器并由外部逐帧推进虚拟时钟，用于离屏视频导出。
  final bool manualClock;

  /// 可选执行观察者；为 null 时执行路径与旧实现完全一致。
  final StoryEngineObserver? observer;
  Duration _manualElapsed = Duration.zero;
  int _visualRevision = 0;

  /// 舞台视觉状态修订号；仅在状态或动画实际发生变化时递增，供离屏渲染复用静止帧缓存。
  int get visualRevision => _visualRevision;

  /// 当前逻辑演出时钟（微秒），供离线音轨记录器对齐精确事件时刻。
  double get playbackMicros => _nowUs();

  /// 替换剧本中 `{@nickname}` 占位符的博士称呼。
  final String doctorName;

  /// 从 character.json 读取立绘标称尺寸，供 zoom 轴心位移计算。
  final Offset? Function(String name)? characterArtSize;

  /// 图片原始宽度（像素），供 showitem cutin 窗口缺省宽度计算（参考端回退 100）。
  final double? Function(String image)? imageNaturalWidth;
  final Map<String, FxAsset> effectAssets;
  final Map<String, CommandHandler> handlers = {};
  final List<String> warnings = [];
  final Map<String, _Animation> _animations = {};
  final Stopwatch _clock = Stopwatch();
  Timer? _ticker;
  late final PlaySpeed defaultSpeed;
  final math.Random _random;
  final Map<String, _Motion> _motions = {};
  final Map<String, List<_StickerStep>> _stickerTweens = {};
  final Map<String, double> _slotDeadlines = {};

  StageState state = StageState();
  int cursor = 0, _epoch = 0;
  final List<int> _playbackTrace = [];
  static const int _maxPlaybackTraceLength = 100000;
  bool _advanceLoopAborted = false;

  /// 最近一次 `advance()` 是否因检测到跳转死循环而被安全中止。
  bool get advanceLoopAborted => _advanceLoopAborted;

  void _recordPlaybackTrace(int step) {
    if (_playbackTrace.length < _maxPlaybackTraceLength) {
      _playbackTrace.add(step);
    }
  }

  final Map<String, StoryCommand> _resumeTracks = {};
  bool _rebuilding = false;
  (int, Completer<void>)? _videoPlayback;

  /// 当前视频的标识，用于确认框关闭后核对仍是同一段视频。
  Object? get videoSession {
    final playback = _videoPlayback;
    return playback != null && playback.$1 == _epoch ? playback.$2 : null;
  }

  Future<void> skipVideo(Object session) async {
    final skip = _videoPlayback?.$2;
    if (_disposed ||
        skip == null ||
        skip.isCompleted ||
        !identical(session, videoSession)) {
      return;
    }
    skip.complete();
    try {
      await video.stop();
    } catch (e) {
      if (!_disposed) warn('停止视频失败：$e');
    }
  }

  int get checkpointRevision =>
      cursor > 0 || running || _playbackTrace.isNotEmpty
      ? _playbackTrace.length + 1
      : 0;

  /// 当前运行周期内引擎实际执行过的指令索引轨迹（按执行顺序，不含内部负数事件）。
  Iterable<int> get executedCommandIndices =>
      _playbackTrace.where((step) => step >= 0);

  PlaybackCheckpoint? get checkpoint {
    if (_rebuilding || finished) return null;
    if (running && cursor == 0 && _playbackTrace.isEmpty) {
      return PlaybackCheckpoint(cursor: 0, trace: const []);
    }
    return !running &&
            (_waitingInput || state.choices.isNotEmpty) &&
            _playbackTrace.isNotEmpty
        ? PlaybackCheckpoint(cursor: cursor, trace: _playbackTrace)
        : null;
  }

  double _lastTick = 0, _typingTime = 0, _typingScale = 1, _autoClickAt = -1;
  bool running = false,
      finished = false,
      paused = false,
      _disposed = false,
      _waitingInput = false;
  String autoMode = 'default';
  int speedLevel = 0;
  bool theaterMode = false;
  String _theaterRestore = 'default';
  int _theaterRestoreLevel = 0;

  // 分支状态：selectedValue 为 0（未选择）时放行全部行。
  int _selectedValue = 0;
  Set<int>? _predicates;
  List<int> _decisionValues = const [];
  final Set<int> _skippedIndices = {};

  /// 最近一次重放中被 `predicate` 门控跳过的脚本指令全局索引集合。
  Set<int> get skippedIndices => Set.unmodifiable(_skippedIndices);

  // multiline 续接状态。
  String? _overlayLogSource;
  String _multilineName = '', _multilineText = '', _multilineRawText = '';
  bool _multilineEnd = false, _multilineLogged = false;
  int _multilineShownChars = 0,
      _multilineStopCommandIndex = -1,
      _multilineLine = 0;

  // 跳过节点。
  final List<({int index, String mode})> _skipNodes = [];
  int _skipNodeIndex = 0;
  String _currentSkipMode = 'skip';
  int _skipToIndex = -1;

  // 镜头震动。
  ShakePath? _shakePath;
  double _shakeStartUs = 0, _shakeDurationMs = 0;
  bool _shakeInfinite = false;
  Completer<void>? _shakeWaiter;
  bool _itemSlotInUse = false;

  int get totalCharacters => plainText(state.text).runes.length;
  bool get typing => state.dialogueVisible && state.revealed < totalCharacters;
  bool get waitingInput => _waitingInput;

  /// 临时快进倍率：0 表示关闭；2/4/8/16 表示按住长按期间剧情时钟的倍速。
  /// 长按期间手动模式（default）也会临时自动推进对白，松手即停，不改动 autoMode。
  int _fastForwarding = 0;
  bool get fastForwarding => _fastForwarding > 0;
  int get fastForwardMultiplier => _fastForwarding;
  double _lastClockUs = 0, _playbackUs = 0;

  PlaySpeed get currentSpeed => switch (autoMode) {
    'button_auto' when autoWaitSeconds != null => PlaySpeed(
      typingMs:
          typingInterval.inMicroseconds /
          1000 *
          buttonSpeeds[math.min(speedLevel, buttonSpeeds.length - 1)].typingMs /
          40,
      animateRatio: 1,
      autoWaitBase:
          autoWaitSeconds! *
          buttonSpeeds[math.min(speedLevel, buttonSpeeds.length - 1)]
              .autoWaitBase /
          1.5,
      autoWaitPerChar: 0,
    ),
    'button_auto' =>
      buttonSpeeds[math.min(speedLevel, buttonSpeeds.length - 1)],
    'quick_play' => quickSpeeds[math.min(speedLevel, quickSpeeds.length - 1)],
    _ => defaultSpeed,
  };

  /// 设置临时快进倍率；小于 2 视为关闭。切换前先按旧倍率结算已过时间。
  void setFastForward(int multiplier) {
    final value = multiplier >= 2 ? multiplier : 0;
    if (_fastForwarding == value || _disposed) return;
    // 先按旧倍率结算，避免把上次 tick 后的时间误算到新倍率。
    _lastTick = _nowUs();
    _fastForwarding = value;
    if (value == 0 && autoMode == 'default') _autoClickAt = -1;
    _changed();
  }

  double _nowUs() {
    final clockUs =
        (elapsed?.call().inMicroseconds ??
            (manualClock
                ? _manualElapsed.inMicroseconds
                : _clock.elapsedMicroseconds)) +
        .0;
    // 所有演出共用逻辑时钟，使运行中的动画和等待也能即时切换倍率。
    _playbackUs +=
        (clockUs - _lastClockUs) * (_fastForwarding > 0 ? _fastForwarding : 1);
    _lastClockUs = clockUs;
    return _playbackUs;
  }

  /// 离屏导出步进：将虚拟时钟推进到 [targetElapsed] 并排空当帧就绪的指令微任务。
  Future<void> stepFrame(Duration targetElapsed) async {
    assert(manualClock, 'stepFrame 仅应在 manualClock 模式下调用');
    if (_disposed || paused) return;
    if (targetElapsed > _manualElapsed) {
      _manualElapsed = targetElapsed;
    }
    final beforeCursor = cursor;
    _tick();
    await drainMicrotasks();
    if (cursor != beforeCursor) {
      _visualRevision++;
    }
  }

  /// 排空当前帧由动画完成或 `start()`/`advance()`/`choose()` 调度的同步微任务，
  /// 避免在 `manualClock` 下因 `await` 阻塞动画（如开场 `delay`/`blocker`）而死锁。
  Future<void> drainMicrotasks() async {
    for (var i = 0; i < 64; i++) {
      final prevRev = _visualRevision;
      final prevCursor = cursor;
      final prevRunning = running;
      await Future<void>.microtask(() {});
      if (_disposed) return;
      if (_visualRevision == prevRev &&
          cursor == prevCursor &&
          running == prevRunning) {
        break;
      }
    }
  }

  double scaled(double seconds) => seconds * currentSpeed.animateRatio;

  /// 将文本中的 `{@nickname}` 替换为当前生效的博士称呼。
  static String replaceNickname(String text, String doctorName) {
    final effective = doctorName.trim().isEmpty ? '博士' : doctorName.trim();
    return text.replaceAll('{@nickname}', effective);
  }

  String translate(String text, {bool keepNickname = false}) {
    final effectiveDoctor = doctorName.trim().isEmpty
        ? '博士'
        : doctorName.trim();
    return text.replaceAllMapped(
      RegExp(r'\{@([^}]+)\}'),
      (m) => m[1] == 'nickname'
          ? (keepNickname ? m[0]! : effectiveDoctor)
          : variables[m[1]]?.toString() ?? m[0]!,
    );
  }

  static String plainText(String text) => text
      .replaceAll(
        RegExp(r'</?(?:color|b|i|size)(?:=[^>]*)?>', caseSensitive: false),
        '',
      )
      .replaceAll(r'\n', '\n');

  void register(String tag, CommandHandler handler) =>
      handlers[tag.toLowerCase()] = handler;
  void warn(String text) {
    if (!warnings.contains(text)) warnings.add(text);
  }

  /// 编辑器快照缓存用来避免保留仍在逐帧变化的引擎。
  bool get hasActiveTicker => _ticker?.isActive ?? false;

  /// 当前是否仍有一次性动画、震动或特效在逐帧推进（供单条试放结束检测）。
  bool get hasActivePreviewMotion =>
      _animations.isNotEmpty ||
      _shakePath != null ||
      state.effects.any((e) => e.simulation.active);

  /// 通知舞台层视觉属性已被就地修改（如编辑器跳过重放直接调整透明度/缩放/色罩）。
  void markVisualDirty() => _changed();

  /// 立即终止单条试放中的临时动画、震动与帧驱动。
  void stopPreviewMotion() {
    _epoch++;
    _cancelAnimations();
    _cancelShake();
    _syncTicker();
    _changed();
  }

  /// 在已完成前置状态重建后，不走 `_rebuilding` 跳过分支，单步试放指定指令的完整动画。
  /// 试放副本会移除阻塞等待标记，避免 `Future.delayed` 挂起或切指令后残留后台任务。
  Future<void> executeSingleForPreview(int commandIndex) async {
    if (_disposed ||
        commandIndex < 0 ||
        commandIndex >= script.commands.length) {
      return;
    }
    final source = script.commands[commandIndex];
    final cleanedArgs = Map<String, String>.from(source.args)
      ..remove('block')
      ..remove('isblock')
      ..remove('blok');
    final command = StoryCommand(
      source.tag,
      Map.unmodifiable(cleanedArgs),
      source.text,
      source.line,
      source.raw,
    );
    _rebuilding = false;
    running = true;
    cursor = commandIndex + 1;
    final epoch = _epoch;
    _changed();
    try {
      await _executeCommand(command);
    } finally {
      if (epoch == _epoch) {
        running = false;
        _changed();
      }
    }
  }

  bool get _needsTicker {
    if (paused || _disposed || _rebuilding) return false;
    if (running ||
        typing ||
        state.effects.isNotEmpty ||
        _animations.isNotEmpty) {
      return true;
    }
    if (_motions.isNotEmpty || _shakePath != null) {
      return true;
    }
    if (state.interludes.values.any(
      (frame) => frame.visible && frame.voiceActive,
    )) {
      return true;
    }
    final overlays = [state.subtitle, ...state.stickers.values];
    if (overlays.any(
      (overlay) =>
          overlay != null &&
          overlay.visible &&
          overlay.revealed < plainText(overlay.text).runes.length,
    )) {
      return true;
    }
    if (state.timer case final timer?
        when timer.visible && timer.startMicros >= 0) {
      return true;
    }
    if (state.stamps.any((stamp) => stamp.elapsedMs < 5000)) return true;
    return _waitingInput &&
        !running &&
        !finished &&
        state.choices.isEmpty &&
        (autoMode != 'default' || _fastForwarding > 0);
  }

  void _syncTicker() {
    if (manualClock) {
      _ticker?.cancel();
      _ticker = null;
      return;
    }
    if (_needsTicker) {
      if (_ticker != null) return;
      _lastTick = _nowUs();
      _ticker = Timer.periodic(const Duration(milliseconds: 16), (_) {
        _tick();
        _syncTicker();
      });
      return;
    }
    _ticker?.cancel();
    _ticker = null;
    _lastTick = _nowUs();
  }

  void _changed() {
    _visualRevision++;
    _syncTicker();
    if (!_disposed && !manualClock) notifyListeners();
  }

  String _slot(String value) => switch (value.trim().toLowerCase()) {
    'left' || 'l' || 'char_left' => 'l',
    'right' || 'r' || 'char_right' => 'r',
    'm' || 'middle' || 'center' || 'c' || 'char_middle' => 'm',
    _ => '',
  };

  Offset _point(String text, [Offset? fallback]) {
    final parts = text.split(',');
    if (parts.length != 2) return fallback ?? Offset.zero;
    final x = double.tryParse(parts[0].trim()),
        y = double.tryParse(parts[1].trim());
    return x != null && y != null && x.isFinite && y.isFinite
        ? Offset(x, y)
        : fallback ?? Offset.zero;
  }

  bool _hasPoint(String text) {
    final parts = text.split(',');
    if (parts.length != 2) return false;
    return double.tryParse(parts[0].trim()) != null &&
        double.tryParse(parts[1].trim()) != null;
  }

  List<double> _numbers(String text) => text
      .split('/')
      .map((s) => double.tryParse(s.trim().replaceAll(',', '')))
      .whereType<double>()
      .toList();

  /// 解析 "r,g,b,a"（0~1 浮点），与参考端 ha 一致。
  (double, double, double, double)? _color(String text) {
    final parts = text.split(',');
    if (parts.length != 4) return null;
    final values = parts.map((s) => double.tryParse(s.trim()) ?? 1).toList();
    return (values[0], values[1], values[2], values[3]);
  }

  void _parseHeader() {
    for (final c in script.commands) {
      if (c.tag != 'header') continue;
      const fitModes = {0: 'DEFAULT', 1: 'BLACK_MASK'};
      var fit = c.value('fit_mode', 'DEFAULT').toUpperCase();
      final numeric = int.tryParse(fit);
      if (numeric != null && fitModes.containsKey(numeric)) {
        fit = fitModes[numeric]!;
      }
      final tutorial = c.flag('is_tutorial');
      final videoOnly = c.flag('is_video_only');
      final skippableArg = c.args['is_skippable'];
      final autoableArg = c.args['is_autoable'];
      state.metadata = HeaderMeta(
        fitMode: fit == 'BLACK_MASK' ? 'BLACK_MASK' : 'DEFAULT',
        title: c.text,
        isTutorial: tutorial,
        isVideoOnly: videoOnly,
        isSkippable: skippableArg == null
            ? !tutorial
            : c.flag('is_skippable', true),
        isAutoable: autoableArg == null
            ? !tutorial && !videoOnly
            : c.flag('is_autoable', true),
      );
      break;
    }
  }

  void _collectSkipNodes() {
    for (var i = 0; i < script.commands.length; i++) {
      final c = script.commands[i];
      if (c.tag == 'skipnode') {
        _skipNodes.add((
          index: i,
          mode: c.value('mode') == 'nofirstskip' ? 'nofirstskip' : 'skip',
        ));
      } else if (c.tag == 'skiptothis' && _skipToIndex < 0) {
        _skipToIndex = i;
      }
    }
  }

  bool get canSkipNode {
    final active = !finished;
    final hasNode = _skipToIndex >= 0 || _skipNodes.isNotEmpty;
    final beforeTarget = _skipToIndex < 0 || cursor <= _skipToIndex;
    final allowed =
        state.metadata.isSkippable &&
        (_currentSkipMode != 'nofirstskip' || firstRead);
    return active && hasNode && beforeTarget && allowed;
  }

  void _tick() {
    final now = _nowUs();
    final dt = (now - _lastTick) / 1000;
    _lastTick = now;
    if (paused || _disposed || _rebuilding) return;
    var changed = false;
    for (final effect in state.effects.toList()) {
      final delayMs = effect.delayRemaining * 1000;
      final advanceMs = math.max(0.0, dt - delayMs).toDouble();
      effect.delayRemaining = math.max(0.0, delayMs - dt).toDouble() / 1000;
      if (delayMs > 0 && advanceMs == 0) {
        changed = true;
        continue;
      }
      effect.simulation.advance(advanceMs / 1000);
      changed = true;
      if (!effect.simulation.active) state.effects.remove(effect);
    }
    for (final frame in state.interludes.values) {
      if (!frame.voiceActive || !frame.visible) continue;
      frame.voicePhase = (frame.voicePhase + dt / 1000) % (math.pi * 2);
      changed = true;
    }
    for (final entry in _animations.entries.toList()) {
      final a = entry.value;
      a.elapsed += dt;
      if (a.elapsed < 0) continue;
      final progress = a.elapsed / a.durationMs;
      final t = a.loop ? progress % 1 : progress.clamp(0.0, 1.0);
      a.update(t);
      changed = true;
      if (!a.loop && t >= 1 && identical(_animations[entry.key], a)) {
        _animations.remove(entry.key);
        if (!a.done.isCompleted) a.done.complete();
      }
    }
    if (typing) {
      _typingTime += dt;
      final interval = math.max(0, currentSpeed.typingMs * _typingScale);
      final count = interval <= 0
          ? totalCharacters
          : (_typingTime / interval).floor();
      if (count != state.revealed) {
        state.revealed = math.min(count, totalCharacters);
        changed = true;
      }
    }
    final overlays = [state.subtitle, ...state.stickers.values];
    for (final overlay in overlays) {
      if (overlay == null || !overlay.visible) continue;
      final total = plainText(overlay.text).runes.length;
      if (overlay.revealed >= total) continue;
      overlay.typingTime += dt;
      final count = overlay.typingMs <= 0
          ? total
          : (overlay.typingTime / overlay.typingMs).floor();
      final revealed = math.min(count, total);
      if (revealed != overlay.revealed) {
        overlay.revealed = revealed;
        changed = true;
      }
    }
    final timer = state.timer;
    if (timer != null && timer.visible && timer.startMicros >= 0) {
      final seconds = ((now - timer.startMicros) / 1e6).floor();
      final clamped = timer.limitSeconds >= 0
          ? math.min(seconds, timer.limitSeconds)
          : seconds;
      if (clamped != timer.elapsedSeconds) {
        timer.elapsedSeconds = clamped;
        changed = true;
      }
    }
    for (final stamp in state.stamps) {
      if (stamp.elapsedMs < 5000) {
        stamp.elapsedMs += dt;
        changed = true;
      }
    }
    if (_shakePath != null) {
      final raw = _shakeDurationMs <= 0
          ? 1.0
          : (now - _shakeStartUs) / 1000 / _shakeDurationMs;
      state.shake = _shakePath!.at(
        _shakeInfinite ? raw % 1.0 : raw.clamp(0.0, 1.0),
      );
      changed = true;
      if (!_shakeInfinite && (now - _shakeStartUs) / 1000 >= _shakeDurationMs) {
        state.shake = Offset.zero;
        _shakePath = null;
        _shakeWaiter?.complete();
        _shakeWaiter = null;
      }
    }
    if (_tickMotions(now)) changed = true;
    if (_waitingInput &&
        !typing &&
        !overlays.any(
          (o) =>
              o != null &&
              o.visible &&
              o.revealed < plainText(o.text).runes.length,
        ) &&
        !running &&
        !finished &&
        state.choices.isEmpty &&
        (autoMode != 'default' || _fastForwarding > 0)) {
      if (_autoClickAt < 0) {
        _autoClickAt =
            now +
            (currentSpeed.autoWaitBase +
                    plainText(state.text).length *
                        currentSpeed.autoWaitPerChar) *
                1e6;
      } else if (now >= _autoClickAt) {
        _autoClickAt = -1;
        unawaited(advance());
      }
    } else {
      _autoClickAt = -1;
    }
    if (changed) _changed();
  }

  /// 立绘跳跃与抖动按各自轨迹推进；返回是否有可见变化。
  bool _tickMotions(double nowUs) {
    var changed = false;
    for (final entry in _motions.entries.toList()) {
      final slot = entry.key;
      final motion = entry.value;
      final node = state.characters.lastWhereOrNull((n) => n.slot == slot);
      if (node == null) {
        _motions.remove(slot);
        continue;
      }
      final shake = motion.shake;
      if (shake != null) {
        final t = motion.shakeDurationMs <= 0
            ? 1.0
            : (nowUs - motion.shakeStartUs) / 1000 / motion.shakeDurationMs;
        if (t >= 1) {
          node.shakeOffsetX = 0;
          node.shakeOffsetY = 0;
          motion.shake = null;
        } else {
          final o = shake.at(t);
          node.shakeOffsetX = o.dx;
          node.shakeOffsetY = -o.dy;
        }
        changed = true;
      }
      if (motion.jumpStartUs >= 0) {
        final t = motion.jumpDurationMs <= 0
            ? 1.0
            : (nowUs - motion.jumpStartUs) / 1000 / motion.jumpDurationMs;
        if (t >= 1) {
          node.jumpOffsetY = 0;
          motion.jumpStartUs = -1;
        } else {
          final r = math.min(_easeOutCubic(t), 1) / motion.jumpCycle;
          final o = r.floorToDouble();
          final s = r - o;
          node.jumpOffsetY =
              motion.jumpPower *
              (o % 2 == 0 ? _easeOutQuad(s) : _easeOutQuad(1 - s));
        }
        changed = true;
      }
    }
    return changed;
  }

  void _startShake(
    String slot,
    double durationMs,
    double power,
    double times,
    double randomness, {
    bool stop = false,
  }) {
    final node = state.characters.lastWhereOrNull((n) => n.slot == slot);
    final motion = _motions[slot] ??= _Motion();
    if (stop || node == null) {
      motion.shake = null;
      if (node != null) {
        node.shakeOffsetX = 0;
        node.shakeOffsetY = 0;
      }
      return;
    }
    motion.shake = buildShakePath(
      durationMs: durationMs,
      vibrato: times,
      randomness: randomness,
      xStrength: power,
      yStrength: power,
      fadeOut: true,
      vectorBased: false,
      random: _random,
    );
    motion.shakeStartUs = _nowUs();
    motion.shakeDurationMs = durationMs;
  }

  void _startJump(String slot, double power, double times, double durationMs) {
    final node = state.characters.lastWhereOrNull((n) => n.slot == slot);
    final motion = _motions[slot] ??= _Motion();
    if (node == null) return;
    node.jumpOffsetY = 0;
    if (durationMs <= 0) return;
    motion.jumpStartUs = _nowUs();
    motion.jumpPower = power;
    motion.jumpCycle = 1 / (math.max(1, times) * 2);
    motion.jumpDurationMs = durationMs;
  }

  void _resetMotions() {
    _motions.clear();
    for (final node in state.characters) {
      node.shakeOffsetX = 0;
      node.shakeOffsetY = 0;
      node.jumpOffsetY = 0;
    }
  }

  Future<void> _effect(StoryCommand c) async {
    final group = c.tag;
    final layer = c.number('layer').toInt();
    final name = c.value('name');
    final seconds = scaled(c.number('fadetime', .3));
    final fades = c.flag('fade');
    final delay = math.max(0.0, scaled(c.number('delay'))).toDouble();
    final key = 'fx:$group:$layer';
    if (_rebuilding && group == 'effect') return;
    if (name.isEmpty) {
      final clearing = state.effects
          .where(
            (e) =>
                e.group == group &&
                (c.value('layer').trim().isEmpty || e.layer == layer),
          )
          .toList();
      Future<void> clear(StageEffect effect) async {
        if (effect.delayRemaining > 0) {
          _cancelAnimation(
            'fx:${effect.group}:${effect.layer}:${identityHashCode(effect)}',
          );
          state.effects.remove(effect);
          _changed();
          return;
        }
        final alpha = effect.alpha;
        await animate(
          'fx:$group:${effect.layer}:${identityHashCode(effect)}',
          fades ? seconds : 0,
          (t) => effect.alpha = alpha * (1 - t),
        );
        state.effects.remove(effect);
        _changed();
      }

      final done = Future.wait(clearing.map(clear));
      if (c.flag('block')) {
        await done;
      } else {
        unawaited(done);
      }
      return;
    }
    if (group == 'bgeffect') {
      final replaced = state.effects
          .where((e) => e.group == group && e.layer == layer)
          .toList();
      for (final previous in replaced) {
        _cancelAnimation('$key:${identityHashCode(previous)}');
        state.effects.remove(previous);
      }
    }
    late final String resolved;
    try {
      resolved = resolveFxName(name, variables);
    } on FormatException catch (e) {
      warn('第 ${c.line} 行：${e.message}');
      return;
    }
    final asset = effectAssets[resolved];
    if (asset == null) {
      warn('第 ${c.line} 行：特效 $resolved 未加载（未打包或资源加载失败）');
      return;
    }
    final effect = StageEffect(
      FxSimulation(asset, seed: c.line, loop: group == 'effect' ? false : null),
      group: group,
      layer: layer,
      flip: c.number('flip').toInt(),
      offset: Offset(c.number('x'), c.number('y')),
      rotation: c.number('roz') * math.pi / 180,
      rotation3D: Offset(c.number('rox'), c.number('roy')) * (math.pi / 180),
      delayRemaining: delay,
      scale:
          asset.emitters.any(
            (e) =>
                e.geometry != null ||
                e.transform3D != null ||
                e.animation != null,
          )
          ? const Offset(1, 1)
          : Offset(
              math.cos(c.number('roy') * math.pi / 180),
              math.cos(c.number('rox') * math.pi / 180),
            ),
    );
    state.effects.add(effect);
    final done = animate(
      '$key:${identityHashCode(effect)}',
      fades ? seconds : 0,
      (t) => effect.alpha = t,
      delay: delay,
    );
    if (c.flag('block')) {
      if (!fades && delay > 0) {
        await animate('$key:start:${identityHashCode(effect)}', delay, (_) {});
      }
      await done;
    } else {
      unawaited(done);
    }
  }

  Future<void> animate(
    String key,
    double seconds,
    void Function(double) update, {
    String? ease,
    bool loop = false,
    double delay = 0,
  }) {
    final previous = _animations.remove(key);
    if (previous != null && !previous.done.isCompleted) {
      previous.done.complete();
    }
    if (_disposed) return Future.value();
    if (seconds <= 0 || (_rebuilding && !loop)) {
      update(applyEase(ease, 1));
      _changed();
      return Future.value();
    }
    final a = _Animation(
      seconds * 1000,
      (t) => update(applyEase(ease, t)),
      loop: loop,
      delayMs: math.max(0, delay) * 1000,
    );
    _animations[key] = a;
    update(applyEase(ease, 0));
    _changed();
    return a.done.future;
  }

  void _cancelAnimation(String key) {
    final animation = _animations.remove(key);
    if (animation != null && !animation.done.isCompleted) {
      animation.done.complete();
    }
  }

  void _cancelAnimations() {
    for (final a in _animations.values) {
      if (!a.done.isCompleted) a.done.complete();
    }
    _animations.clear();
  }

  Future<void> _transition(
    StoryCommand c,
    String key,
    double seconds,
    void Function(double) update, {
    String blockKey = 'block',
    String? ease,
  }) async {
    final future = animate(key, seconds, update, ease: ease);
    if (c.flag(blockKey)) await future;
  }

  /// 扫描可暂停的对白、多行对白和分支选项。
  /// 这里仅建立脚本层索引，实际状态仍由 seekToStop 重放生成。
  List<StoryStopPoint>? _cachedStopPoints;

  List<StoryStopPoint> get stopPoints =>
      _cachedStopPoints ??= _buildStopPoints();

  List<StoryStopPoint> _buildStopPoints() {
    final points = <StoryStopPoint>[];
    final names = <String, String>{};
    final brightness = <String, double>{};
    var background = '';
    var backgroundFit = '';
    var blockerDark = false;
    for (var i = 0; i < script.commands.length; i++) {
      final command = script.commands[i];
      switch (command.tag) {
        // BackgroundTween 只缩放/位移当前背景，没有 image 参数；
        // 若在这里取 image 会把缩影背景清空，因此不参与摘要。
        case 'background':
          background = command.value('image');
          final adapt = command.args['screenadapt'];
          backgroundFit = adapt is String ? adapt : '';
          break;
        case 'blocker':
          blockerDark = _summarizeBlockerDark(command);
          break;
        case 'charslot':
          final rawSlot = command.value('slot').trim();
          if (rawSlot.isEmpty) {
            names.clear();
            brightness.clear();
          } else {
            final slot = _slot(rawSlot);
            final focusSlots = _focusSlots(command.value('focus', 'all'));
            // _applyFocus 语义：聚焦外的既有立绘统一压暗。
            for (final key in names.keys) {
              brightness[key] = focusSlots.contains(key) ? 1.0 : .5;
            }
            final name = command.value('name');
            if (name == 'char_empty') {
              names.remove(slot);
              brightness.remove(slot);
            } else if (slot.isNotEmpty && name.isNotEmpty) {
              names[slot] = name;
              brightness[slot] = focusSlots.contains(slot) ? 1.0 : .5;
            }
          }
          break;
        case 'character':
          final first = command.value('name');
          final second = command.value('name2');
          final focus = command.number('focus').toInt();
          if (first.isEmpty && second.isEmpty) {
            names.clear();
            brightness.clear();
          } else if (second.isEmpty) {
            names
              ..removeWhere((slot, _) => slot != 'm')
              ..remove('r');
            brightness
              ..removeWhere((slot, _) => slot != 'm')
              ..remove('r');
            if (first.isNotEmpty) {
              names['m'] = first;
              brightness['m'] = focus > 1 ? .5 : 1.0;
            }
          } else {
            names
              ..remove('m')
              ..removeWhere((slot, _) => slot == 'l' || slot == 'r');
            brightness
              ..remove('m')
              ..removeWhere((slot, _) => slot == 'l' || slot == 'r');
            if (first.isNotEmpty) {
              names['l'] = first;
              brightness['l'] = focus > 1 ? .5 : 1.0;
            }
            if (second.isNotEmpty) {
              names['r'] = second;
              // 与 _legacyCharacter 一致：r 槽位 focus=0/2 时点亮，其余压暗。
              brightness['r'] = focus == 0 || focus == 2 ? 1.0 : .5;
            }
          }
          break;
      }
      final point = _stopPointFor(i, command);
      if (point != null) {
        points.add(
          StoryStopPoint(
            commandIndex: point.commandIndex,
            ordinal: points.length + 1,
            line: point.line,
            speaker: point.speaker,
            text: point.text,
            kind: point.kind,
            background: background,
            backgroundFit: backgroundFit,
            blockerDark: blockerDark,
            characters: List.unmodifiable([
              for (final entry in names.entries)
                StoryPreviewCharacter(
                  entry.key,
                  entry.value,
                  brightness: brightness[entry.key] ?? 1,
                ),
            ]),
          ),
        );
      }
    }
    return List.unmodifiable(points);
  }

  /// 摘要层判断停顿点是否处于全黑 blocker：无遮挡图、不透足够暗。
  /// 只取动画终值（to 值），与 _blocker 的落点语义一致。
  bool _summarizeBlockerDark(StoryCommand c) {
    final style = c.value('style', 'default');
    final hasImage = style == 'default' && c.value('image').isNotEmpty;
    if (hasImage) return false;
    final toA = c.args.containsKey('a')
        ? (double.tryParse(c.value('a')) ?? 1).clamp(0.0, 1.0)
        : 1.0;
    if (toA < .6) return false;
    double channel(String key) =>
        (double.tryParse(c.value(key)) ?? 0).clamp(0.0, 1.0);
    return channel('r') <= .05 && channel('g') <= .05 && channel('b') <= .05;
  }

  StoryStopPoint? _stopPointFor(int index, StoryCommand command) {
    final tag = command.tag;
    if (tag == 'decision' && command.value('options').isNotEmpty) {
      return StoryStopPoint(
        commandIndex: index,
        line: command.line,
        speaker: '',
        text: command.value('options').split(';').join(' / '),
        kind: 'choice',
      );
    }
    if ((tag == 'dialogue' ||
            tag == 'dialog' ||
            tag == 'aside' ||
            tag == 'multiline' ||
            tag == 'endtip') &&
        command.text.isNotEmpty) {
      return StoryStopPoint(
        commandIndex: index,
        line: command.line,
        speaker: tag == 'aside' ? '' : command.value('name'),
        text: command.text,
        kind: tag == 'multiline' ? 'multiline' : 'dialogue',
      );
    }
    return null;
  }

  /// 判断 `subtitle` / `sticker` 是否满足静态可阻塞停点条件。
  ///
  /// 与 `_subtitle` / `_sticker` 执行器保持对齐：`subtitle` 校验文本非空与舞台坐标边界；
  /// `sticker` 校验 `id` 非空，并结合 [stickerAlreadyActive] 判定 `block` 默认值
  /// （首次出现默认阻塞，同 `id` 再次出现默认不阻塞）及新建贴纸的坐标边界。
  static bool canSeekOverlayCommand(
    StoryCommand command, {
    bool stickerAlreadyActive = false,
  }) {
    if (command.tag == 'subtitle') {
      if (command.value('text').isEmpty) return false;
      final x = command.number('x'), y = command.number('y');
      return x >= 0 && x <= 1280 && y >= 0 && y <= 720;
    }
    if (command.tag == 'sticker') {
      if (command.value('id').isEmpty) return false;
      final block = command.flag('block', !stickerAlreadyActive);
      if (!block) return false;
      if (stickerAlreadyActive) return true;
      if (command.value('text').isEmpty) return false;
      final x = command.number('x'), y = command.number('y');
      return x >= 0 && x <= 1280 && y >= 0 && y <= 720;
    }
    return false;
  }

  /// 除进度条停顿点外，剧本阅读模式点击阻塞型字幕/贴纸也可作为跳转停点。
  bool _canSeekStopAt(int index, StoryCommand command) {
    if (_stopPointFor(index, command) != null) return true;
    return canSeekOverlayCommand(command);
  }

  double get progress => script.commands.isEmpty
      ? 0
      : (cursor / script.commands.length).clamp(0.0, 1.0);

  /// 从头重放到指定停顿点，确保分支、舞台状态、历史和音轨保持一致。
  /// 未在 [choiceOverrides] 指定的 decision 使用第一个未禁用选项。
  Future<bool> seekToStop(
    StoryStopPoint point, {
    Map<int, String> choiceOverrides = const {},
  }) => seekToCommand(point.commandIndex, choiceOverrides: choiceOverrides);

  /// 重建舞台并定位到 [commandIndex]；[choiceOverrides] 以 `decision` 的
  /// 指令索引为键，指定重放经过该分支时应选中的选项值，使非默认分支也能精准跳转。
  Future<bool> seekToCommand(
    int commandIndex, {
    Map<int, String> choiceOverrides = const {},
  }) => _rebuildTo(
    commandIndex,
    requireStop: true,
    choiceOverrides: choiceOverrides,
  );

  static bool _canReplayFromPreview(StoryCommand command) =>
      switch (command.tag) {
        'dialogue' || 'dialog' || 'aside' || 'subtitle' || 'delay' => true,
        'blocker' || 'background' || 'image' => command.value('image').isEmpty,
        _ => false,
      };

  bool canContinueStaticPreview(StoryScript source, int end, int target) {
    final commands = script.commands;
    return !_disposed &&
        !running &&
        !paused &&
        !finished &&
        !hasActiveTicker &&
        cursor < target &&
        target <= end &&
        commands.length <= end &&
        end <= source.commands.length &&
        (identical(source, script) ||
            Iterable<int>.generate(commands.length)
                .every((i) => identical(commands[i], source.commands[i]))) &&
        source.commands
            .getRange(cursor, end > commands.length ? end : target)
            .every(_canReplayFromPreview);
  }

  /// 从已经重放完成的静止舞台继续。只允许续跑无需新素材的静态指令。
  Future<bool> extendStaticPreview(StoryScript source, int end, int target) {
    if (!canContinueStaticPreview(source, end, target)) {
      return Future.value(false);
    }
    if (end > script.commands.length) {
      _script = StoryScript(source.commands.sublist(0, end));
    }
    return rebuildBefore(target, revealText: true, continueStaticPreview: true);
  }

  /// 创作预览可重建到任意分镜边界，不重演一次性音效和视频。
  Future<bool> rebuildBefore(
    int nextIndex, {
    bool resumeAudio = false,
    bool revealText = false,
    bool continueStaticPreview = false,
    Map<int, String> choiceOverrides = const {},
  }) => _rebuildTo(
    nextIndex - 1,
    requireStop: false,
    resumeAudio: resumeAudio,
    revealText: revealText,
    continueStaticPreview: continueStaticPreview,
    choiceOverrides: choiceOverrides,
  );

  void _resetStateForRebuild() {
    _cancelAnimations();
    _cancelShake();
    _resetMotions();
    clearOverlays();
    unawaited(video.stop());
    final metadata = state.metadata;
    _overlayLogSource = null;
    state = StageState()..metadata = metadata;
    cursor = 0;
    _playbackTrace.clear();
    _resumeTracks.clear();
    _skipNodeIndex = 0;
    _currentSkipMode = 'skip';
    _selectedValue = 0;
    _predicates = null;
    _decisionValues = const [];
    _skippedIndices.clear();
    _slotDeadlines.clear();
    _itemSlotInUse = false;
    _resetMultiline();
    finished = false;
    _waitingInput = false;
    _advanceLoopAborted = false;
    _autoClickAt = -1;
  }

  Future<bool> _rebuildTo(
    int commandIndex, {
    required bool requireStop,
    bool resumeAudio = true,
    bool revealText = false,
    bool continueStaticPreview = false,
    Map<int, String> choiceOverrides = const {},
  }) async {
    if (_disposed ||
        state.metadata.isVideoOnly ||
        commandIndex < (requireStop ? 0 : -1) ||
        commandIndex >= script.commands.length ||
        (requireStop &&
            !_canSeekStopAt(commandIndex, script.commands[commandIndex]))) {
      return false;
    }

    final wasPaused = paused;
    final prevCheckpoint = requireStop ? checkpoint : null;
    // 分支跳转和动态演出继续走完整重放，保留原有定位规则。
    final continuePreview =
        continueStaticPreview &&
        choiceOverrides.isEmpty &&
        !requireStop &&
        !resumeAudio &&
        revealText &&
        !running &&
        !paused &&
        !finished &&
        !hasActiveTicker &&
        cursor <= commandIndex &&
        script.commands
            .getRange(cursor, commandIndex + 1)
            .every(_canReplayFromPreview);
    _epoch++;
    if (!continuePreview) {
      _resetStateForRebuild();
    }
    _rebuilding = true;
    running = true;
    await audio.stop();

    var reached = false;
    var succeeded = false;
    // warp 回环保护：正常剧本重放步数远小于脚本长度的常数倍；
    // 回跳型 warp（可由自定义剧本构造）会让循环永不终止，超限即中止。
    final maxSteps = script.commands.length * 8;
    var steps = 0;
    try {
      while (!_disposed &&
          cursor <= commandIndex &&
          cursor < script.commands.length) {
        final index = cursor;
        final command = script.commands[cursor++];
        if (++steps > maxSteps) break;
        // endtip 不在此过滤：_executeCommand 内部有 _rebuilding 宽免，
        // 与 restore 同路径，否则 default 模式下 seek 到 endtip 必然失败。
        if (command.tag != 'predicate' && !_predicateActive()) {
          _skippedIndices.add(index);
          continue;
        }

        _waitingInput = false;
        _recordPlaybackTrace(index);
        await _executeCommand(command);

        if (state.choices.isNotEmpty) {
          if (requireStop && index == commandIndex) {
            reached = true;
            break;
          }
          final preferred = choiceOverrides[index];
          Choice? choice;
          if (preferred != null && preferred.isNotEmpty) {
            for (final candidate in state.choices) {
              if (!candidate.disabled && candidate.value == preferred) {
                choice = candidate;
                break;
              }
            }
          }
          choice ??= state.choices.firstWhere(
            (candidate) => !candidate.disabled,
            orElse: () => const Choice('', '', disabled: true),
          );
          if (choice.disabled || !_applyChoice(choice.value)) {
            reached = false;
            break;
          }
        }
        if (index == commandIndex) {
          reached = !requireStop || _waitingInput;
          break;
        }
      }

      if (_disposed || (requireStop ? !reached : cursor != commandIndex + 1)) {
        return false;
      }
      if (!requireStop) _waitingInput = false;
      if (revealText) {
        if (typing) state.revealed = totalCharacters;
        _completeOverlayTyping();
      }
      if (resumeAudio) {
        for (final command in _resumeTracks.values) {
          await audio.execute(command);
        }
      }
      if (wasPaused) await audio.pause();
      succeeded = true;
      return true;
    } finally {
      _resumeTracks.clear();
      _rebuilding = false;
      running = false;
      paused = wasPaused;
      _lastTick = _nowUs();
      if (!succeeded && requireStop && !_disposed) {
        // 避免跳转失败后停在无输入的半重置舞台：优先回滚到跳转前断点，否则回到干净初态。
        _resetStateForRebuild();
        if (prevCheckpoint != null && prevCheckpoint.cursor > 0) {
          try {
            await restore(prevCheckpoint);
            paused = wasPaused;
            if (wasPaused) await audio.pause();
          } catch (_) {
            _resetStateForRebuild();
            paused = wasPaused;
          }
        }
      }
      _changed();
    }
  }

  Future<void> start() async {
    if (state.metadata.isVideoOnly) {
      finished = true;
      _waitingInput = false;
      _changed();
      return;
    }
    await advance();
  }

  Future<void> advance() async {
    if (_disposed ||
        paused ||
        running ||
        finished ||
        _advanceLoopAborted ||
        state.choices.isNotEmpty) {
      return;
    }
    if (typing) {
      state.revealed = totalCharacters;
      if (_multilineEnd) _resetMultiline();
      _autoClickAt = -1;
      _changed();
      return;
    }
    if (_completeOverlayTyping()) {
      _autoClickAt = -1;
      _changed();
      return;
    }
    if (cursor >= script.commands.length) {
      _finishCleanup();
      finished = true;
      state.dialogueVisible = false;
      _waitingInput = false;
      _changed();
      return;
    }
    running = true;
    _waitingInput = false;
    final epoch = _epoch;
    _autoClickAt = -1;
    var playedVideo = false;
    _changed();
    try {
      // 无阻塞 warp 回跳可形成永不终止的循环；单次推进按脚本长度常数倍兜底。
      final maxAdvanceSteps = math.max(script.commands.length * 8, 2000);
      var advanceSteps = 0;
      while (!_disposed && epoch == _epoch && cursor < script.commands.length) {
        if (++advanceSteps > maxAdvanceSteps) {
          _advanceLoopAborted = true;
          warn('检测到可能的跳转死循环，已中止继续推进');
          _waitingInput = false;
          running = false;
          break;
        }
        final c = script.commands[cursor++];
        if (c.tag != 'predicate' && !_predicateActive()) {
          continue;
        }
        if (c.tag == 'endtip' && autoMode == 'default') continue;
        _recordPlaybackTrace(cursor - 1);
        if (await _executeCommand(c)) break;
        if (c.tag == 'video') playedVideo = true;
        if (epoch != _epoch || _disposed || state.choices.isNotEmpty) break;
        if (_waitingInput) break;
      }
      if (epoch == _epoch &&
          !_advanceLoopAborted &&
          cursor >= script.commands.length &&
          state.choices.isEmpty &&
          (!state.dialogueVisible || playedVideo) &&
          !_waitingInput) {
        _finishCleanup();
        finished = true;
        state.dialogueVisible = false;
        _waitingInput = false;
      }
    } finally {
      if (epoch == _epoch) {
        running = false;
        _changed();
      }
    }
  }

  bool _applyChoice(String value) {
    final index = state.choices.indexWhere(
      (c) => c.value == value && !c.disabled,
    );
    if (index < 0) return false;
    final observer = this.observer;
    if (observer != null && _pendingDecisionIndex >= 0) {
      observer.onDecisionReached(
        _pendingDecisionIndex,
        _pendingDecisionChoices,
        value,
        playbackMicros / 1000.0,
      );
      _pendingDecisionIndex = -1;
      _pendingDecisionChoices = const [];
    }
    _recordPlaybackTrace(-index - 2);
    _selectedValue = index < _decisionValues.length
        ? _decisionValues[index]
        : 0;
    _predicates = null;
    state.choices = [];
    return true;
  }

  final Map<int, int> _commandReentries = {};
  int _pendingDecisionIndex = -1;
  List<String> _pendingDecisionChoices = const [];

  /// 观察者包装：无观察者时直接走旧实现，保证零行为变化。
  Future<bool> _executeCommand(StoryCommand c) async {
    final observer = this.observer;
    if (observer == null) return _executeCommandCore(c);
    final index = cursor - 1;
    final reentry = (_commandReentries[index] ?? 0) + 1;
    _commandReentries[index] = reentry;
    observer.onCommandStart(index, c, playbackMicros / 1000.0, reentry);
    final blocking = await _executeCommandCore(c);
    observer.onCommandReturn(
      index,
      c,
      playbackMicros / 1000.0,
      blocking,
      reentry,
    );
    return blocking;
  }

  Future<bool> _executeCommandCore(StoryCommand c) async {
    if (c.tag == 'multiline') {
      _runMultiline(c);
      return _waitingInput;
    }
    if (c.tag == 'dialogue' || c.tag == 'dialog' || c.tag == 'aside') {
      if (c.text.isEmpty) {
        for (final frame in state.interludes.values) {
          frame.voiceActive = false;
        }
        state.dialogueVisible = false;
        return false;
      }
      _flushMultiline();
      _showDialogue(
        c.tag == 'aside' ? '' : c.value('name'),
        c.text,
        line: c.line,
      );
      _resetMultiline();
      return true;
    }
    if (c.tag == 'endtip') {
      if ((autoMode != 'default' || _rebuilding) &&
          !state.metadata.isVideoOnly &&
          c.text.isNotEmpty) {
        _flushMultiline();
        _showDialogue('', c.text, line: c.line);
        _resetMultiline();
        return true;
      }
      return false;
    }
    if (c.tag == 'header') return false;
    if (c.tag == 'subtitle' || c.tag == 'sticker') _logOverlay(c);
    final handler = handlers[c.tag];
    if (handler == null) {
      warn('第 ${c.line} 行：暂不支持 [${c.tag}]');
      observer?.onCommandSkipped(
        cursor - 1,
        c,
        playbackMicros / 1000.0,
        'unsupported_tag',
      );
    } else {
      try {
        await handler(c);
        final observer = this.observer;
        if (observer != null &&
            c.tag == 'decision' &&
            state.choices.isNotEmpty) {
          final values = [for (final choice in state.choices) choice.value];
          _pendingDecisionIndex = cursor - 1;
          _pendingDecisionChoices = values;
          observer.onDecisionReached(
            cursor - 1,
            values,
            null,
            playbackMicros / 1000.0,
          );
        }
      } catch (e) {
        warn('第 ${c.line} 行 [${c.tag}]：$e');
      }
    }
    return false;
  }

  void _resetAfterSkip() {
    _epoch++;
    _cancelAnimations();
    _cancelShake();
    _resetMultiline();
    _resetMotions();
    clearOverlays();
    // 跳过节点中断正在播放的剧情视频（参考端 pendingWait.interrupt）。
    unawaited(video.stop());
    _advanceLoopAborted = false;
    running = false;
    _waitingInput = false;
    _autoClickAt = -1;
    state.dialogueVisible = false;
    _changed();
  }

  /// 沿实际执行路径重建场景，避免重播等待、历史音效或改变选项分支。
  Future<void> restore(PlaybackCheckpoint saved) async {
    if (!saved.isValidFor(script) || cursor != 0) {
      throw const FormatException('观看断点已失效');
    }
    if (saved.cursor == 0) {
      await start();
      return;
    }
    _advanceLoopAborted = false;
    _rebuilding = true;
    running = true;
    try {
      for (final step in saved.trace) {
        if (_disposed) return;
        if (step == -1) {
          _resetAfterSkip();
        } else if (step <= -2) {
          final index = -step - 2;
          if (index >= state.choices.length ||
              !_applyChoice(state.choices[index].value)) {
            throw const FormatException('观看断点的选项已失效');
          }
          continue;
        } else {
          cursor = step + 1;
          _waitingInput = false;
          await _executeCommand(script.commands[step]);
        }
        _recordPlaybackTrace(step);
      }
      if (!_waitingInput && state.choices.isEmpty) {
        throw const FormatException('观看断点没有可恢复的对白或选项');
      }
      cursor = saved.cursor;
      _skipNodeIndex = _skipNodes.where((node) => node.index < cursor).length;
      if (_skipNodeIndex > 0) {
        _currentSkipMode = _skipNodes[_skipNodeIndex - 1].mode;
      }
      _resetMotions();
      _autoClickAt = -1;
      for (final command in _resumeTracks.values) {
        await audio.execute(command);
      }
    } finally {
      _resumeTracks.clear();
      _rebuilding = false;
      running = false;
      _lastTick = _nowUs();
      _changed();
    }
  }

  Future<void> _executeAudio(StoryCommand c) async {
    if (!_rebuilding) return audio.execute(c);
    final channel = c.tag.contains('music')
        ? 'music'
        : c.value('channel', c.value('key'));
    if (c.tag.startsWith('play')) {
      if (channel == 'music' || c.flag('loop')) {
        _resumeTracks[channel] = StoryCommand(
          c.tag,
          {...c.args, 'delay': '0', 'crossfade': '0', 'fadetime': '0'},
          c.text,
          c.line,
          c.raw,
        );
      } else {
        _resumeTracks.remove(channel);
      }
    } else if (c.tag.startsWith('stop')) {
      if (channel.isEmpty) {
        _resumeTracks.removeWhere((key, _) => key != 'music');
      } else {
        _resumeTracks.remove(channel);
      }
    } else {
      final track = _resumeTracks[channel];
      if (track != null) {
        _resumeTracks[channel] = StoryCommand(
          track.tag,
          {...track.args, 'volume': c.value('volume', '1')},
          track.text,
          track.line,
          track.raw,
        );
      }
    }
  }

  Future<void> _executeVideo(StoryCommand c) async {
    // 断点重建与 seek 重演不重播视频（一次性演出，与非循环音效一致）。
    if (_rebuilding) return;
    final skip = Completer<void>();
    _videoPlayback = (_epoch, skip);
    _changed();
    try {
      await Future.any([video.execute(c), skip.future]);
    } finally {
      if (identical(_videoPlayback?.$2, skip)) {
        _videoPlayback = null;
        _changed();
      }
    }
  }

  bool _predicateActive() =>
      _selectedValue == 0 ||
      _predicates == null ||
      _predicates!.isEmpty ||
      _predicates!.contains(_selectedValue);

  void _showDialogue(
    String speaker,
    String text, {
    int line = 0,
    int startIndex = 0,
    int? stopCommandIndex,
    bool log = true,
    String? rawTextOverride,
  }) {
    _overlayLogSource = null;
    state.speaker = translate(speaker);
    state.text = translate(text).replaceAll(r'\n', '\n');
    state.rawSpeaker = translate(speaker, keepNickname: true);
    state.rawText =
        rawTextOverride ??
        translate(text, keepNickname: true).replaceAll(r'\n', '\n');
    for (final frame in state.interludes.values) {
      frame.voiceActive =
          frame.visible &&
          frame.charName.isNotEmpty &&
          frame.charName == state.speaker;
    }
    final total = totalCharacters;
    state.revealed = startIndex.clamp(0, total);
    _typingTime = currentSpeed.typingMs <= 0
        ? 0
        : state.revealed * _typingScale * currentSpeed.typingMs;
    state.dialogueVisible = true;
    if (log) {
      state.history.add(
        DialogueLine(
          state.speaker,
          state.text,
          line,
          stopCommandIndex: stopCommandIndex ?? cursor - 1,
          rawSpeaker: state.rawSpeaker,
          rawText: state.rawText,
        ),
      );
    }
    _waitingInput = true;
    observer?.onDialogueChanged(
      stopCommandIndex ?? math.max(0, cursor - 1),
      state.speaker,
      state.text,
      playbackMicros / 1000.0,
    );
    _changed();
  }

  void _runMultiline(StoryCommand c) {
    final text = translate(c.text).replaceAll(r'\n', '\n');
    if (text.isEmpty) {
      state.dialogueVisible = false;
      return;
    }
    final rawText = translate(
      c.text,
      keepNickname: true,
    ).replaceAll(r'\n', '\n');
    if (_multilineText.isEmpty) {
      _multilineName = c.value('name');
      _multilineStopCommandIndex = cursor - 1;
      _multilineLine = c.line;
    }
    _multilineText += text;
    _multilineRawText += rawText;
    _multilineEnd = c.flag('end');
    final delayArg = double.tryParse(c.value('delay'));
    _typingScale = delayArg == null ? 1 : delayArg / (baseTypingMs / 1000);
    _showDialogue(
      _multilineName,
      _multilineText,
      line: c.line,
      startIndex: _multilineShownChars,
      log: false,
      rawTextOverride: _multilineRawText,
    );
    _multilineShownChars = totalCharacters;
    if (_multilineEnd) {
      state.history.add(
        DialogueLine(
          translate(_multilineName),
          _multilineText,
          c.line,
          stopCommandIndex: _multilineStopCommandIndex,
          rawSpeaker: translate(_multilineName, keepNickname: true),
          rawText: _multilineRawText,
        ),
      );
      _resetMultiline();
    }
  }

  void _flushMultiline() {
    if (_multilineText.isEmpty || _multilineLogged) return;
    _multilineLogged = true;
    state.history.add(
      DialogueLine(
        translate(_multilineName),
        _multilineText,
        _multilineLine,
        stopCommandIndex: _multilineStopCommandIndex,
        rawSpeaker: translate(_multilineName, keepNickname: true),
        rawText: _multilineRawText,
      ),
    );
  }

  void _resetMultiline() {
    _multilineName = '';
    _multilineText = '';
    _multilineRawText = '';
    _multilineEnd = false;
    _multilineShownChars = 0;
    _multilineStopCommandIndex = -1;
    _multilineLine = 0;
    _multilineLogged = false;
    _typingScale = 1;
  }

  bool _completeOverlayTyping() {
    var result = false;
    final s = state.subtitle;
    if (s != null && s.visible && s.revealed < plainText(s.text).runes.length) {
      s.revealed = plainText(s.text).runes.length;
      result = true;
    }
    for (final sticker in state.stickers.values) {
      if (sticker.visible &&
          sticker.revealed < plainText(sticker.text).runes.length) {
        sticker.revealed = plainText(sticker.text).runes.length;
        result = true;
      }
    }
    return result;
  }

  Future<void> choose(String value) async {
    if (!_applyChoice(value)) return;
    _changed();
    await advance();
  }

  Future<void> skipNode() async {
    if (!canSkipNode || autoMode == 'quick_play') return;
    if (_skipToIndex >= 0 && cursor <= _skipToIndex) {
      cursor = _skipToIndex + 1;
      theaterMode = false;
      setAutoMode('default');
      _skipNodeIndex = _skipNodes.length;
      _currentSkipMode = 'skip';
    } else if (_skipToIndex >= 0) {
      return;
    } else if (_skipNodeIndex < _skipNodes.length) {
      final node = _skipNodes[_skipNodeIndex++];
      _currentSkipMode = node.mode;
      final allowed =
          state.metadata.isSkippable &&
          (_currentSkipMode != 'nofirstskip' || firstRead);
      cursor = allowed ? node.index + 1 : script.commands.length;
    } else {
      cursor = script.commands.length;
    }
    if (cursor >= script.commands.length) {
      // 参考端 resetItemSlot：跳到结尾时立即清除 showitem 槽位。
      _itemSlotInUse = false;
      state.showItems.clear();
    }
    _recordPlaybackTrace(-1);
    _resetAfterSkip();
    if (cursor < script.commands.length) {
      unawaited(advance());
    } else {
      finished = true;
      _waitingInput = false;
      _changed();
    }
  }

  void _cancelShake() {
    _shakePath = null;
    state.shake = Offset.zero;
    _shakeWaiter?.complete();
    _shakeWaiter = null;
  }

  /// 播放结束清理：参考端 finishPlayback 清 animtext/avgdisplay 并重置 showitem 槽位。
  void _finishCleanup() {
    state.stamps.clear();
    state.avgDisplays.clear();
    _itemSlotInUse = false;
    state.showItems.clear();
  }

  /// 清理所有浮层（跳过节点与重播时使用），与参考端行为一致。
  void clearOverlays() {
    state.subtitle = null;
    state.stickers.clear();
    state.timer = null;
    state.stamps.clear();
    state.cutins.clear();
    state.interludes.clear();
    _stickerTweens.clear();
  }

  Future<void> restart() async {
    _epoch++;
    _cancelAnimations();
    _cancelShake();
    _resetMotions();
    clearOverlays();
    final metadata = state.metadata;
    _overlayLogSource = null;
    state = StageState()..metadata = metadata;
    cursor = 0;
    _playbackTrace.clear();
    _resumeTracks.clear();
    running = false;
    finished = false;
    _waitingInput = false;
    _advanceLoopAborted = false;
    _selectedValue = 0;
    _predicates = null;
    _decisionValues = const [];
    _skippedIndices.clear();
    _skipNodeIndex = 0;
    _currentSkipMode = 'skip';
    _slotDeadlines.clear();
    _itemSlotInUse = false;
    _resetMultiline();
    await audio.stop();
    unawaited(video.stop());
    if (!_disposed) {
      _changed();
      await advance();
    }
  }

  Future<void> setPaused(bool value) async {
    paused = value;
    if (value) {
      await audio.pause();
      await video.pause();
    } else {
      await video.resume();
      await audio.resume();
    }
    _changed();
  }

  void setAutoPlay(bool value) =>
      setAutoMode(value ? 'button_auto' : 'default');

  /// 自动播放模式：default（手动）/ button_auto（自动）/ quick_play（快速）。
  void setAutoMode(String mode) {
    if (mode != 'default' &&
        !state.metadata.isAutoable &&
        !theaterMode &&
        !manualClock) {
      return;
    }
    autoMode = mode;
    _autoClickAt = -1;
    _changed();
  }

  void setSpeedLevel(int level) {
    speedLevel = math.max(0, level);
    _autoClickAt = -1;
    _changed();
  }

  void _registerBuiltins() {
    register('header', (_) async {});
    register('delay', (c) async {
      await animate('delay', scaled(c.number('time')), (_) {});
    });
    register('decision', (c) async {
      _overlayLogSource = null;
      _flushMultiline();
      _resetMultiline();
      final rawOptions = c.value('options');
      if (rawOptions.isEmpty) {
        _selectedValue = 0;
        _predicates = null;
        warn('第 ${c.line} 行：decision 缺少 options 参数');
        return;
      }
      final options = rawOptions.split(';');
      final values = c
          .value('values')
          .split(';')
          .map((s) => int.tryParse(s.trim()) ?? 0)
          .toList();
      state.choices = [
        for (var i = 0; i < options.length; i++)
          Choice(
            translate(
              options[i].startsWith('&') ? options[i].substring(1) : options[i],
            ),
            i < values.length ? values[i].toString() : '0',
            disabled: options[i].startsWith('&'),
          ),
      ];
      _decisionValues = values;
      if (options.length > 4) warn('第 ${c.line} 行：decision 选项超过 4 个');
    });
    register('predicate', (c) async {
      // 参考端：references 缺省/为空表示放行全部。
      final raw = c.value('references');
      _predicates = raw.isEmpty
          ? <int>{}
          : raw.split(';').map((s) => int.tryParse(s.trim()) ?? 0).toSet();
    });
    register('label', (_) async {});
    register('gotostage', (_) async {});
    register('warp', (c) async {
      final target = script.commands.indexWhere(
        (x) => x.tag == 'label' && x.value('name') == c.value('name'),
      );
      if (target < 0) {
        warn('第 ${c.line} 行：跳转目标不存在：${c.value('name')}');
        return;
      }
      cursor = target + 1;
    });
    register('skipnode', (_) async {
      if (_skipNodeIndex < _skipNodes.length) {
        _currentSkipMode = _skipNodes[_skipNodeIndex++].mode;
      }
    });
    register('skiptothis', (_) async {});
    register('theater', (c) async {
      if (c.flag('mode', true)) {
        _theaterRestore = autoMode;
        _theaterRestoreLevel = speedLevel;
        theaterMode = true;
        speedLevel = 0;
        setAutoMode('button_auto');
      } else {
        theaterMode = false;
        speedLevel = _theaterRestoreLevel;
        setAutoMode(
          manualClock && _theaterRestore == 'default'
              ? 'button_auto'
              : _theaterRestore,
        );
      }
      _changed();
    });
    register('bgeffect', _effect);
    register('effect', _effect);
    // 参考端（StoryPlayer.DH9HUkmm.js case`video`）：url 优先、res 次之；
    // 播放阻塞指令队列直到结束或出错，重建路径不重演，中断由 stop 触发。
    // URL 解析与平台播放器在 StoryVideo 输出层，与音频同构。
    register('video', _executeVideo);
    register('spellstickerclear', (_) async {});
    for (final tag in [
      'playmusic',
      'stopmusic',
      'musicvolume',
      'playsound',
      'stopsound',
      'soundvolume',
    ]) {
      register(tag, _executeAudio);
    }
    // ---- 图层与场景 ----
    for (final tag in ['background', 'image']) {
      register(tag, _image);
    }
    for (final tag in ['backgroundtween', 'imagetween']) {
      register(tag, _imageTween);
    }
    register('imagerotate', _imageRotate);
    register('blocker', _blocker);
    register('curtain', _curtain);
    register('cameraeffect', _cameraEffect);
    register('camerashake', _cameraShake);
    register('focusout', _focusOut);
    register('focusparam', _focusParam);
    register('charslot', _characterSlot);
    register('character', _legacyCharacter);
    register('characteraction', _characterAction);
    for (final tag in ['gridbg', 'verticalbg', 'largebg', 'largeimg']) {
      register(tag, _gridScene);
    }
    for (final tag in ['largebgtween', 'largeimgtween']) {
      register(tag, _largeTween);
    }
    register('cgitem', _cgItem);
    register('hidecgitem', _hideCgItem);
    register('avgdisplay', _avgDisplay);
    register('showitem', _showItem);
    register('hideitem', _hideItem);
    register('charactercutin', _characterCutin);
    // ---- 浮层与文字 ----
    register('subtitle', _subtitle);
    register('sticker', _sticker);
    register('stickertween', _stickerTween);
    register('timersticker', _timerSticker);
    register('timerclear', _timerClear);
    register('stickerclear', _stickerClear);
    register('animtext', _animText);
    register('interlude', _interlude);
  }

  // ============ 背景 / 图片 ============

  /// 立绘的标称尺寸（zoom 位移计算用）；由外部注入 character.json 的尺寸解析。
  Offset _characterSize(String slot) {
    final node = state.characters.lastWhereOrNull((n) => n.slot == slot);
    if (node == null) return const Offset(1024, 1024);
    final size = characterArtSize?.call(node.name);
    return size ?? const Offset(1024, 1024);
  }

  // ============ 多图拼接场景 ============

  @override
  void dispose() {
    _disposed = true;
    _epoch++;
    _ticker?.cancel();
    _cancelAnimations();
    _cancelShake();
    _clock.stop();
    unawaited(audio.dispose());
    unawaited(video.dispose());
    super.dispose();
  }
}

extension _LastWhereOrNull<T> on Iterable<T> {
  T? lastWhereOrNull(bool Function(T) test) {
    T? result;
    for (final item in this) {
      if (test(item)) result = item;
    }
    return result;
  }
}

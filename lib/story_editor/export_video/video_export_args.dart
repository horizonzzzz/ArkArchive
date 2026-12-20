import 'dart:async';
import 'dart:math' as math;

import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/runtime/story_engine.dart';
import 'package:arknights_story_player/story_player/stage_state.dart';
import 'package:arknights_story_player/story_player/ui/stage_frame_painter.dart';

import 'video_export_config.dart';

/// 单个分支在导出弹窗中的语境摘要。
class StoryDecisionContext {
  const StoryDecisionContext({
    required this.sceneIndex,
    required this.sceneTitle,
    required this.precedingDialogue,
  });

  final int sceneIndex;
  final String sceneTitle;

  /// 分支前最后一句台词摘要（已剥离富文本并截断至 ≤20 字）；无前置台词时为 null。
  final String? precedingDialogue;

  /// 供界面展示的完整语境标题：「所属幕名 · 台词摘要」。
  String get label => precedingDialogue == null
      ? '$sceneTitle · 开场分支'
      : '$sceneTitle · $precedingDialogue';
}

/// 为每处分支计算所属幕名与分支前最后一句台词摘要（≤20 字）。
Map<int, StoryDecisionContext> buildDecisionContexts({
  required EditorProject project,
  required CompiledProject compiled,
  required List<StoryDecisionPrompt> decisions,
  String doctorName = '博士',
}) {
  final result = <int, StoryDecisionContext>{};
  final commands = compiled.script.commands;

  for (final prompt in decisions) {
    final idx = prompt.commandIndex;
    var sceneIndex = 0;
    for (final entry in compiled.ranges.entries) {
      final (start, end) = entry.value;
      if (idx >= start && idx < end) {
        sceneIndex = entry.key.$1;
        break;
      }
    }
    final safeScene = project.scenes.isEmpty
        ? 0
        : sceneIndex.clamp(0, project.scenes.length - 1);
    final rawSceneTitle = project.scenes.isEmpty
        ? ''
        : project.scenes[safeScene].title.trim();
    final sceneTitle = rawSceneTitle.isEmpty
        ? '第 ${safeScene + 1} 幕'
        : rawSceneTitle;

    String? snippet;
    for (var i = idx - 1; i >= 0 && i < commands.length; i--) {
      final cmd = commands[i];
      if (cmd.tag == 'dialogue' || cmd.text.trim().isNotEmpty) {
        final replaced = StoryEngine.replaceNickname(cmd.text, doctorName);
        final cleaned = replaced
            .replaceAll(RegExp(r'<[^>]*>'), '')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        if (cleaned.isNotEmpty) {
          snippet = _truncateRunes(cleaned, 20);
          break;
        }
      }
    }

    result[idx] = StoryDecisionContext(
      sceneIndex: safeScene,
      sceneTitle: sceneTitle,
      precedingDialogue: snippet,
    );
  }
  return result;
}

String _truncateRunes(String text, int maxRunes) {
  final runes = text.runes.toList(growable: false);
  if (runes.length <= maxRunes) return text;
  if (maxRunes <= 1) return '…';
  return '${String.fromCharCodes(runes.take(maxRunes - 1))}…';
}

/// 构图预览的代表帧类型。
enum PreviewFrameKind {
  /// 首个含对白或立绘的代表帧。
  dialogueOrCharacter,

  /// 首个包含分支选项（decision）的代表帧。
  decision,
}

/// 构图预览框中可供切换的单个代表帧目标。
class VideoExportPreviewFrameTarget {
  const VideoExportPreviewFrameTarget({
    required this.kind,
    required this.label,
    required this.commandIndex,
  });

  final PreviewFrameKind kind;
  final String label;
  final int commandIndex;
}

/// 从编译后指令流中提取 1–2 个代表帧：首个含对白/立绘帧、首个分支选项帧。
List<VideoExportPreviewFrameTarget> extractRepresentativePreviewTargets(
  CompiledProject compiled, {
  required int start,
  required int end,
}) {
  final commands = compiled.script.commands;
  final safeStart = start.clamp(0, commands.length);
  final safeEnd = end.clamp(safeStart, commands.length);
  if (safeEnd <= safeStart) return const [];

  int? dialogueIdx;
  int? charIdx;
  int? decisionIdx;

  for (var i = safeStart; i < safeEnd; i++) {
    final cmd = commands[i];
    if (dialogueIdx == null &&
        cmd.tag == 'dialogue' &&
        cmd.text.trim().isNotEmpty) {
      dialogueIdx = i;
    }
    if (charIdx == null &&
        (cmd.tag == 'charslot' || cmd.tag == 'character') &&
        cmd.value('name').trim().isNotEmpty) {
      charIdx = i;
    }
    if (decisionIdx == null &&
        cmd.tag == 'decision' &&
        cmd.value('options').trim().isNotEmpty) {
      decisionIdx = i;
    }
    if (dialogueIdx != null && decisionIdx != null) break;
  }

  final targets = <VideoExportPreviewFrameTarget>[];
  final primaryIdx = dialogueIdx ?? charIdx ?? safeStart;
  targets.add(
    VideoExportPreviewFrameTarget(
      kind: PreviewFrameKind.dialogueOrCharacter,
      label: dialogueIdx != null
          ? '代表帧 · 对白'
          : (charIdx != null ? '代表帧 · 立绘' : '代表帧 · 开场'),
      commandIndex: primaryIdx,
    ),
  );
  if (decisionIdx != null && decisionIdx != primaryIdx) {
    targets.add(
      VideoExportPreviewFrameTarget(
        kind: PreviewFrameKind.decision,
        label: '代表帧 · 分支',
        commandIndex: decisionIdx,
      ),
    );
  }
  return targets;
}

/// 返回指定画幅的构图说明；仅竖屏（9:16）与卡片（3:4）需要氛围延伸说明。
String? resolveVideoExportCompositionHint(VideoCanvasLayout layout) {
  return switch (layout) {
    VideoCanvasLayout.landscape16x9 => null,
    VideoCanvasLayout.portrait9x16 ||
    VideoCanvasLayout.portrait3x4 => '采用 16:9 完整舞台居中 + 上下氛围延伸，不裁切立绘与台词',
  };
}

/// 根据编译后命令索引定位所属 `(sceneIndex, beatIndex, commandIndex)` 与可读文案。
({int sceneIndex, int beatIndex, int commandIndex, String label})
locateCompiledCommand(
  EditorProject project,
  CompiledProject compiled,
  int compiledIndex,
) {
  final loc = locateCommand(compiled, compiledIndex);
  final sceneIndex = loc?.sceneIndex ?? 0;
  final beatIndex = loc?.beatIndex ?? 0;
  final commandIndex = loc?.commandIndex ?? 0;
  final safeScene = project.scenes.isEmpty
      ? 0
      : sceneIndex.clamp(0, project.scenes.length - 1);
  final scene = project.scenes.isEmpty ? null : project.scenes[safeScene];
  final sceneName = scene == null || scene.title.trim().isEmpty
      ? '第 ${safeScene + 1} 幕'
      : scene.title.trim();
  final safeBeat = scene == null || scene.beats.isEmpty
      ? 0
      : beatIndex.clamp(0, scene.beats.length - 1);
  final beatName = scene == null || scene.beats.isEmpty
      ? '第 ${safeBeat + 1} 镜'
      : (scene.beats[safeBeat].title.trim().isEmpty
            ? '第 ${safeBeat + 1} 镜'
            : scene.beats[safeBeat].title.trim());
  return (
    sceneIndex: safeScene,
    beatIndex: safeBeat,
    commandIndex: commandIndex,
    label: '$sceneName / $beatName / 指令 ${commandIndex + 1}',
  );
}

/// 收集导出范围内所有会被离线渲染跳过的 `[Video]` 指令。
List<VideoExportPreflightVideoSkip> collectSkippedVideoInstructions({
  required EditorProject project,
  required CompiledProject compiled,
  required int start,
  required int end,
}) {
  final commands = compiled.script.commands;
  final safeStart = start.clamp(0, commands.length);
  final safeEnd = end.clamp(safeStart, commands.length);
  final skips = <VideoExportPreflightVideoSkip>[];
  for (var i = safeStart; i < safeEnd; i++) {
    final cmd = commands[i];
    if (cmd.tag != 'video') continue;
    final loc = locateCompiledCommand(project, compiled, i);
    final resKey = cmd.value('res').trim().isNotEmpty
        ? cmd.value('res').trim()
        : cmd.value('path').trim();
    skips.add(
      VideoExportPreflightVideoSkip(
        sceneIndex: loc.sceneIndex,
        beatIndex: loc.beatIndex,
        commandIndex: loc.commandIndex,
        line: cmd.line,
        locationLabel: loc.label,
        resourceKey: resKey.isEmpty ? '(未指定视频资源)' : resKey,
      ),
    );
  }
  return skips;
}

/// 构造当前已选分支路线的可读摘要列表（供预检面板展示）。
List<String> buildDecisionRouteSummary({
  required EditorProject project,
  required CompiledProject compiled,
  required VideoExportConfig config,
  required int start,
  required int end,
  String doctorName = '博士',
}) {
  final decisions = collectStoryDecisions(
    compiled.script,
    doctorName: doctorName,
  )
      .where((d) => d.commandIndex >= start && d.commandIndex < end)
      .toList(growable: false);
  if (decisions.isEmpty) return const [];
  final contexts = buildDecisionContexts(
    project: project,
    compiled: compiled,
    decisions: decisions,
    doctorName: doctorName,
  );
  final summary = <String>[];
  for (final prompt in decisions) {
    final selectedValue =
        config.choiceSelections[prompt.commandIndex] ??
        prompt.defaultChoiceValue;
    final chosen = prompt.choices.firstWhere(
      (c) => c.value == selectedValue,
      orElse: () => prompt.choices.first,
    );
    final ctx = contexts[prompt.commandIndex];
    final prefix = ctx?.label ?? '第 ${prompt.line} 行分支';
    summary.add('$prefix → 选择「${chosen.label}」');
  }
  return summary;
}

/// 按画布比例、分辨率与帧率 `(layout, width, height, fps)` 对多预设目标分组。
///
/// 同组目标可共享一次离屏帧渲染，只需把同一份 RGBA 帧字节扇出写入各自编码器。
List<List<VideoExportPresetTarget>> groupPresetTargetsByLayout(
  List<VideoExportPresetTarget> targets,
) {
  final groups =
      <(VideoCanvasLayout, int, int, int), List<VideoExportPresetTarget>>{};
  for (final target in targets) {
    final key = (
      target.config.layout,
      target.config.width,
      target.config.height,
      target.config.fps,
    );
    groups.putIfAbsent(key, () => []).add(target);
  }
  return groups.values.toList(growable: false);
}

/// 根据导出范围计算编译后指令流的 `[start, end)` 区间，以及竖屏顶部展示的副标题。
({int start, int end, String subtitle}) resolveExportRange(
  EditorProject project,
  CompiledProject compiled,
  VideoExportScope scope, {
  required int sceneIndex,
  required int beatIndex,
}) {
  final total = compiled.script.commands.length;
  if (total == 0 || project.scenes.isEmpty) {
    return (start: 0, end: 0, subtitle: '');
  }
  final safeScene = sceneIndex.clamp(0, project.scenes.length - 1);
  final scene = project.scenes[safeScene];
  switch (scope) {
    case VideoExportScope.full:
      return (start: 0, end: total, subtitle: '');
    case VideoExportScope.currentScene:
      if (scene.beats.isEmpty) {
        return (start: 0, end: 0, subtitle: scene.title);
      }
      final first = compiled.ranges[(safeScene, 0)] ?? (0, 0);
      final last =
          compiled.ranges[(safeScene, scene.beats.length - 1)] ?? first;
      return (start: first.$1, end: last.$2, subtitle: scene.title);
    case VideoExportScope.currentBeat:
      if (scene.beats.isEmpty) {
        return (start: 0, end: 0, subtitle: scene.title);
      }
      final safeBeat = beatIndex.clamp(0, scene.beats.length - 1);
      final range = compiled.ranges[(safeScene, safeBeat)] ?? (0, 0);
      final beat = scene.beats[safeBeat];
      final label = beat.title.trim().isEmpty
          ? scene.title
          : '${scene.title} · ${beat.title}';
      return (start: range.$1, end: range.$2, subtitle: label);
  }
}

/// 构造 FFmpeg 编码与封装参数（视频原始 RGBA 管道 + 可选混音 WAV 输入）。
///
/// 强制输出 `yuv420p` 与 `bt709` 色彩元数据，确保 B 站、小红书、iOS/Android 相册
/// 与 Windows/macOS 原生播放器不出现黑屏或暗部发灰。
List<String> buildFfmpegEncodeArgs({
  required VideoExportConfig config,
  required String videoEncoder,
  required String outputPath,
  String? audioWavPath,
}) {
  final args = <String>[
    '-y',
    '-hide_banner',
    '-loglevel',
    'error',
    '-f',
    'rawvideo',
    '-pix_fmt',
    'rgba',
    '-video_size',
    '${config.width}x${config.height}',
    '-framerate',
    '${config.fps}',
    '-i',
    'pipe:0',
  ];

  final hasAudio = audioWavPath != null && audioWavPath.isNotEmpty;
  if (hasAudio) {
    args.addAll(['-i', audioWavPath]);
  }

  args.addAll(['-map', '0:v:0']);
  if (hasAudio) {
    args.addAll(['-map', '1:a:0']);
  }

  if (config.format == VideoExportFormat.webm) {
    args.addAll(['-c:v', videoEncoder]);
    if (videoEncoder == 'libvpx-vp9') {
      args.addAll([
        '-crf',
        '${config.crf}',
        '-b:v',
        '0',
        '-deadline',
        'good',
        '-cpu-used',
        '2',
        '-row-mt',
        '1',
      ]);
    } else {
      args.addAll(['-crf', '${config.crf}', '-b:v', '4M']);
    }
    args.addAll(['-pix_fmt', 'yuv420p']);
  } else {
    args.addAll(['-c:v', videoEncoder]);
    switch (videoEncoder) {
      case 'h264_nvenc':
        args.addAll([
          '-preset',
          'p5',
          '-rc',
          'vbr',
          '-cq',
          '${config.crf}',
          '-b:v',
          '0',
        ]);
      case 'h264_videotoolbox':
        // VideoToolbox 的 q:v 为 1-100（越大质量越高），将 CRF 16..30 映射到约 72..48。
        final qv = (96 - config.crf * 1.4).round().clamp(40, 85);
        args.addAll(['-q:v', '$qv']);
      case 'h264_qsv':
        args.addAll(['-global_quality', '${config.crf}']);
      case 'h264_amf':
        args.addAll([
          '-rc',
          'cqp',
          '-qp_i',
          '${config.crf}',
          '-qp_p',
          '${config.crf}',
        ]);
      case 'h264_vaapi':
        args.addAll(['-qp', '${config.crf}']);
      default:
        args.addAll([
          '-preset',
          'medium',
          '-crf',
          '${config.crf}',
          '-profile:v',
          'high',
        ]);
    }
    args.addAll([
      '-pix_fmt',
      'yuv420p',
      '-colorspace',
      'bt709',
      '-color_primaries',
      'bt709',
      '-color_trc',
      'bt709',
      '-movflags',
      '+faststart',
    ]);
  }

  if (hasAudio) {
    if (config.normalizeLoudness) {
      args.addAll(['-af', 'loudnorm=I=-14:TP=-1.5:LRA=11']);
    }
    if (config.format == VideoExportFormat.webm) {
      args.addAll([
        '-c:a',
        'libopus',
        '-b:a',
        '160k',
        '-ar',
        '48000',
        '-ac',
        '2',
      ]);
    } else {
      args.addAll(['-c:a', 'aac', '-b:a', '192k', '-ar', '48000', '-ac', '2']);
    }
  }

  args.add(outputPath);
  return args;
}

/// 驱动 [StoryEngine] 按固定帧率确定性步进的共享控制器。
///
/// 预演阶段（收集音轨与总帧数）与渲染阶段（逐帧输出 RGBA）共用本控制器，
/// 保证分支停留、选项高亮与结束时机两遍完全一致。
class ExportFrameDriver {
  ExportFrameDriver({
    required this.engine,
    required this.config,
    required this.startCommandIndex,
  }) : _tailFrames = math.max(0, (config.tailHoldSeconds * config.fps).round());

  final StoryEngine engine;
  final VideoExportConfig config;
  final int startCommandIndex;
  final int _tailFrames;

  int _frameIndex = 0;
  int _finishedAtFrame = -1;
  int _choiceAppearedAtFrame = -1;
  String? _pendingChoiceValue;
  bool _truncated = false;

  int get frameIndex => _frameIndex;
  bool get truncatedByLimit => _truncated;

  /// 当前帧需要高亮的选项值；无分支或尚未进入后半段确认期时为 null。
  String? get highlightedChoiceValue {
    if (_choiceAppearedAtFrame < 0 ||
        _pendingChoiceValue == null ||
        engine.state.choices.isEmpty) {
      return null;
    }
    final holdFrames = math.max(
      1,
      (config.choiceHoldSeconds * config.fps).round(),
    );
    final elapsedFrames = _frameIndex - _choiceAppearedAtFrame;
    // 停留后半段高亮即将选中的选项，模拟玩家点击反馈。
    return elapsedFrames >= (holdFrames * 0.55).floor()
        ? _pendingChoiceValue
        : null;
  }

  /// 当前帧尾部黑幕淡出透明度（0 表示正文演出，>0 表示收尾淡出）。
  double get fadeOutAlpha {
    if (_finishedAtFrame < 0 || _tailFrames <= 0) return 0;
    final tailElapsed = _frameIndex - _finishedAtFrame;
    if (tailElapsed <= 0) return 0;
    return (tailElapsed / _tailFrames).clamp(0.0, 1.0);
  }

  /// 初始化起点：从头启动或重建到指定命令索引后进入自动演出。
  ///
  /// 注意：在 `manualClock` 模式下绝不可 `await engine.start()` 或 `await engine.advance()`，
  /// 否则脚本开场若含 `[Delay]`、`[Blocker(block=true)]` 等阻塞动画会因无人推进虚拟时钟而永久死锁。
  Future<void> initialize() async {
    engine.setAutoMode('button_auto');
    if (startCommandIndex > 0) {
      final ok = await engine.rebuildBefore(
        startCommandIndex,
        resumeAudio: true,
        revealText: true,
        // 与配置中的分支选择保持一致，避免预览/预检/成片走出不同路线。
        choiceOverrides: config.choiceSelections,
      );
      if (!ok) {
        throw const FormatException('无法定位到所选导出起点，请检查当前分镜是否位于不可达分支');
      }
      engine.setAutoMode('button_auto');
      unawaited(engine.advance());
    } else {
      unawaited(engine.start());
    }
    await engine.drainMicrotasks();
    await _resolveImmediateChoiceIfNeeded();
  }

  /// 推进到第 [_frameIndex] 帧对应的虚拟时刻；返回是否仍需输出当前帧。
  Future<bool> stepNextFrame() async {
    final maxFrames = math.max(
      1,
      (config.maxDurationSeconds * config.fps).round(),
    );
    if (_frameIndex >= maxFrames) {
      _truncated = true;
      return false;
    }

    if (_finishedAtFrame >= 0) {
      if (_frameIndex - _finishedAtFrame >= _tailFrames) {
        return false;
      }
      final targetUs = (_frameIndex * 1000000 / config.fps).round();
      await engine.stepFrame(Duration(microseconds: targetUs));
      _frameIndex++;
      return true;
    }

    final targetUs = (_frameIndex * 1000000 / config.fps).round();
    await engine.stepFrame(Duration(microseconds: targetUs));
    await _handleChoicesAtCurrentFrame();

    // 若脚本末句对白后接 Delay/Blocker 等无清对白指令，执行完后 cursor 已到末尾但
    // dialogueVisible 仍为 true 且 _waitingInput 为 false，自动模式不会再点最后一下；
    // 这里主动补一次收尾 advance() 触发标准结束清理，防止一直空转到时长上限。
    if (!engine.finished &&
        !engine.running &&
        !engine.waitingInput &&
        engine.state.choices.isEmpty &&
        engine.cursor >= engine.script.commands.length) {
      unawaited(engine.advance());
      await engine.drainMicrotasks();
    }

    if (engine.finished && _finishedAtFrame < 0) {
      _finishedAtFrame = _frameIndex;
    }

    _frameIndex++;
    return true;
  }

  Future<void> _resolveImmediateChoiceIfNeeded() async {
    if (config.showChoicesUi) {
      _detectChoiceArrival();
      return;
    }
    var guard = 0;
    while (engine.state.choices.isNotEmpty && guard++ < 64) {
      final value = _selectChoiceValue(engine.state.choices);
      unawaited(engine.choose(value));
      await engine.drainMicrotasks();
    }
  }

  Future<void> _handleChoicesAtCurrentFrame() async {
    if (engine.state.choices.isEmpty) {
      _choiceAppearedAtFrame = -1;
      _pendingChoiceValue = null;
      return;
    }
    if (!config.showChoicesUi) {
      await _resolveImmediateChoiceIfNeeded();
      return;
    }
    _detectChoiceArrival();
    final holdFrames = math.max(
      1,
      (config.choiceHoldSeconds * config.fps).round(),
    );
    if (_frameIndex - _choiceAppearedAtFrame >= holdFrames) {
      final value =
          _pendingChoiceValue ?? _selectChoiceValue(engine.state.choices);
      _choiceAppearedAtFrame = -1;
      _pendingChoiceValue = null;
      unawaited(engine.choose(value));
      await engine.drainMicrotasks();
      // 选完后可能立即遇到下一个连续分支。
      _detectChoiceArrival();
    }
  }

  void _detectChoiceArrival() {
    if (engine.state.choices.isEmpty) return;
    if (_choiceAppearedAtFrame < 0) {
      _choiceAppearedAtFrame = _frameIndex;
      _pendingChoiceValue = _selectChoiceValue(engine.state.choices);
    }
  }

  String _selectChoiceValue(List<Choice> choices) {
    final decisionIndex = engine.cursor - 1;
    final configured = config.choiceSelections[decisionIndex];
    if (configured != null && configured.isNotEmpty) {
      for (final choice in choices) {
        if (!choice.disabled && choice.value == configured) {
          return choice.value;
        }
      }
    }
    for (final choice in choices) {
      if (!choice.disabled) return choice.value;
    }
    return choices.first.value;
  }
}

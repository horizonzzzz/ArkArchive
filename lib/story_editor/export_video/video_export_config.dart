import 'dart:math' as math;

import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/ui/stage_frame_painter.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier;

/// 导出视频容器与编码格式。
enum VideoExportFormat {
  /// H.264 + AAC，兼容 B 站、小红书、抖音与剪辑软件。
  mp4,

  /// VP9 + Opus，适合网页嵌入与轻量分享。
  webm,
}

/// 导出覆盖的作品范围。
enum VideoExportScope {
  /// 整部作品所有幕。
  full,

  /// 仅当前选中的幕。
  currentScene,

  /// 仅当前选中的单个分镜。
  currentBeat,
}

/// 面向二创发布平台的一键预设。
enum VideoExportPreset {
  bilibili1080p,
  bilibili2k,
  xiaohongshuPortrait9x16,
  xiaohongshuCard3x4,
  compact720pMp4,
  webm720p,
}

/// 预设元数据，供界面展示与一键套用参数。
class VideoExportPresetSpec {
  const VideoExportPresetSpec({
    required this.preset,
    required this.title,
    required this.subtitle,
    required this.format,
    required this.layout,
    required this.width,
    required this.height,
    required this.fps,
    required this.crf,
  });

  final VideoExportPreset preset;
  final String title;
  final String subtitle;
  final VideoExportFormat format;
  final VideoCanvasLayout layout;
  final int width;
  final int height;
  final int fps;
  final int crf;

  static const all = <VideoExportPresetSpec>[
    VideoExportPresetSpec(
      preset: VideoExportPreset.bilibili1080p,
      title: 'B 站高清 1080p',
      subtitle: '1920×1080 · 16:9 · MP4（H.264 + AAC）',
      format: VideoExportFormat.mp4,
      layout: VideoCanvasLayout.landscape16x9,
      width: 1920,
      height: 1080,
      fps: 30,
      crf: 18,
    ),
    VideoExportPresetSpec(
      preset: VideoExportPreset.bilibili2k,
      title: 'B 站超清 2K',
      subtitle: '2560×1440 · 16:9 · 2× 原生锐度，抗平台二压',
      format: VideoExportFormat.mp4,
      layout: VideoCanvasLayout.landscape16x9,
      width: 2560,
      height: 1440,
      fps: 30,
      crf: 18,
    ),
    VideoExportPresetSpec(
      preset: VideoExportPreset.xiaohongshuPortrait9x16,
      title: '小红书 / 抖音竖屏',
      subtitle: '1080×1920 · 9:16 · 氛围延伸 + 底部安全区',
      format: VideoExportFormat.mp4,
      layout: VideoCanvasLayout.portrait9x16,
      width: 1080,
      height: 1920,
      fps: 30,
      crf: 19,
    ),
    VideoExportPresetSpec(
      preset: VideoExportPreset.xiaohongshuCard3x4,
      title: '小红书 3:4 视频',
      subtitle: '1080×1440 · 3:4 · 信息流大屏展示',
      format: VideoExportFormat.mp4,
      layout: VideoCanvasLayout.portrait3x4,
      width: 1080,
      height: 1440,
      fps: 30,
      crf: 19,
    ),
    VideoExportPresetSpec(
      preset: VideoExportPreset.compact720pMp4,
      title: '轻量 MP4 720p',
      subtitle: '1280×720 · 16:9 · 导出快体积小，适合手机直发',
      format: VideoExportFormat.mp4,
      layout: VideoCanvasLayout.landscape16x9,
      width: 1280,
      height: 720,
      fps: 30,
      crf: 20,
    ),
    VideoExportPresetSpec(
      preset: VideoExportPreset.webm720p,
      title: '轻量 WebM 分享',
      subtitle: '1280×720 · 16:9 · WebM（VP9 + Opus）',
      format: VideoExportFormat.webm,
      layout: VideoCanvasLayout.landscape16x9,
      width: 1280,
      height: 720,
      fps: 30,
      crf: 28,
    ),
  ];

  /// Android 端精选预设（聚焦兼容度最高的 MP4 档位，避免手机低内存 OOM）。
  static List<VideoExportPresetSpec> availableFor({required bool isAndroid}) {
    if (!isAndroid) return all;
    return all
        .where(
          (spec) =>
              spec.format == VideoExportFormat.mp4 &&
              spec.preset != VideoExportPreset.bilibili2k,
        )
        .toList(growable: false);
  }

  static VideoExportPresetSpec of(VideoExportPreset preset) =>
      all.firstWhere((spec) => spec.preset == preset);

  /// 批量导出自动命名时使用的简短英文标识。
  String get shortFileTag => switch (preset) {
    VideoExportPreset.bilibili1080p => 'bilibili-1080p',
    VideoExportPreset.bilibili2k => 'bilibili-2k',
    VideoExportPreset.xiaohongshuPortrait9x16 => 'xhs-9x16',
    VideoExportPreset.xiaohongshuCard3x4 => 'xhs-3x4',
    VideoExportPreset.compact720pMp4 => '720p-mp4',
    VideoExportPreset.webm720p => '720p-webm',
  };

  /// 竖屏与卡片预设的构图策略说明；横屏 16:9 无需额外延伸说明。
  String? get layoutCompositionNote =>
      layout == VideoCanvasLayout.landscape16x9
      ? null
      : '采用 16:9 完整舞台居中 + 上下氛围延伸，不裁切立绘与台词';
}

/// 批量导出时为单个预设目标生成带时间戳后缀的输出文件名（防覆盖）。
String formatPresetBatchFileName(
  String sanitizedTitle,
  VideoExportPresetSpec spec,
  DateTime timestamp, {
  VideoExportFormat? format,
}) {
  String two(int n) => n.toString().padLeft(2, '0');
  final stamp =
      '${timestamp.year}${two(timestamp.month)}${two(timestamp.day)}-'
      '${two(timestamp.hour)}${two(timestamp.minute)}';
  final ext = (format ?? spec.format) == VideoExportFormat.mp4
      ? 'mp4'
      : 'webm';
  return '${sanitizedTitle}_${spec.shortFileTag}_$stamp.$ext';
}

/// 粗略估算单个配置导出成片的字节大小（含音频）。
int estimateVideoExportBytes(
  VideoExportConfig config,
  double durationSeconds,
) {
  final safeDuration = durationSeconds.clamp(0.0, 86400.0);
  if (safeDuration <= 0) return 0;
  final pixelsPerSec = config.width * config.height * config.fps;
  // 按 1080p@30fps CRF18 约 3.2 Mbps（剧情画面静止帧多）做经验估算，并随 CRF 指数缩放。
  final baseVideoBps =
      (pixelsPerSec / (1920 * 1080 * 30)) * 3_200_000;
  final refCrf = config.format == VideoExportFormat.webm ? 28 : 18;
  final crfFactor = math.pow(2.0, (refCrf - config.crf) / 6.0);
  final videoBps = (baseVideoBps * crfFactor).clamp(250_000.0, 32_000_000.0);
  final audioBps = config.includeAudio
      ? (config.format == VideoExportFormat.webm ? 160_000.0 : 192_000.0)
      : 0.0;
  return ((videoBps + audioBps) / 8.0 * safeDuration).round();
}

/// 粗略估算渲染与编码参考耗时（秒）；按画布组数与分辨率/帧率给出区间中值。
double estimateVideoExportRenderSeconds(
  List<VideoExportConfig> configs,
  int totalFrames,
) {
  if (configs.isEmpty || totalFrames <= 0) return 0;
  // 相同 (layout, width, height) 共享离屏像素渲染开销。
  final groupCosts = <(VideoCanvasLayout, int, int), double>{};
  for (final cfg in configs) {
    final key = (cfg.layout, cfg.width, cfg.height);
    final pixelScale = (cfg.width * cfg.height) / (1920 * 1080);
    final layoutOverhead =
        cfg.layout == VideoCanvasLayout.landscape16x9 ? 1.0 : 1.35;
    final perFrameMs = (28.0 * pixelScale * layoutOverhead).clamp(12.0, 120.0);
    final codecMultiplier = cfg.format == VideoExportFormat.webm ? 1.6 : 1.0;
    final existing = groupCosts[key] ?? 0.0;
    final candidate = perFrameMs * codecMultiplier;
    groupCosts[key] = existing == 0.0 ? candidate : existing + candidate * 0.25;
  }
  final totalPerFrameMs = groupCosts.values.fold<double>(
    0.0,
    (sum, v) => sum + v,
  );
  // 剧情视频存在大量静止帧复用，按 45% 有效渲染帧折算。
  final effectiveFrames = totalFrames * 0.45;
  return (effectiveFrames * totalPerFrameMs / 1000.0).clamp(1.0, 86400.0);
}

/// 视频导出节奏快速档位（打字机速度与句末阅读停顿）。
enum VideoExportPacing {
  relaxed(label: '舒缓', typingMs: 60, autoWaitSeconds: 2.5),
  standard(label: '标准', typingMs: 40, autoWaitSeconds: 1.8),
  compact(label: '紧凑', typingMs: 25, autoWaitSeconds: 1.2);

  const VideoExportPacing({
    required this.label,
    required this.typingMs,
    required this.autoWaitSeconds,
  });

  final String label;
  final double typingMs;
  final double autoWaitSeconds;

  String get detailLabel =>
      '$label（${typingMs.round()}ms / ${autoWaitSeconds.toStringAsFixed(1)}s）';

  /// 若当前参数与某预设档位近似匹配，返回对应档位；否则返回 null 表示自定义。
  static VideoExportPacing? match(double typingMs, double autoWaitSeconds) {
    for (final pacing in values) {
      if ((typingMs - pacing.typingMs).abs() < 0.5 &&
          (autoWaitSeconds - pacing.autoWaitSeconds).abs() < 0.05) {
        return pacing;
      }
    }
    return null;
  }
}

/// 返回指定封装格式对应的合理 CRF 区间与推荐默认值。
({int min, int max, int recommended}) crfBoundsForFormat(
  VideoExportFormat format,
) {
  return format == VideoExportFormat.webm
      ? (min: 20, max: 38, recommended: 28)
      : (min: 14, max: 28, recommended: 18);
}

/// 切换封装格式时计算目标 CRF：仅当当前值明显越出目标编码器合理区间时才调整为推荐值。
({int crf, bool adjusted}) resolveCrfForFormat(
  int currentCrf,
  VideoExportFormat targetFormat,
) {
  final bounds = crfBoundsForFormat(targetFormat);
  if (currentCrf < bounds.min || currentCrf > bounds.max) {
    return (crf: bounds.recommended, adjusted: true);
  }
  return (crf: currentCrf, adjusted: false);
}

/// 完整的视频导出配置。
class VideoExportConfig {
  const VideoExportConfig({
    this.preset = VideoExportPreset.bilibili1080p,
    this.scope = VideoExportScope.full,
    this.format = VideoExportFormat.mp4,
    this.layout = VideoCanvasLayout.landscape16x9,
    this.width = 1920,
    this.height = 1080,
    this.fps = 30,
    this.crf = 18,
    this.includeAudio = true,
    this.masterVolume = 0.8,
    this.bgmVolume = 0.75,
    this.sfxVolume = 0.85,
    this.normalizeLoudness = true,
    this.preferHardwareEncoder = false,
    this.showChoicesUi = true,
    this.choiceHoldSeconds = 1.6,
    this.tailHoldSeconds = 0.8,
    this.typingMs = 40,
    this.autoWaitSeconds = 1.8,
    this.showFanmadeNotice = false,
    this.choiceSelections = const {},
    this.maxDurationSeconds = 1800,
    this.randomSeed = 2026,
  });

  final VideoExportPreset preset;
  final VideoExportScope scope;
  final VideoExportFormat format;
  final VideoCanvasLayout layout;
  final int width;
  final int height;
  final int fps;

  /// 视频质量参数：MP4(x264) 推荐 16–23，WebM(VP9) 推荐 24–34，越小画质越高。
  final int crf;
  final bool includeAudio;

  /// 独立导出混音音量（0.0–1.0），初值继承自播放设置，修改不影响全局偏好。
  final double masterVolume;
  final double bgmVolume;
  final double sfxVolume;

  /// 是否在封装前对混音轨应用响度归一化（-14 LUFS），贴合 B 站与小红书播放标准。
  final bool normalizeLoudness;
  final bool preferHardwareEncoder;

  /// 遇到分支指令时是否先在画面停留展示选项再高亮选中；关闭时直接进入选定分支。
  final bool showChoicesUi;
  final double choiceHoldSeconds;

  /// 剧情结束后的收尾黑幕淡出缓冲秒数。
  final double tailHoldSeconds;
  final double typingMs;
  final double autoWaitSeconds;
  final bool showFanmadeNotice;

  /// 各分支决策点选中的选项值（键为脚本命令索引）。
  final Map<int, String> choiceSelections;

  /// 虚拟导出时长上限（秒），防止自定义脚本回跳造成无限渲染。
  final double maxDurationSeconds;
  final int randomSeed;

  String get fileExtension => format == VideoExportFormat.mp4 ? 'mp4' : 'webm';

  factory VideoExportConfig.fromPreset(
    VideoExportPreset preset, {
    VideoExportScope scope = VideoExportScope.full,
    double masterVolume = 0.8,
    double bgmVolume = 0.75,
    double sfxVolume = 0.85,
    double typingMs = 40,
    double autoWaitSeconds = 1.8,
    Map<int, String> choiceSelections = const {},
  }) {
    final spec = VideoExportPresetSpec.of(preset);
    return VideoExportConfig(
      preset: preset,
      scope: scope,
      format: spec.format,
      layout: spec.layout,
      width: spec.width,
      height: spec.height,
      fps: spec.fps,
      crf: spec.crf,
      masterVolume: masterVolume,
      bgmVolume: bgmVolume,
      sfxVolume: sfxVolume,
      typingMs: typingMs,
      autoWaitSeconds: autoWaitSeconds,
      choiceSelections: choiceSelections,
    );
  }

  VideoExportConfig copyWith({
    VideoExportPreset? preset,
    VideoExportScope? scope,
    VideoExportFormat? format,
    VideoCanvasLayout? layout,
    int? width,
    int? height,
    int? fps,
    int? crf,
    bool? includeAudio,
    double? masterVolume,
    double? bgmVolume,
    double? sfxVolume,
    bool? normalizeLoudness,
    bool? preferHardwareEncoder,
    bool? showChoicesUi,
    double? choiceHoldSeconds,
    double? tailHoldSeconds,
    double? typingMs,
    double? autoWaitSeconds,
    bool? showFanmadeNotice,
    Map<int, String>? choiceSelections,
    double? maxDurationSeconds,
    int? randomSeed,
  }) => VideoExportConfig(
    preset: preset ?? this.preset,
    scope: scope ?? this.scope,
    format: format ?? this.format,
    layout: layout ?? this.layout,
    width: width ?? this.width,
    height: height ?? this.height,
    fps: fps ?? this.fps,
    crf: crf ?? this.crf,
    includeAudio: includeAudio ?? this.includeAudio,
    masterVolume: masterVolume ?? this.masterVolume,
    bgmVolume: bgmVolume ?? this.bgmVolume,
    sfxVolume: sfxVolume ?? this.sfxVolume,
    normalizeLoudness: normalizeLoudness ?? this.normalizeLoudness,
    preferHardwareEncoder: preferHardwareEncoder ?? this.preferHardwareEncoder,
    showChoicesUi: showChoicesUi ?? this.showChoicesUi,
    choiceHoldSeconds: choiceHoldSeconds ?? this.choiceHoldSeconds,
    tailHoldSeconds: tailHoldSeconds ?? this.tailHoldSeconds,
    typingMs: typingMs ?? this.typingMs,
    autoWaitSeconds: autoWaitSeconds ?? this.autoWaitSeconds,
    showFanmadeNotice: showFanmadeNotice ?? this.showFanmadeNotice,
    choiceSelections: choiceSelections ?? this.choiceSelections,
    maxDurationSeconds: maxDurationSeconds ?? this.maxDurationSeconds,
    randomSeed: randomSeed ?? this.randomSeed,
  );
}

/// 视频导出执行阶段。
enum VideoExportPhase {
  preparing,
  simulating,
  mixingAudio,
  renderingFrames,
  finalizing,
  completed,
  cancelled,
}

/// 导出实时进度快照。
class VideoExportProgress {
  const VideoExportProgress({
    required this.phase,
    required this.label,
    this.detail = '',
    this.stepIndex = 1,
    this.totalSteps = 4,
    this.fraction,
    this.renderedFrames = 0,
    this.totalFrames = 0,
    this.staticFramesReused = 0,
    this.encodingFps = 0,
    this.estimatedRemaining,
    this.activePresetTitle = '',
    this.presetIndex = 1,
    this.totalPresets = 1,
  });

  final VideoExportPhase phase;
  final String label;
  final String detail;
  final int stepIndex;
  final int totalSteps;
  final double? fraction;
  final int renderedFrames;
  final int totalFrames;
  final int staticFramesReused;
  final double encodingFps;
  final Duration? estimatedRemaining;

  /// 多预设批量导出时当前正在编码的预设名称与序号（1-based）。
  final String activePresetTitle;
  final int presetIndex;
  final int totalPresets;
}

/// 导出完成后的产出摘要。
class VideoExportResult {
  const VideoExportResult({
    required this.outputPath,
    required this.durationSeconds,
    required this.totalFrames,
    required this.staticFramesReused,
    required this.fileBytes,
    required this.encoderUsed,
    this.warnings = const [],
    this.preset,
    this.presetTitle = '',
  });

  final String outputPath;
  final double durationSeconds;
  final int totalFrames;
  final int staticFramesReused;
  final int fileBytes;
  final String encoderUsed;
  final List<String> warnings;
  final VideoExportPreset? preset;
  final String presetTitle;
}

/// 单个多预设导出目标。
class VideoExportPresetTarget {
  const VideoExportPresetTarget({
    required this.preset,
    required this.config,
    required this.outputPath,
  });

  final VideoExportPreset preset;
  final VideoExportConfig config;
  final String outputPath;
}

/// 多预设批量导出完成摘要。
class VideoExportBatchResult {
  const VideoExportBatchResult({
    required this.outputDirectory,
    required this.items,
    this.warnings = const [],
  });

  final String outputDirectory;
  final List<VideoExportResult> items;
  final List<String> warnings;

  int get totalBytes => items.fold<int>(0, (sum, item) => sum + item.fileBytes);

  VideoExportResult? get primaryResult => items.isEmpty ? null : items.first;
}

/// 预检中发现的将被跳过的 `[Video]` 内嵌视频指令。
class VideoExportPreflightVideoSkip {
  const VideoExportPreflightVideoSkip({
    required this.sceneIndex,
    required this.beatIndex,
    required this.commandIndex,
    required this.line,
    required this.locationLabel,
    required this.resourceKey,
  });

  final int sceneIndex;
  final int beatIndex;
  final int commandIndex;
  final int line;
  final String locationLabel;
  final String resourceKey;
}

/// 预检中发现的未缓存或缺失素材条目。
class VideoExportPreflightMissingAsset {
  const VideoExportPreflightMissingAsset({
    required this.kind,
    required this.resourceKey,
    required this.reason,
    required this.sceneIndex,
    required this.beatIndex,
    required this.commandIndex,
    required this.locationLabel,
  });

  final String kind;
  final String resourceKey;
  final String reason;
  final int sceneIndex;
  final int beatIndex;
  final int commandIndex;
  final String locationLabel;

  bool get locatable => sceneIndex >= 0 && beatIndex >= 0;
}

/// 导出前置预检（Preflight Simulation）结果报告。
class VideoExportPreflightReport {
  const VideoExportPreflightReport({
    required this.durationSeconds,
    required this.totalFrames,
    required this.estimatedBytes,
    required this.estimatedBytesByPreset,
    required this.estimatedRenderSeconds,
    required this.truncatedByLimit,
    required this.maxDurationSeconds,
    this.skippedVideos = const [],
    this.missingAssets = const [],
    this.decisionSummary = const [],
    this.warnings = const [],
  });

  final double durationSeconds;
  final int totalFrames;
  final int estimatedBytes;
  final Map<VideoExportPreset, int> estimatedBytesByPreset;
  final double estimatedRenderSeconds;
  final bool truncatedByLimit;
  final double maxDurationSeconds;
  final List<VideoExportPreflightVideoSkip> skippedVideos;
  final List<VideoExportPreflightMissingAsset> missingAssets;
  final List<String> decisionSummary;
  final List<String> warnings;

  bool get hasMissingAssets => missingAssets.isNotEmpty;

  bool get hasRisks =>
      skippedVideos.isNotEmpty ||
      missingAssets.isNotEmpty ||
      truncatedByLimit ||
      warnings.isNotEmpty;

  /// 返回首个可定位的问题坐标，供「去定位修复」直接跳转。
  ({int sceneIndex, int beatIndex, int commandIndex})? get firstLocatableIssue {
    for (final asset in missingAssets) {
      if (asset.locatable) {
        return (
          sceneIndex: asset.sceneIndex,
          beatIndex: asset.beatIndex,
          commandIndex: asset.commandIndex,
        );
      }
    }
    if (skippedVideos.isNotEmpty) {
      final v = skippedVideos.first;
      return (
        sceneIndex: v.sceneIndex,
        beatIndex: v.beatIndex,
        commandIndex: v.commandIndex,
      );
    }
    return null;
  }
}

/// 后台化视频导出任务控制器（在弹窗最小化到编辑器底部悬浮条后继续持有进度与结果）。
class VideoExportBackgroundController extends ChangeNotifier {
  VideoExportBackgroundController({
    required this.projectTitle,
    required this.selectedPresets,
    required this.baseConfig,
    required this.outputTarget,
    required this.isBatch,
    this.projectId = '',
    this.projectSnapshot,
    this.sceneIndex = -1,
    this.beatIndex = -1,
    this.onCompleted,
    this.onFailed,
  });

  final String projectTitle;
  final List<VideoExportPreset> selectedPresets;
  final VideoExportConfig baseConfig;
  final String outputTarget;
  final bool isBatch;

  /// 启动导出时固化的任务上下文快照。召回弹窗与「原地重试」只认这份快照，
  /// 避免最小化后切换到别的作品或分镜时导出错内容、写进旧路径。
  final String projectId;
  final EditorProject? projectSnapshot;
  final int sceneIndex;
  final int beatIndex;

  /// 当前打开的内容是否仍是本任务启动时的那一份。
  bool matchesContext({
    required String projectId,
    required int sceneIndex,
    required int beatIndex,
  }) {
    if (this.projectId != projectId) return false;
    if (this.sceneIndex < 0 || this.beatIndex < 0) return true;
    return this.sceneIndex == sceneIndex && this.beatIndex == beatIndex;
  }
  final void Function(VideoExportBackgroundController controller)? onCompleted;
  final void Function(VideoExportBackgroundController controller)? onFailed;

  final VideoExportCancelToken cancelToken = VideoExportCancelToken();

  bool _exporting = true;
  bool _minimized = false;
  bool _cancelling = false;
  bool _cancelled = false;
  VideoExportProgress? _progress;
  VideoExportResult? _result;
  VideoExportBatchResult? _batchResult;
  String? _error;

  bool get exporting => _exporting;
  bool get minimized => _minimized;
  bool get cancelling => _cancelling;
  bool get cancelled => _cancelled;
  VideoExportProgress? get progress => _progress;
  VideoExportResult? get result => _result;
  VideoExportBatchResult? get batchResult => _batchResult;
  String? get error => _error;
  bool get hasFinished => !_exporting;
  bool get succeeded => !_exporting && !_cancelled && _error == null;

  void updateProgress(VideoExportProgress progress) {
    _progress = progress;
    notifyListeners();
  }

  void minimize() {
    if (_minimized) return;
    _minimized = true;
    notifyListeners();
  }

  void restore() {
    if (!_minimized) return;
    _minimized = false;
    notifyListeners();
  }

  void requestCancel() {
    if (!_exporting || _cancelling) return;
    _cancelling = true;
    cancelToken.cancel();
    notifyListeners();
  }

  void completeSingle(VideoExportResult result) {
    _exporting = false;
    _cancelling = false;
    _cancelled = false;
    _result = result;
    _progress = VideoExportProgress(
      phase: VideoExportPhase.completed,
      label: '视频导出完成',
      detail: '共导出 ${result.totalFrames} 帧',
      fraction: 1.0,
      renderedFrames: result.totalFrames,
      totalFrames: result.totalFrames,
      staticFramesReused: result.staticFramesReused,
      presetIndex: 1,
      totalPresets: 1,
      activePresetTitle: result.presetTitle,
    );
    notifyListeners();
    onCompleted?.call(this);
  }

  void completeBatch(VideoExportBatchResult result) {
    _exporting = false;
    _cancelling = false;
    _cancelled = false;
    _batchResult = result;
    _result = result.primaryResult;
    _progress = VideoExportProgress(
      phase: VideoExportPhase.completed,
      label: '批量导出完成（共 ${result.items.length} 个文件）',
      detail: result.outputDirectory,
      fraction: 1.0,
      presetIndex: result.items.length,
      totalPresets: result.items.length,
    );
    notifyListeners();
    onCompleted?.call(this);
  }

  void markCancelled() {
    _exporting = false;
    _cancelling = false;
    _cancelled = true;
    _progress = const VideoExportProgress(
      phase: VideoExportPhase.cancelled,
      label: '已取消导出并清理临时文件',
      fraction: 0,
    );
    notifyListeners();
  }

  void fail(String message) {
    _exporting = false;
    _cancelling = false;
    _error = message;
    notifyListeners();
    onFailed?.call(this);
  }
}

/// FFmpeg 可执行文件与编码器能力探测结果。
class FfmpegEnvironment {
  const FfmpegEnvironment({
    required this.executablePath,
    required this.versionLine,
    required this.encoders,
  });

  final String executablePath;
  final String versionLine;
  final Set<String> encoders;

  bool get supportsMp4 =>
      encoders.contains('libx264') ||
      hardwareH264Encoders.any(encoders.contains);

  bool get supportsWebm =>
      encoders.contains('libvpx-vp9') || encoders.contains('libvpx');

  static const hardwareH264Encoders = <String>[
    'h264_nvenc',
    'h264_qsv',
    'h264_amf',
    'h264_videotoolbox',
    'h264_vaapi',
  ];

  /// 按当前编码格式与硬件加速偏好选定视频编码器。
  String? selectVideoEncoder(VideoExportConfig config) {
    if (config.format == VideoExportFormat.webm) {
      if (encoders.contains('libvpx-vp9')) return 'libvpx-vp9';
      if (encoders.contains('libvpx')) return 'libvpx';
      return null;
    }
    if (config.preferHardwareEncoder) {
      for (final hw in hardwareH264Encoders) {
        if (encoders.contains(hw)) return hw;
      }
    }
    if (encoders.contains('libx264')) return 'libx264';
    for (final hw in hardwareH264Encoders) {
      if (encoders.contains(hw)) return hw;
    }
    return null;
  }
}

/// 导出任务取消令牌。
class VideoExportCancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in _listeners.toList()) {
      listener();
    }
    _listeners.clear();
  }
}

/// 用户主动取消导出时抛出的受控异常。
class VideoExportCancelledException implements Exception {
  const VideoExportCancelledException();

  @override
  String toString() => '视频导出已取消';
}

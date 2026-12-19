import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/asset_package.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/runtime/story_audio.dart';
import 'package:arknights_story_player/story_player/runtime/story_engine.dart';
import 'package:arknights_story_player/story_player/script.dart';
import 'package:arknights_story_player/story_player/stage_state.dart';
import 'package:arknights_story_player/story_player/ui/stage_frame_painter.dart';
import 'package:arknights_story_player/story_player/ui/story_text.dart';

import 'video_export_args.dart';
import 'video_export_backend.dart';
import 'video_export_config.dart';

/// 根据 FFmpeg 安装异常原始文本生成面向用户的中文排障建议。
String describeFfmpegInstallFailure(String rawError) {
  final lower = rawError.toLowerCase();
  final hints = <String>[];
  if (lower.contains('超时') ||
      lower.contains('timeout') ||
      lower.contains('timed out')) {
    hints.add('下载超时：请检查网络连接或关闭不稳定代理后重试。');
  } else if (lower.contains('sha-256') || lower.contains('校验')) {
    hints.add('文件完整性校验失败：下载数据可能被截断或篡改，请切换网络后重试。');
  } else if (lower.contains('http ') ||
      lower.contains('socket') ||
      lower.contains('connection') ||
      lower.contains('所有下载线路均失败') ||
      lower.contains('tls') ||
      lower.contains('handshake')) {
    hints.add('网络连接失败：请确认可访问下载源（若使用代理请检查端口与证书）。');
  } else if (lower.contains('权限') ||
      lower.contains('permission') ||
      lower.contains('access is denied') ||
      lower.contains('errno = 5') ||
      lower.contains('errno = 13')) {
    hints.add('写入或执行权限不足：请检查应用数据目录权限或更换本机 FFmpeg 路径。');
  } else if (lower.contains('安全软件') ||
      lower.contains('无法启动验证') ||
      lower.contains('quarantine')) {
    hints.add('组件无法启动：可能被杀毒软件或系统安全策略拦截，请放行后重试。');
  } else if (lower.contains('space') ||
      lower.contains('disk full') ||
      lower.contains('no space')) {
    hints.add('磁盘空间不足：请释放至少 100 MB 可用空间后重试。');
  } else {
    hints.add('请检查网络连接、磁盘空间与系统安全软件拦截情况后重试。');
  }
  hints.add('也可点击上方「指定路径」手动选择本机已安装的 FFmpeg。');
  return 'FFmpeg 组件安装失败。${hints.join()}';
}

/// 视频导出配置与进度弹窗（桌面端支持 MP4 / WebM 与多预设批量导出，Android 端通过系统硬件编码导出 MP4）。
class VideoExportDialog extends StatefulWidget {
  const VideoExportDialog({
    super.key,
    required this.project,
    required this.resources,
    required this.store,
    required this.settings,
    required this.sceneIndex,
    required this.beatIndex,
    this.onLocateIssue,
    this.onBackgroundStarted,
    this.onMinimizeToBackground,
    this.activeBackgroundController,
    @visibleForTesting this.initialResult,
    @visibleForTesting this.initialBatchResult,
    @visibleForTesting this.initialFfmpegInstallError,
    @visibleForTesting this.initialPreflightReport,
    @visibleForTesting this.initialError,
    @visibleForTesting this.initialOutputPath,
    @visibleForTesting this.initialOutputDirectory,
    @visibleForTesting this.initialSelectedPresets,
    @visibleForTesting this.autoDetectFfmpeg = true,
    @visibleForTesting this.isAndroidOverride,
    @visibleForTesting this.ffmpegOverride,
    @visibleForTesting this.preflightRunner,
    @visibleForTesting this.exportRunner,
    @visibleForTesting this.batchExportRunner,
    @visibleForTesting this.pickOutputPathOverride,
    @visibleForTesting this.pickOutputDirectoryOverride,
  });

  final EditorProject project;
  final EditorPreviewResources resources;
  final AssetStore store;
  final PlaybackSettings settings;
  final int sceneIndex;
  final int beatIndex;

  /// 预检面板点击「去定位修复」时回调（弹窗关闭后由编辑器跳转到对应指令）。
  final void Function(int sceneIndex, int beatIndex, int commandIndex)?
  onLocateIssue;

  /// 创建后台化导出控制器时回调，交由页面持有并在最小化后驱动底部悬浮进度条。
  final ValueChanged<VideoExportBackgroundController>? onBackgroundStarted;

  /// 导出进行中点击「最小化到后台」时回调（通常负责收起当前模态弹窗）。
  final VoidCallback? onMinimizeToBackground;

  /// 若是从底部悬浮条召回进行中/已完成/已失败的导出任务，传入对应控制器。
  final VideoExportBackgroundController? activeBackgroundController;

  final VideoExportResult? initialResult;
  final VideoExportBatchResult? initialBatchResult;
  final String? initialFfmpegInstallError;
  final VideoExportPreflightReport? initialPreflightReport;
  final String? initialError;
  final String? initialOutputPath;
  final String? initialOutputDirectory;
  final Set<VideoExportPreset>? initialSelectedPresets;
  final bool autoDetectFfmpeg;
  final bool? isAndroidOverride;
  final FfmpegEnvironment? ffmpegOverride;
  final Future<VideoExportPreflightReport> Function(
    List<VideoExportConfig> configs,
  )?
  preflightRunner;
  final Future<VideoExportResult> Function(
    VideoExportConfig config,
    String outputPath,
    VideoExportCancelToken cancelToken,
    void Function(VideoExportProgress progress) onProgress,
  )?
  exportRunner;
  final Future<VideoExportBatchResult> Function(
    List<VideoExportPresetTarget> targets,
    String outputDirectory,
    VideoExportCancelToken cancelToken,
    void Function(VideoExportProgress progress) onProgress,
  )?
  batchExportRunner;
  final Future<String?> Function(String title, VideoExportFormat format)?
  pickOutputPathOverride;
  final Future<String?> Function(String title)? pickOutputDirectoryOverride;

  @override
  State<VideoExportDialog> createState() => _VideoExportDialogState();
}

enum _ExportDialogView { config, preflighting, preflight, exporting, completed }

class _VideoExportDialogState extends State<VideoExportDialog> {
  late final bool _isAndroid =
      widget.isAndroidOverride ?? isAndroidVideoExportSupported;

  late VideoExportConfig _config;
  late final CompiledProject _compiled;
  late Set<VideoExportPreset> _selectedPresets;
  List<StoryDecisionPrompt> _decisions = const [];
  Map<int, StoryDecisionContext> _decisionContexts = const {};

  // 实时构图预览的代表帧状态（1–2 帧：首个对白/立绘帧、首个分支选项帧）。
  List<VideoExportPreviewFrameTarget> _previewTargets = const [];
  int _activePreviewIndex = 0;
  final Map<int, StageState> _previewStates = {};
  final MediaCatalog _previewCatalog = MediaCatalog(
    variables: const {},
    characters: const {},
    backgroundPpu: const {},
  );
  bool _loadingPreview = false;

  bool _detectingFfmpeg = false;
  FfmpegEnvironment? _ffmpeg;
  String _customFfmpegPath = '';
  FfmpegInstallSpec? _installSpec;
  bool _installingFfmpeg = false;
  bool _cancellingInstall = false;
  VideoExportCancelToken? _installCancelToken;
  FfmpegInstallProgress? _installProgress;
  String? _managedFfmpegPath;
  String? _ffmpegInstallError;
  String? _ffmpegInstallRawDetail;

  _ExportDialogView _view = _ExportDialogView.config;
  VideoExportPreflightReport? _preflightReport;
  VideoExportCancelToken? _preflightCancelToken;

  bool _cancelling = false;
  VideoExportCancelToken? _cancelToken;
  VideoExportBackgroundController? _bgController;
  bool _minimizedToBackground = false;
  VideoExportProgress? _progress;
  VideoExportResult? _result;
  VideoExportBatchResult? _batchResult;
  String? _error;
  String? _crfHint;
  String? _lastOutputPath;
  String? _lastOutputDirectory;

  bool _savingGallery = false;
  String? _savedGalleryLocation;

  bool get _isBatchMode => !_isAndroid && _selectedPresets.length > 1;

  bool get _canRetryInPlace =>
      _error != null &&
      ((_isBatchMode &&
              _lastOutputDirectory != null &&
              _lastOutputDirectory!.isNotEmpty) ||
          (!_isBatchMode &&
              _lastOutputPath != null &&
              _lastOutputPath!.isNotEmpty));

  @override
  void initState() {
    super.initState();
    _compiled = widget.project.compile();
    _customFfmpegPath = widget.settings.editorFfmpegPath;
    _ffmpeg = widget.ffmpegOverride;

    final restored = widget.activeBackgroundController;
    if (restored != null) {
      _bgController = restored;
      _config = restored.baseConfig;
      _selectedPresets = restored.selectedPresets.toSet();
      if (restored.isBatch) {
        _lastOutputDirectory = restored.outputTarget;
      } else {
        _lastOutputPath = restored.outputTarget;
      }
      _progress = restored.progress;
      _result = restored.result;
      _batchResult = restored.batchResult;
      _error = restored.error;
      _cancelling = restored.cancelling;
      _cancelToken = restored.cancelToken;
      if (restored.exporting) {
        _view = _ExportDialogView.exporting;
      } else if (restored.batchResult != null || restored.result != null) {
        _view = _ExportDialogView.completed;
      } else {
        _view = _ExportDialogView.config;
      }
      restored.addListener(_syncFromBackgroundController);
    } else {
      final initialPresets = widget.initialSelectedPresets;
      _selectedPresets =
          (initialPresets != null && initialPresets.isNotEmpty)
          ? Set<VideoExportPreset>.from(initialPresets)
          : {VideoExportPreset.bilibili1080p};
      if (_isAndroid && _selectedPresets.length > 1) {
        _selectedPresets = {_selectedPresets.first};
      }
      final primaryPreset = _selectedPresets.first;
      _config = VideoExportConfig.fromPreset(
        primaryPreset,
        scope: VideoExportScope.full,
        masterVolume: widget.settings.master,
        bgmVolume: widget.settings.bgm,
        sfxVolume: widget.settings.sfx,
        typingMs: widget.settings.typingMs,
        autoWaitSeconds: widget.settings.autoDelay,
      );
      _result = widget.initialResult;
      _batchResult = widget.initialBatchResult;
      _error = widget.initialError;
      _lastOutputPath = widget.initialOutputPath;
      _lastOutputDirectory = widget.initialOutputDirectory;
      if (widget.initialBatchResult != null || widget.initialResult != null) {
        _view = _ExportDialogView.completed;
      } else if (widget.initialPreflightReport != null) {
        _preflightReport = widget.initialPreflightReport;
        _view = _ExportDialogView.preflight;
      }
    }

    if (widget.initialFfmpegInstallError != null &&
        widget.initialFfmpegInstallError!.isNotEmpty) {
      _ffmpegInstallRawDetail = widget.initialFfmpegInstallError;
      _ffmpegInstallError = describeFfmpegInstallFailure(
        widget.initialFfmpegInstallError!,
      );
    }
    _refreshDecisions();
    _refreshPreviewTargets();
    if (!_isAndroid) {
      _installSpec = FfmpegInstaller.currentHostSpec();
      if (widget.autoDetectFfmpeg &&
          _ffmpeg == null &&
          _view == _ExportDialogView.config) {
        _detectingFfmpeg = true;
        unawaited(_detectFfmpeg());
      }
    }
  }

  void _syncFromBackgroundController() {
    final ctrl = _bgController;
    if (ctrl == null || !mounted) return;
    setState(() {
      _progress = ctrl.progress;
      _cancelling = ctrl.cancelling;
      if (ctrl.exporting) {
        _view = _ExportDialogView.exporting;
      } else if (ctrl.cancelled) {
        _view = _ExportDialogView.config;
      } else if (ctrl.error != null) {
        _error = ctrl.error;
        _view = _ExportDialogView.config;
      } else if (ctrl.batchResult != null || ctrl.result != null) {
        _batchResult = ctrl.batchResult;
        _result = ctrl.result;
        _view = _ExportDialogView.completed;
      }
    });
  }

  @override
  void dispose() {
    _bgController?.removeListener(_syncFromBackgroundController);
    if (!_minimizedToBackground) {
      _cancelToken?.cancel();
    }
    _preflightCancelToken?.cancel();
    _installCancelToken?.cancel();
    super.dispose();
  }

  void _refreshPreviewTargets() {
    final range = resolveExportRange(
      widget.project,
      _compiled,
      _config.scope,
      sceneIndex: widget.sceneIndex,
      beatIndex: widget.beatIndex,
    );
    _previewTargets = extractRepresentativePreviewTargets(
      _compiled,
      start: range.start,
      end: range.end,
    );
    if (_activePreviewIndex >= _previewTargets.length) {
      _activePreviewIndex = 0;
    }
    _previewStates.clear();
    if (_previewTargets.isNotEmpty) {
      unawaited(_loadPreviewFrame(_activePreviewIndex));
    }
  }

  Future<void> _loadPreviewFrame(int index) async {
    if (index < 0 || index >= _previewTargets.length) return;
    if (_previewStates.containsKey(index)) return;
    final target = _previewTargets[index];
    setState(() => _loadingPreview = true);
    try {
      final commands = _compiled.script.commands;
      final end = math.min(commands.length, target.commandIndex + 1);
      final sliced = StoryScript(commands.take(end).toList(growable: false));
      final engine = StoryEngine(
        sliced,
        audio: SilentStoryAudio(),
        doctorName: widget.settings.effectiveDoctorName,
        manualClock: true,
        randomSeed: _config.randomSeed,
      );
      try {
        await engine.rebuildBefore(target.commandIndex, revealText: true);
        unawaited(engine.advance());
        await engine.drainMicrotasks();
        // 完整显示对白文本，便于评估构图与字数安全区。
        final snap = engine.state;
        if (snap.dialogueVisible && snap.text.isNotEmpty) {
          snap.revealed = snap.text.length;
        }
        if (!mounted) return;
        setState(() {
          _previewStates[index] = snap;
          _loadingPreview = false;
        });
      } finally {
        engine.dispose();
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingPreview = false);
    }
  }

  void _refreshDecisions() {
    final range = resolveExportRange(
      widget.project,
      _compiled,
      _config.scope,
      sceneIndex: widget.sceneIndex,
      beatIndex: widget.beatIndex,
    );
    final all = collectStoryDecisions(
      _compiled.script,
      doctorName: widget.settings.effectiveDoctorName,
    );
    final scoped = all
        .where(
          (item) =>
              item.commandIndex >= range.start && item.commandIndex < range.end,
        )
        .toList(growable: false);
    final nextSelections = Map<int, String>.from(_config.choiceSelections);
    for (final prompt in scoped) {
      nextSelections.putIfAbsent(
        prompt.commandIndex,
        () => prompt.defaultChoiceValue,
      );
    }
    _decisions = scoped;
    _decisionContexts = buildDecisionContexts(
      project: widget.project,
      compiled: _compiled,
      decisions: scoped,
      doctorName: widget.settings.effectiveDoctorName,
    );
    _config = _config.copyWith(choiceSelections: nextSelections);
  }

  void _resetDefaultChoices() {
    final nextSelections = Map<int, String>.from(_config.choiceSelections);
    for (final prompt in _decisions) {
      nextSelections[prompt.commandIndex] = prompt.defaultChoiceValue;
    }
    setState(
      () => _config = _config.copyWith(choiceSelections: nextSelections),
    );
  }

  Future<void> _detectFfmpeg({String? pathOverride}) async {
    setState(() {
      _detectingFfmpeg = true;
      _error = null;
    });
    final target = pathOverride ?? _customFfmpegPath;
    final managedPath = await FfmpegLocator.managedExecutablePath();
    final env = await FfmpegLocator.detect(customPath: target);
    if (!mounted) return;
    setState(() {
      _detectingFfmpeg = false;
      _managedFfmpegPath = managedPath;
      _ffmpeg = env;
    });
  }

  Future<void> _installFfmpeg() async {
    if (_installingFfmpeg || _exporting) return;
    final spec = _installSpec;
    if (spec == null) return;

    final token = VideoExportCancelToken();
    setState(() {
      _installingFfmpeg = true;
      _cancellingInstall = false;
      _installCancelToken = token;
      _error = null;
      _ffmpegInstallError = null;
      _ffmpegInstallRawDetail = null;
      _installProgress = FfmpegInstallProgress(
        phase: FfmpegInstallPhase.downloading,
        label: '正在准备下载 FFmpeg 组件…',
        detail: spec.displayLabel,
        fraction: 0.01,
        totalBytes: spec.estimatedBytes,
      );
    });

    try {
      final env = await FfmpegInstaller.install(
        cancelToken: token,
        onProgress: (progress) {
          if (!mounted) return;
          setState(() => _installProgress = progress);
        },
      );
      if (!mounted) return;
      final managedPath = await FfmpegLocator.managedExecutablePath();
      if (!mounted) return;
      // 若之前保存过无效或残缺的手动路径，自动清空以免下次启动覆盖新安装的托管组件。
      if (_customFfmpegPath.isNotEmpty) {
        _customFfmpegPath = '';
        final current = widget.store.playbackSettings;
        unawaited(
          widget.store.setPlaybackSettings(
            current.copyWith(editorFfmpegPath: ''),
          ),
        );
      }
      setState(() {
        _installingFfmpeg = false;
        _cancellingInstall = false;
        _installProgress = null;
        _managedFfmpegPath = managedPath;
        _ffmpeg = env;
      });
    } on FfmpegInstallCancelledException {
      if (!mounted) return;
      setState(() {
        _installingFfmpeg = false;
        _cancellingInstall = false;
        _installProgress = null;
      });
    } catch (e) {
      if (!mounted) return;
      final raw = e.toString().replaceFirst(RegExp(r'^FormatException:\s*'), '');
      setState(() {
        _installingFfmpeg = false;
        _cancellingInstall = false;
        _installProgress = null;
        _ffmpegInstallRawDetail = raw;
        _ffmpegInstallError = describeFfmpegInstallFailure(raw);
      });
    } finally {
      _installCancelToken = null;
    }
  }

  void _cancelFfmpegInstall() {
    if (_cancellingInstall) return;
    setState(() => _cancellingInstall = true);
    _installCancelToken?.cancel();
  }

  Future<void> _pickFfmpegPath() async {
    final picked = await FfmpegLocator.pickExecutable();
    if (picked == null || picked.trim().isEmpty || !mounted) return;
    final trimmed = picked.trim();
    setState(() => _customFfmpegPath = trimmed);
    final current = widget.store.playbackSettings;
    unawaited(
      widget.store.setPlaybackSettings(
        current.copyWith(editorFfmpegPath: trimmed),
      ),
    );
    await _detectFfmpeg(pathOverride: trimmed);
  }

  bool get _exporting => _view == _ExportDialogView.exporting;

  List<VideoExportConfig> _buildSelectedConfigs() {
    if (_isAndroid || _selectedPresets.length <= 1) {
      return [_config];
    }
    return [
      for (final spec in VideoExportPresetSpec.all)
        if (_selectedPresets.contains(spec.preset))
          spec.preset == _config.preset
              ? _config
              : _config.copyWith(
                  preset: spec.preset,
                  format: spec.format,
                  layout: spec.layout,
                  width: spec.width,
                  height: spec.height,
                  fps: spec.fps,
                  crf: spec.crf,
                ),
    ];
  }

  List<VideoExportPresetTarget> _buildBatchTargets(String outputDirectory) {
    final sep = defaultTargetPlatform == TargetPlatform.windows ? '\\' : '/';
    final cleanDir = outputDirectory.endsWith('/') ||
            outputDirectory.endsWith('\\')
        ? outputDirectory.substring(0, outputDirectory.length - 1)
        : outputDirectory;
    final safeTitle = sanitizeFileName(widget.project.title);
    final now = DateTime.now();
    return [
      for (final cfg in _buildSelectedConfigs())
        VideoExportPresetTarget(
          preset: cfg.preset,
          config: cfg,
          outputPath:
              '$cleanDir$sep${formatPresetBatchFileName(safeTitle, VideoExportPresetSpec.of(cfg.preset), now)}',
        ),
    ];
  }

  void _applyPreset(VideoExportPreset preset) {
    final spec = VideoExportPresetSpec.of(preset);
    setState(() {
      _crfHint = null;
      if (_isAndroid) {
        _selectedPresets = {preset};
      } else {
        _selectedPresets.add(preset);
      }
      _config = _config.copyWith(
        preset: preset,
        format: spec.format,
        layout: spec.layout,
        width: spec.width,
        height: spec.height,
        fps: spec.fps,
        crf: spec.crf,
      );
    });
  }

  void _togglePresetSelection(VideoExportPreset preset, bool selected) {
    if (_isAndroid) {
      _applyPreset(preset);
      return;
    }
    setState(() {
      if (selected) {
        _selectedPresets.add(preset);
        final spec = VideoExportPresetSpec.of(preset);
        _config = _config.copyWith(
          preset: preset,
          format: spec.format,
          layout: spec.layout,
          width: spec.width,
          height: spec.height,
          fps: spec.fps,
          crf: spec.crf,
        );
      } else if (_selectedPresets.length > 1) {
        _selectedPresets.remove(preset);
        if (_config.preset == preset) {
          final fallback = _selectedPresets.first;
          final spec = VideoExportPresetSpec.of(fallback);
          _config = _config.copyWith(
            preset: fallback,
            format: spec.format,
            layout: spec.layout,
            width: spec.width,
            height: spec.height,
            fps: spec.fps,
            crf: spec.crf,
          );
        }
      }
    });
  }

  void _setFormat(VideoExportFormat fmt) {
    if (fmt == _config.format) return;
    final previousCrf = _config.crf;
    final resolved = resolveCrfForFormat(previousCrf, fmt);
    final bounds = crfBoundsForFormat(fmt);
    setState(() {
      _config = _config.copyWith(format: fmt, crf: resolved.crf);
      _crfHint = resolved.adjusted
          ? '原 CRF $previousCrf 超出 ${fmt.name.toUpperCase()} 常用区间（${bounds.min}–${bounds.max}），已调整为推荐值 ${resolved.crf}。'
          : null;
    });
  }

  void _applyPacing(VideoExportPacing pacing) {
    setState(() {
      _config = _config.copyWith(
        typingMs: pacing.typingMs,
        autoWaitSeconds: pacing.autoWaitSeconds,
      );
    });
  }

  void _setScope(VideoExportScope scope) {
    setState(() {
      _config = _config.copyWith(scope: scope);
      _refreshDecisions();
      _refreshPreviewTargets();
    });
  }

  String _describeScope(
    ({int start, int end, String subtitle}) range,
  ) {
    return switch (_config.scope) {
      VideoExportScope.full =>
        '整部作品：${widget.project.title}（共 ${widget.project.scenes.length} 幕）',
      VideoExportScope.currentScene =>
        range.subtitle.isNotEmpty ? '当前幕：${range.subtitle}' : '当前幕',
      VideoExportScope.currentBeat =>
        range.subtitle.isNotEmpty ? '当前分镜：${range.subtitle}' : '当前分镜',
    };
  }

  Future<void> _startPreflight() async {
    if (_view != _ExportDialogView.config) return;
    if (!_isAndroid && _ffmpeg == null && widget.exportRunner == null && widget.batchExportRunner == null) {
      return;
    }

    final token = VideoExportCancelToken();
    setState(() {
      _view = _ExportDialogView.preflighting;
      _preflightCancelToken = token;
      _preflightReport = null;
      _error = null;
    });

    try {
      final configs = _buildSelectedConfigs();
      final report = widget.preflightRunner != null
          ? await widget.preflightRunner!(configs)
          : await DesktopVideoExporter.preflight(
              project: widget.project,
              resources: widget.resources,
              store: widget.store,
              settings: widget.settings,
              configs: configs,
              sceneIndex: widget.sceneIndex,
              beatIndex: widget.beatIndex,
              cancelToken: token,
            );
      if (!mounted) return;
      if (token.isCancelled) {
        setState(() => _view = _ExportDialogView.config);
        return;
      }
      setState(() {
        _preflightReport = report;
        _view = _ExportDialogView.preflight;
      });
    } on VideoExportCancelledException {
      if (!mounted) return;
      setState(() => _view = _ExportDialogView.config);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _view = _ExportDialogView.config;
        _error =
            '预检失败：${e.toString().replaceFirst(RegExp(r'^FormatException:\s*'), '')}';
      });
    } finally {
      _preflightCancelToken = null;
    }
  }

  void _cancelPreflight() {
    _preflightCancelToken?.cancel();
    setState(() => _view = _ExportDialogView.config);
  }

  void _locatePreflightIssue() {
    final loc = _preflightReport?.firstLocatableIssue;
    if (loc == null) return;
    Navigator.pop(context);
    widget.onLocateIssue?.call(
      loc.sceneIndex,
      loc.beatIndex,
      loc.commandIndex,
    );
  }

  Future<void> _confirmExportAfterPreflight() async {
    if (!_isAndroid &&
        _ffmpeg == null &&
        widget.exportRunner == null &&
        widget.batchExportRunner == null) {
      return;
    }

    if (_isBatchMode) {
      final dir = widget.pickOutputDirectoryOverride != null
          ? await widget.pickOutputDirectoryOverride!(widget.project.title)
          : await DesktopVideoExporter.pickOutputDirectory(
              widget.project.title,
            );
      if (dir == null || dir.trim().isEmpty || !mounted) return;
      await _runExportWithTarget(outputDirectory: dir.trim());
    } else {
      final outputPath = widget.pickOutputPathOverride != null
          ? await widget.pickOutputPathOverride!(
              widget.project.title,
              _config.format,
            )
          : await DesktopVideoExporter.pickOutputPath(
              widget.project.title,
              _config.format,
            );
      if (outputPath == null || outputPath.trim().isEmpty || !mounted) return;
      await _runExportWithTarget(outputPath: outputPath.trim());
    }
  }

  Future<void> _retryInPlace() async {
    if (!_canRetryInPlace) return;
    if (_isBatchMode) {
      await _runExportWithTarget(outputDirectory: _lastOutputDirectory);
    } else {
      await _runExportWithTarget(outputPath: _lastOutputPath);
    }
  }

  Future<void> _runExportWithTarget({
    String? outputPath,
    String? outputDirectory,
  }) async {
    final isBatch = _isBatchMode && outputDirectory != null;
    final target = isBatch ? outputDirectory : outputPath;
    if (target == null || target.isEmpty) return;

    final controller = VideoExportBackgroundController(
      projectTitle: widget.project.title,
      selectedPresets: _selectedPresets.toList(growable: false),
      baseConfig: _config,
      outputTarget: target,
      isBatch: isBatch,
    );
    _bgController?.removeListener(_syncFromBackgroundController);
    _bgController = controller;
    controller.addListener(_syncFromBackgroundController);
    widget.onBackgroundStarted?.call(controller);

    final token = controller.cancelToken;
    setState(() {
      if (isBatch) {
        _lastOutputDirectory = target;
      } else {
        _lastOutputPath = target;
      }
      _view = _ExportDialogView.exporting;
      _cancelling = false;
      _cancelToken = token;
      _result = null;
      _batchResult = null;
      _savedGalleryLocation = null;
      _error = null;
      _progress = VideoExportProgress(
        phase: VideoExportPhase.preparing,
        stepIndex: 1,
        totalSteps: 4,
        label: isBatch
            ? '正在准备批量导出（${_selectedPresets.length} 个预设）…'
            : '正在准备导出环境…',
        detail: '初始化舞台与素材队列',
        fraction: 0.01,
        presetIndex: 1,
        totalPresets: isBatch ? _selectedPresets.length : 1,
      );
    });
    controller.updateProgress(_progress!);

    try {
      if (isBatch) {
        final targets = _buildBatchTargets(target);
        final batch = widget.batchExportRunner != null
            ? await widget.batchExportRunner!(
                targets,
                target,
                token,
                controller.updateProgress,
              )
            : await DesktopVideoExporter.exportBatch(
                project: widget.project,
                resources: widget.resources,
                store: widget.store,
                settings: widget.settings,
                targets: targets,
                outputDirectory: target,
                ffmpeg: _ffmpeg!,
                sceneIndex: widget.sceneIndex,
                beatIndex: widget.beatIndex,
                cancelToken: token,
                onProgress: controller.updateProgress,
              );
        controller.completeBatch(batch);
      } else {
        final res = widget.exportRunner != null
            ? await widget.exportRunner!(
                _config,
                target,
                token,
                controller.updateProgress,
              )
            : await DesktopVideoExporter.export(
                project: widget.project,
                resources: widget.resources,
                store: widget.store,
                settings: widget.settings,
                config: _config,
                ffmpeg: _ffmpeg,
                outputPath: target,
                sceneIndex: widget.sceneIndex,
                beatIndex: widget.beatIndex,
                cancelToken: token,
                onProgress: controller.updateProgress,
              );
        controller.completeSingle(res);
      }
    } on VideoExportCancelledException {
      controller.markCancelled();
    } catch (e) {
      final msg = e.toString().replaceFirst(RegExp(r'^FormatException:\s*'), '');
      controller.fail(msg);
    } finally {
      if (_cancelToken == token) {
        _cancelToken = null;
      }
    }
  }

  void _minimizeToBackground() {
    final ctrl = _bgController;
    if (ctrl == null || !_exporting) return;
    _minimizedToBackground = true;
    ctrl.minimize();
    widget.onMinimizeToBackground?.call();
    if (mounted) {
      Navigator.pop(context);
    }
  }

  void _cancelExport() {
    if (_cancelling) return;
    setState(() => _cancelling = true);
    if (_bgController != null) {
      _bgController!.requestCancel();
    } else {
      _cancelToken?.cancel();
    }
  }

  Future<void> _saveToAndroidGallery(VideoExportResult res) async {
    if (_savingGallery) return;
    setState(() {
      _savingGallery = true;
      _error = null;
    });
    try {
      final fileName = '${sanitizeFileName(widget.project.title)}.mp4';
      final saved = await DesktopVideoExporter.saveToGallery(
        res.outputPath,
        fileName,
      );
      if (!mounted) return;
      setState(() {
        _savingGallery = false;
        _savedGalleryLocation = saved;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _savingGallery = false;
        _error = '保存到相册失败：$e';
      });
    }
  }

  Future<void> _shareAndroidVideo(VideoExportResult res) async {
    try {
      final fileName = '${sanitizeFileName(widget.project.title)}.mp4';
      await DesktopVideoExporter.shareVideo(res.outputPath, fileName);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '拉起分享失败：$e');
    }
  }

  Future<void> _openInSystemPlayer(VideoExportResult res) async {
    try {
      await DesktopVideoExporter.openInSystemPlayer(res.outputPath);
    } catch (e) {
      if (!mounted) return;
      final detail = e.toString().replaceFirst(
        RegExp(r'^FormatException:\s*'),
        '',
      );
      setState(() => _error = '无法打开系统播放器：$detail');
    }
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  String _formatDuration(double seconds) {
    final total = seconds.round().clamp(0, 86400);
    final m = total ~/ 60;
    final s = total % 60;
    return m > 0 ? '$m 分 ${s.toString().padLeft(2, '0')} 秒' : '$s 秒';
  }

  String _formatRemaining(Duration d) {
    final sec = d.inSeconds;
    if (sec < 60) return '约 $sec 秒';
    return '约 ${sec ~/ 60} 分 ${(sec % 60).toString().padLeft(2, '0')} 秒';
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final ffmpeg = _ffmpeg;
    final hasRunnerOverride =
        widget.exportRunner != null || widget.batchExportRunner != null;
    final ready =
        _isAndroid ||
        hasRunnerOverride ||
        (!_detectingFfmpeg &&
            !_installingFfmpeg &&
            ffmpeg != null &&
            _buildSelectedConfigs().every(
              (cfg) => cfg.format == VideoExportFormat.mp4
                  ? ffmpeg.supportsMp4
                  : ffmpeg.supportsWebm,
            ));

    final dialogTitle = switch (_view) {
      _ExportDialogView.preflighting => '正在进行导出前预检',
      _ExportDialogView.preflight => '导出预检确认',
      _ExportDialogView.completed when _batchResult != null =>
        '批量导出完成（${_batchResult!.items.length} 个文件）',
      _ => _isAndroid ? '导出视频（MP4）' : '导出视频（MP4 / WebM）',
    };

    final dialogSize = _view == _ExportDialogView.config
        ? AkDialogSize.xl
        : AkDialogSize.lg;

    return AkDialog(
      title: dialogTitle,
      subtitle: _isAndroid
          ? '系统硬件加速渲染与多轨混音 · 导出期间请保持应用在前台'
          : _isBatchMode
          ? '多预设批量导出 · 自动复用素材加载、预演与混音管线'
          : '离屏逐帧渲染与多轨混音 · 适配 B 站与小红书直接发布',
      size: dialogSize,
      showCloseButton:
          !_exporting &&
          !_installingFfmpeg &&
          _view != _ExportDialogView.preflighting,
      content: switch (_view) {
        _ExportDialogView.preflighting => _buildPreflightLoadingBody(c),
        _ExportDialogView.preflight => _buildPreflightBody(c),
        _ExportDialogView.exporting => _buildProgressBody(c),
        _ExportDialogView.completed =>
          _batchResult != null
              ? _buildBatchCompletedBody(c, _batchResult!)
              : _buildCompletedBody(c, _result!),
        _ExportDialogView.config => _buildConfigBody(c, ready),
      },
      actions: _buildActions(ready),
    );
  }

  List<Widget> _buildActions(bool ready) {
    if (_view == _ExportDialogView.preflighting) {
      return [
        AkButton(
          variant: AkButtonVariant.ghost,
          size: AkControlSize.sm,
          onPressed: _cancelPreflight,
          label: '取消预检',
        ),
      ];
    }
    if (_view == _ExportDialogView.preflight) {
      final report = _preflightReport;
      final canLocate =
          widget.onLocateIssue != null && report?.firstLocatableIssue != null;
      return [
        AkButton(
          variant: AkButtonVariant.ghost,
          size: AkControlSize.sm,
          onPressed: () => setState(() => _view = _ExportDialogView.config),
          label: '返回修改配置',
        ),
        if (canLocate)
          AkButton(
            variant: AkButtonVariant.standard,
            size: AkControlSize.sm,
            icon: Icons.my_location_outlined,
            onPressed: _locatePreflightIssue,
            label: '去定位修复',
          ),
        AkButton(
          variant: AkButtonVariant.primary,
          size: AkControlSize.sm,
          icon: Icons.movie_creation_outlined,
          onPressed: _confirmExportAfterPreflight,
          label: report != null && report.hasMissingAssets
              ? '忽略并继续导出'
              : (_isBatchMode
                    ? '选择输出目录并导出（${_selectedPresets.length}）'
                    : (_isAndroid ? '开始导出 MP4' : '选择保存位置并导出')),
        ),
      ];
    }
    if (_exporting) {
      return [
        if (!_isAndroid && widget.onMinimizeToBackground != null)
          AkButton(
            variant: AkButtonVariant.standard,
            size: AkControlSize.sm,
            icon: Icons.minimize,
            onPressed: _cancelling ? null : _minimizeToBackground,
            label: '最小化到后台',
          ),
        AkButton(
          variant: AkButtonVariant.danger,
          size: AkControlSize.sm,
          loading: _cancelling,
          onPressed: _cancelling ? null : _cancelExport,
          icon: Icons.stop,
          label: _cancelling ? '正在取消…' : '取消导出',
        ),
      ];
    }
    if (_view == _ExportDialogView.completed && _batchResult != null) {
      final batch = _batchResult!;
      return [
        AkButton(
          variant: AkButtonVariant.ghost,
          size: AkControlSize.sm,
          onPressed: () => setState(() {
            _batchResult = null;
            _result = null;
            _view = _ExportDialogView.config;
          }),
          label: '返回调整参数',
        ),
        AkButton(
          variant: AkButtonVariant.standard,
          size: AkControlSize.sm,
          icon: Icons.folder_open_outlined,
          onPressed: batch.items.isEmpty
              ? null
              : () => DesktopVideoExporter.revealInFileManager(
                  batch.items.first.outputPath,
                ),
          label: '打开输出目录',
        ),
        AkButton(
          variant: AkButtonVariant.primary,
          size: AkControlSize.sm,
          onPressed: () => Navigator.pop(context),
          label: '完成',
        ),
      ];
    }
    if (_view == _ExportDialogView.completed && _result != null) {
      final res = _result!;
      if (_isAndroid) {
        return [
          AkButton(
            variant: AkButtonVariant.ghost,
            size: AkControlSize.sm,
            onPressed: () => setState(() {
              _result = null;
              _view = _ExportDialogView.config;
            }),
            label: '重新配置',
          ),
          AkButton(
            variant: AkButtonVariant.standard,
            size: AkControlSize.sm,
            loading: _savingGallery,
            icon: Icons.photo_library_outlined,
            onPressed: _savingGallery ? null : () => _saveToAndroidGallery(res),
            label: _savedGalleryLocation != null ? '已存至相册' : '保存到相册',
          ),
          AkButton(
            variant: AkButtonVariant.primary,
            size: AkControlSize.sm,
            icon: Icons.share_outlined,
            onPressed: () => _shareAndroidVideo(res),
            label: '分享视频',
          ),
        ];
      }
      return [
        AkButton(
          variant: AkButtonVariant.ghost,
          size: AkControlSize.sm,
          onPressed: () => setState(() {
            _result = null;
            _view = _ExportDialogView.config;
          }),
          label: '返回调整参数',
        ),
        AkButton(
          variant: AkButtonVariant.standard,
          size: AkControlSize.sm,
          icon: Icons.play_circle_outline,
          onPressed: () => _openInSystemPlayer(res),
          label: '使用系统播放器打开成片',
        ),
        AkButton(
          variant: AkButtonVariant.standard,
          size: AkControlSize.sm,
          icon: Icons.folder_open_outlined,
          onPressed: () =>
              DesktopVideoExporter.revealInFileManager(res.outputPath),
          label: '打开所在文件夹',
        ),
        AkButton(
          variant: AkButtonVariant.primary,
          size: AkControlSize.sm,
          onPressed: () => Navigator.pop(context),
          label: '完成',
        ),
      ];
    }
    return [
      AkButton(
        variant: AkButtonVariant.ghost,
        size: AkControlSize.sm,
        onPressed: _installingFfmpeg ? null : () => Navigator.pop(context),
        label: '取消',
      ),
      if (_canRetryInPlace && ready)
        AkButton(
          variant: AkButtonVariant.standard,
          size: AkControlSize.sm,
          icon: Icons.refresh,
          onPressed: _retryInPlace,
          label: '原地重试',
        ),
      AkButton(
        variant: AkButtonVariant.primary,
        size: AkControlSize.sm,
        icon: Icons.movie_creation_outlined,
        onPressed: ready ? _startPreflight : null,
        label: _isBatchMode
            ? '预检并批量导出（${_selectedPresets.length} 个预设）'
            : (_isAndroid ? '预检并开始导出' : '开始导出'),
      ),
    ];
  }

  Widget _buildConfigBody(AkSemantic c, bool ready) {
    final range = resolveExportRange(
      widget.project,
      _compiled,
      _config.scope,
      sceneIndex: widget.sceneIndex,
      beatIndex: widget.beatIndex,
    );
    final commandCount = (range.end - range.start).clamp(0, 999999);
    final presets = VideoExportPresetSpec.availableFor(isAndroid: _isAndroid);
    final hasHwEncoder =
        !_isAndroid &&
        _ffmpeg != null &&
        FfmpegEnvironment.hardwareH264Encoders.any(_ffmpeg!.encoders.contains);

    final crfBounds = crfBoundsForFormat(_config.format);
    final matchedPacing = VideoExportPacing.match(
      _config.typingMs,
      _config.autoWaitSeconds,
    );

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildEncoderStatusBanner(c, ready),
          if (_isAndroid) ...[
            const SizedBox(height: AkSpacing.s2),
            const AkNotice(
              text: '前台导出约束：导出期间请保持应用在前台且避免锁屏，切后台可能导致系统终止硬件编码并中断导出。',
              tone: AkNoticeTone.warning,
            ),
          ],
          if (_ffmpegInstallError != null) ...[
            const SizedBox(height: AkSpacing.s3),
            AkNotice(
              text: _ffmpegInstallError!,
              tone: AkNoticeTone.danger,
              trailing: !_installingFfmpeg && _installSpec != null
                  ? AkButton(
                      variant: AkButtonVariant.standard,
                      size: AkControlSize.xs,
                      icon: Icons.refresh,
                      onPressed: _installFfmpeg,
                      label: '重试安装',
                    )
                  : null,
            ),
            if (_ffmpegInstallRawDetail != null &&
                _ffmpegInstallRawDetail!.trim().isNotEmpty) ...[
              const SizedBox(height: AkSpacing.s2),
              AkAccordion(
                title: '查看原始错误详情',
                initiallyExpanded: false,
                children: [
                  SelectableText(
                    _ffmpegInstallRawDetail!,
                    style: AkTypography.tabular.copyWith(
                      fontSize: AkTypography.xs,
                      color: c.fgSecondary,
                    ),
                  ),
                ],
              ),
            ],
          ],
          if (_error != null) ...[
            const SizedBox(height: AkSpacing.s3),
            AkNotice(
              text: _canRetryInPlace
                  ? '$_error（已保留上次配置与输出位置：${_isBatchMode ? _lastOutputDirectory : _lastOutputPath}）'
                  : _error!,
              tone: AkNoticeTone.danger,
              trailing: _canRetryInPlace && ready
                  ? AkButton(
                      variant: AkButtonVariant.standard,
                      size: AkControlSize.xs,
                      icon: Icons.refresh,
                      onPressed: _retryInPlace,
                      label: '原地重试',
                    )
                  : null,
            ),
          ],
          const SizedBox(height: AkSpacing.s4),
          Row(
            children: [
              _sectionLabel(c, '发布平台预设'),
              const SizedBox(width: AkSpacing.s2),
              if (!_isAndroid)
                AkTag(
                  _isBatchMode
                      ? '已勾选 ${_selectedPresets.length} 项 · 批量输出到目录'
                      : '可勾选多项批量导出',
                  tone: _isBatchMode ? AkTagTone.accentSoft : AkTagTone.subtle,
                ),
            ],
          ),
          const SizedBox(height: AkSpacing.s2),
          LayoutBuilder(
            builder: (context, constraints) {
              const spacing = AkSpacing.s2;
              final available = constraints.maxWidth.isFinite
                  ? constraints.maxWidth
                  : 760.0;
              final isWide = available >= 620;

              final presetGrid = LayoutBuilder(
                builder: (context, innerConstraints) {
                  final gridWidth = innerConstraints.maxWidth.isFinite
                      ? innerConstraints.maxWidth
                      : available;
                  final cardWidth = gridWidth < 440
                      ? (gridWidth - spacing) / 2
                      : math.max(196.0, (gridWidth - spacing) / 2);
                  return Wrap(
                    spacing: spacing,
                    runSpacing: spacing,
                    children: [
                      for (final spec in presets)
                        _PresetCard(
                          width: cardWidth,
                          spec: spec,
                          isPrimary: _config.preset == spec.preset,
                          checked: _selectedPresets.contains(spec.preset),
                          multiSelect: !_isAndroid,
                          onTap: () => _applyPreset(spec.preset),
                          onToggleChecked: _isAndroid
                              ? null
                              : (checked) => _togglePresetSelection(
                                  spec.preset,
                                  checked,
                                ),
                        ),
                    ],
                  );
                },
              );

              final previewCard = _CompositionPreviewCard(
                projectTitle: widget.project.title,
                headerSubtitle: range.subtitle,
                layout: _config.layout,
                showFanmadeNotice: _config.showFanmadeNotice,
                targets: _previewTargets,
                activeIndex: _activePreviewIndex,
                previewState: _previewStates[_activePreviewIndex],
                catalog: _previewCatalog,
                loading: _loadingPreview,
                onSelectTarget: (idx) {
                  setState(() => _activePreviewIndex = idx);
                  unawaited(_loadPreviewFrame(idx));
                },
              );

              if (isWide) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 6, child: presetGrid),
                    const SizedBox(width: AkSpacing.s3),
                    SizedBox(width: 268, child: previewCard),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  presetGrid,
                  const SizedBox(height: AkSpacing.s3),
                  previewCard,
                ],
              );
            },
          ),
          const SizedBox(height: AkSpacing.s4),
          _sectionLabel(c, '导出范围与基础参数'),
          const SizedBox(height: AkSpacing.s2),
          Row(
            children: [
              Expanded(
                child: AkSegmentedControl<VideoExportScope>(
                  expand: true,
                  selected: _config.scope,
                  onChanged: _setScope,
                  segments: const [
                    AkSegment(value: VideoExportScope.full, label: '整部作品'),
                    AkSegment(
                      value: VideoExportScope.currentScene,
                      label: '当前幕',
                    ),
                    AkSegment(
                      value: VideoExportScope.currentBeat,
                      label: '当前分镜',
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AkSpacing.s3),
              AkTag('$commandCount 条指令', tone: AkTagTone.subtle),
            ],
          ),
          const SizedBox(height: AkSpacing.s1),
          Text(
            _describeScope(range),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.xs,
              color: c.fgSecondary,
            ),
          ),
          const SizedBox(height: AkSpacing.s3),
          Wrap(
            spacing: AkSpacing.s4,
            runSpacing: AkSpacing.s2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (!_isAndroid)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '封装格式',
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.sm,
                        color: c.fgSecondary,
                      ),
                    ),
                    const SizedBox(width: AkSpacing.s2),
                    AkSegmentedControl<VideoExportFormat>(
                      selected: _config.format,
                      onChanged: _setFormat,
                      segments: const [
                        AkSegment(value: VideoExportFormat.mp4, label: 'MP4'),
                        AkSegment(value: VideoExportFormat.webm, label: 'WebM'),
                      ],
                    ),
                  ],
                ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '帧率',
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.sm,
                      color: c.fgSecondary,
                    ),
                  ),
                  const SizedBox(width: AkSpacing.s2),
                  AkSegmentedControl<int>(
                    selected: _config.fps,
                    onChanged: (fps) =>
                        setState(() => _config = _config.copyWith(fps: fps)),
                    segments: const [
                      AkSegment(value: 30, label: '30 fps'),
                      AkSegment(value: 60, label: '60 fps'),
                    ],
                  ),
                  const SizedBox(width: AkSpacing.s2),
                  AkTag(
                    '60 fps 渲染耗时约 ×2',
                    tone: _config.fps == 60
                        ? AkTagTone.warningSoft
                        : AkTagTone.subtle,
                  ),
                ],
              ),
            ],
          ),
          if (_crfHint != null) ...[
            const SizedBox(height: AkSpacing.s2),
            AkNotice(text: _crfHint!, tone: AkNoticeTone.info),
          ],
          const SizedBox(height: AkSpacing.s3),
          Wrap(
            spacing: AkSpacing.s4,
            runSpacing: AkSpacing.s2,
            children: [
              AkSwitch(
                compact: true,
                value: _config.includeAudio,
                onChanged: (v) =>
                    setState(() => _config = _config.copyWith(includeAudio: v)),
                label: '合成 BGM 与多通道音效',
              ),
              if (!_isAndroid)
                AkSwitch(
                  compact: true,
                  value: _config.normalizeLoudness,
                  onChanged: _config.includeAudio
                      ? (v) => setState(
                          () =>
                              _config = _config.copyWith(normalizeLoudness: v),
                        )
                      : null,
                  label: '平台响度归一化 (-14 LUFS)',
                ),
              AkSwitch(
                compact: true,
                value: _config.showFanmadeNotice,
                onChanged: (v) => setState(
                  () => _config = _config.copyWith(showFanmadeNotice: v),
                ),
                label: '显示「同人二创」角标',
              ),
              if (!_isAndroid &&
                  _config.format == VideoExportFormat.mp4 &&
                  hasHwEncoder)
                AkSwitch(
                  compact: true,
                  value: _config.preferHardwareEncoder,
                  onChanged: (v) => setState(
                    () => _config = _config.copyWith(preferHardwareEncoder: v),
                  ),
                  label: '启用显卡硬件编码加速',
                ),
            ],
          ),
          const SizedBox(height: AkSpacing.s4),
          _sectionLabel(c, '导出混音音量'),
          const SizedBox(height: AkSpacing.s1),
          Text(
            '初值继承自播放设置，仅影响本次导出成片，不修改全局播放偏好',
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.xs,
              color: c.fgMuted,
            ),
          ),
          const SizedBox(height: AkSpacing.s2),
          _sliderRow(
            c,
            label: '总音量',
            value: _config.masterVolume,
            min: 0.0,
            max: 1.0,
            divisions: 20,
            readout: '${(_config.masterVolume * 100).round()}%',
            onChanged: _config.includeAudio
                ? (v) => setState(
                    () => _config = _config.copyWith(masterVolume: v),
                  )
                : null,
          ),
          const SizedBox(height: AkSpacing.s2),
          _sliderRow(
            c,
            label: 'BGM 音量',
            value: _config.bgmVolume,
            min: 0.0,
            max: 1.0,
            divisions: 20,
            readout: '${(_config.bgmVolume * 100).round()}%',
            onChanged: _config.includeAudio
                ? (v) => setState(
                    () => _config = _config.copyWith(bgmVolume: v),
                  )
                : null,
          ),
          const SizedBox(height: AkSpacing.s2),
          _sliderRow(
            c,
            label: '音效音量',
            value: _config.sfxVolume,
            min: 0.0,
            max: 1.0,
            divisions: 20,
            readout: '${(_config.sfxVolume * 100).round()}%',
            onChanged: _config.includeAudio
                ? (v) => setState(
                    () => _config = _config.copyWith(sfxVolume: v),
                  )
                : null,
          ),
          const SizedBox(height: AkSpacing.s4),
          _sectionLabel(c, '演出节奏'),
          const SizedBox(height: AkSpacing.s2),
          Wrap(
            spacing: AkSpacing.s2,
            runSpacing: AkSpacing.s2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final pacing in VideoExportPacing.values)
                AkChip(
                  label: pacing.detailLabel,
                  selected: matchedPacing == pacing,
                  onTap: () => _applyPacing(pacing),
                ),
              if (matchedPacing == null)
                const AkTag('自定义节奏', tone: AkTagTone.subtle),
            ],
          ),
          const SizedBox(height: AkSpacing.s2),
          _sliderRow(
            c,
            label: '打字机速度（每字毫秒）',
            value: _config.typingMs,
            min: 10,
            max: 80,
            divisions: 14,
            readout: '${_config.typingMs.round()} ms',
            onChanged: (v) =>
                setState(() => _config = _config.copyWith(typingMs: v)),
          ),
          const SizedBox(height: AkSpacing.s2),
          _sliderRow(
            c,
            label: '对白句末阅读停顿',
            value: _config.autoWaitSeconds,
            min: 0.6,
            max: 5.0,
            divisions: 22,
            readout: '${_config.autoWaitSeconds.toStringAsFixed(1)} s',
            onChanged: (v) =>
                setState(() => _config = _config.copyWith(autoWaitSeconds: v)),
          ),
          if (_decisions.isNotEmpty) ...[
            const SizedBox(height: AkSpacing.s3),
            _buildDecisionsSection(c),
          ],
          const SizedBox(height: AkSpacing.s3),
          AkAccordion(
            title: '高级画质与片尾参数',
            subtitle:
                '画质档 CRF ${_config.crf} · 片尾淡出 ${_config.tailHoldSeconds.toStringAsFixed(1)} s',
            children: [
              _sliderRow(
                c,
                label: _isAndroid
                    ? '画质码率档（数值越小码率越高，文件越大）'
                    : '视频质量 CRF（越小画质越高，文件越大）',
                value: _config.crf.toDouble(),
                min: crfBounds.min.toDouble(),
                max: crfBounds.max.toDouble(),
                divisions: crfBounds.max - crfBounds.min,
                readout: 'CRF ${_config.crf}',
                onChanged: (v) => setState(() {
                  _crfHint = null;
                  _config = _config.copyWith(crf: v.round());
                }),
              ),
              const SizedBox(height: AkSpacing.s2),
              _sliderRow(
                c,
                label: '片尾黑幕淡出收尾',
                value: _config.tailHoldSeconds,
                min: 0.0,
                max: 3.0,
                divisions: 15,
                readout: '${_config.tailHoldSeconds.toStringAsFixed(1)} s',
                onChanged: (v) => setState(
                  () => _config = _config.copyWith(tailHoldSeconds: v),
                ),
              ),
            ],
          ),
          const SizedBox(height: AkSpacing.s3),
          Text(
            '版权提示：若作品引用了 PRTS 官方游戏美术或音频素材，成片仅限非商用同人二次创作与交流分享，请遵守原作版权规范。',
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.xs,
              color: c.fgMuted,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEncoderStatusBanner(AkSemantic c, bool ready) {
    if (_isAndroid) {
      return Container(
        padding: const EdgeInsets.all(AkSpacing.s3),
        decoration: BoxDecoration(
          color: c.successBg,
          border: Border.all(color: c.success),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.memory, size: 18, color: c.success),
            const SizedBox(width: AkSpacing.s2),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Android 系统硬件编码就绪 · H.264 + AAC',
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.md,
                      fontWeight: FontWeight.w700,
                      color: c.fg,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '直接调用系统 MediaCodec 与 MediaMuxer 离线合成，无需安装额外组件；导出期间请保持应用在前台。',
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.xs,
                      color: c.fgSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    if (_installingFfmpeg) {
      final prog = _installProgress;
      final fraction = (prog?.fraction ?? 0.0).clamp(0.0, 1.0);
      final percent = (fraction * 100).round();
      return Container(
        padding: const EdgeInsets.all(AkSpacing.s3),
        decoration: BoxDecoration(
          color: c.bgSurface2,
          border: Border.all(color: c.accent),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.downloading_outlined, size: 18, color: c.accent),
                const SizedBox(width: AkSpacing.s2),
                Expanded(
                  child: Text(
                    prog?.label ?? '正在下载 FFmpeg 组件…',
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.md,
                      fontWeight: FontWeight.w700,
                      color: c.fg,
                    ),
                  ),
                ),
                Text(
                  '$percent%',
                  style: AkTypography.tabular.copyWith(
                    fontSize: AkTypography.sm,
                    fontWeight: FontWeight.w700,
                    color: c.accent,
                  ),
                ),
                const SizedBox(width: AkSpacing.s2),
                AkButton(
                  variant: AkButtonVariant.danger,
                  size: AkControlSize.xs,
                  loading: _cancellingInstall,
                  onPressed: _cancellingInstall ? null : _cancelFfmpegInstall,
                  label: _cancellingInstall ? '取消中…' : '取消安装',
                ),
              ],
            ),
            const SizedBox(height: AkSpacing.s2),
            AkProgress(value: fraction, height: 6),
            const SizedBox(height: AkSpacing.s2),
            Text(
              prog?.detail.isNotEmpty == true
                  ? prog!.detail
                  : '正在从托管镜像拉取并校验 SHA-256，安装完成后即可直接导出视频。',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: AkTypography.xs,
                color: c.fgSecondary,
              ),
            ),
          ],
        ),
      );
    }

    final ffmpeg = _ffmpeg;
    final canAutoInstall = _installSpec != null;
    final isManaged =
        ffmpeg != null &&
        _managedFfmpegPath != null &&
        ffmpeg.executablePath.toLowerCase() ==
            _managedFfmpegPath!.toLowerCase();
    final borderColor = _detectingFfmpeg
        ? c.border
        : ready
        ? c.success
        : c.warning;
    final bgColor = _detectingFfmpeg
        ? c.bgSurface2
        : ready
        ? c.successBg
        : c.warningBg;

    final String title;
    final String detail;
    if (_detectingFfmpeg) {
      title = '正在检测本机 FFmpeg 编码环境…';
      detail = '将自动扫描应用内置组件、系统 PATH 与已保存路径';
    } else if (ffmpeg == null) {
      title = '未检测到 FFmpeg 编码组件';
      detail = canAutoInstall
          ? '点击「一键安装」自动下载并校验完整编码组件（${_installSpec!.displayLabel}，内置于应用目录，不修改系统环境），或手动指定已有 FFmpeg 路径。'
          : '请安装 FFmpeg 并加入系统 PATH，或点击右侧手动选择 ffmpeg 可执行文件。';
    } else if (!ready) {
      title = 'FFmpeg 缺少当前格式所需编码器';
      detail =
          '已找到 ${ffmpeg.executablePath}，但不支持 ${_config.format == VideoExportFormat.mp4 ? 'H.264' : 'VP9'} 编码，可一键下载完整组件或切换封装格式。';
    } else {
      title =
          'FFmpeg 就绪 · ${ffmpeg.selectVideoEncoder(_config) ?? ''}${isManaged ? '（应用内置）' : ''}';
      detail = '${ffmpeg.versionLine}\n路径：${ffmpeg.executablePath}';
    }

    return Container(
      padding: const EdgeInsets.all(AkSpacing.s3),
      decoration: BoxDecoration(
        color: bgColor,
        border: Border.all(color: borderColor),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            _detectingFfmpeg
                ? Icons.hourglass_top
                : ready
                ? Icons.check_circle_outline
                : Icons.warning_amber_outlined,
            size: 18,
            color: _detectingFfmpeg
                ? c.fgMuted
                : ready
                ? c.success
                : c.warning,
          ),
          const SizedBox(width: AkSpacing.s2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.md,
                    fontWeight: FontWeight.w700,
                    color: c.fg,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  detail,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.xs,
                    color: c.fgSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: AkSpacing.s2),
          Wrap(
            spacing: AkSpacing.s2,
            runSpacing: AkSpacing.s2,
            alignment: WrapAlignment.end,
            children: [
              if (!_detectingFfmpeg && !ready && canAutoInstall)
                AkButton(
                  variant: AkButtonVariant.primary,
                  size: AkControlSize.xs,
                  icon: Icons.download_outlined,
                  onPressed: _installFfmpeg,
                  label: ffmpeg == null ? '一键安装' : '下载完整组件',
                ),
              AkButton(
                variant: AkButtonVariant.standard,
                size: AkControlSize.xs,
                onPressed: _detectingFfmpeg ? null : _pickFfmpegPath,
                label: '指定路径',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDecisionsSection(AkSemantic c) {
    final groupByScene = _decisions.length > 10;
    final groups =
        <({int sceneIndex, String sceneTitle, List<StoryDecisionPrompt> items})>[];
    if (groupByScene) {
      final indexMap = <int, int>{};
      for (final prompt in _decisions) {
        final ctx = _decisionContexts[prompt.commandIndex];
        final sceneIdx = ctx?.sceneIndex ?? 0;
        final sceneTitle = ctx?.sceneTitle ?? '第 ${sceneIdx + 1} 幕';
        final existing = indexMap[sceneIdx];
        if (existing == null) {
          indexMap[sceneIdx] = groups.length;
          groups.add((
            sceneIndex: sceneIdx,
            sceneTitle: sceneTitle,
            items: [prompt],
          ));
        } else {
          groups[existing].items.add(prompt);
        }
      }
    }

    return AkAccordion(
      title: '分支路线设置（共 ${_decisions.length} 处）',
      subtitle: groupByScene
          ? '分支较多，已按幕分组折叠，请确认每处选项所走分支'
          : '视频按线性路径导出，请确认每处选项所走分支',
      initiallyExpanded: true,
      children: [
        Wrap(
          spacing: AkSpacing.s3,
          runSpacing: AkSpacing.s2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            AkSwitch(
              compact: true,
              value: _config.showChoicesUi,
              onChanged: (v) =>
                  setState(() => _config = _config.copyWith(showChoicesUi: v)),
              label: '在画面中停留展示选项并高亮所选项',
            ),
            AkButton(
              variant: AkButtonVariant.ghost,
              size: AkControlSize.xs,
              icon: Icons.restart_alt,
              onPressed: _resetDefaultChoices,
              label: '重置默认路线',
            ),
          ],
        ),
        const SizedBox(height: AkSpacing.s2),
        _sliderRow(
          c,
          label: '选项停留时长',
          value: _config.choiceHoldSeconds,
          min: 0.5,
          max: 3.0,
          divisions: 25,
          readout: '${_config.choiceHoldSeconds.toStringAsFixed(1)} s',
          onChanged: _config.showChoicesUi
              ? (v) => setState(
                  () => _config = _config.copyWith(choiceHoldSeconds: v),
                )
              : null,
        ),
        const SizedBox(height: AkSpacing.s3),
        if (groupByScene)
          for (var g = 0; g < groups.length; g++) ...[
            if (g > 0) const SizedBox(height: AkSpacing.s2),
            AkAccordion(
              key: ValueKey('decision-scene-${groups[g].sceneIndex}'),
              title: '${groups[g].sceneTitle}（${groups[g].items.length} 处）',
              initiallyExpanded: g == 0,
              children: [
                for (var i = 0; i < groups[g].items.length; i++)
                  _buildDecisionRow(c, i, groups[g].items[i]),
              ],
            ),
          ]
        else
          for (var i = 0; i < _decisions.length; i++)
            _buildDecisionRow(c, i, _decisions[i]),
      ],
    );
  }

  Widget _buildDecisionRow(
    AkSemantic c,
    int index,
    StoryDecisionPrompt prompt,
  ) {
    final selected =
        _config.choiceSelections[prompt.commandIndex] ??
        prompt.defaultChoiceValue;
    final ctx = _decisionContexts[prompt.commandIndex];
    final heading = ctx?.label ?? '分支 ${index + 1}';
    return Padding(
      padding: const EdgeInsets.only(bottom: AkSpacing.s2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            heading,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.xs,
              fontWeight: FontWeight.w600,
              color: c.fgSecondary,
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final choice in prompt.choices)
                AkButton(
                  size: AkControlSize.xs,
                  variant: choice.value == selected
                      ? AkButtonVariant.primary
                      : AkButtonVariant.standard,
                  onPressed: choice.disabled
                      ? null
                      : () {
                          final next = Map<int, String>.from(
                            _config.choiceSelections,
                          );
                          next[prompt.commandIndex] = choice.value;
                          setState(
                            () => _config = _config.copyWith(
                              choiceSelections: next,
                            ),
                          );
                        },
                  label: choice.label,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sliderRow(
    AkSemantic c, {
    required String label,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required String readout,
    required ValueChanged<double>? onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontFamily: AkTypography.sans,
            fontSize: AkTypography.xs,
            color: onChanged == null ? c.fgMuted : c.fgSecondary,
          ),
        ),
        AkSlider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          divisions: divisions,
          readout: readout,
          onChanged: onChanged,
        ),
      ],
    );
  }

  Widget _buildPreflightLoadingBody(AkSemantic c) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const AkSpinner(size: 18),
            const SizedBox(width: AkSpacing.s3),
            Expanded(
              child: Text(
                '正在执行纯逻辑预演（不渲染像素、不解码音频）…',
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.md,
                  fontWeight: FontWeight.w600,
                  color: c.fg,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: AkSpacing.s3),
        const AkProgress(value: null, height: 4),
        const SizedBox(height: AkSpacing.s2),
        Text(
          '正在统计预计成片时长、总帧数、体积、参考耗时，并扫描 [Video] 跳过指令与未缓存素材。',
          style: TextStyle(
            fontFamily: AkTypography.sans,
            fontSize: AkTypography.xs,
            color: c.fgMuted,
          ),
        ),
      ],
    );
  }

  Widget _buildPreflightBody(AkSemantic c) {
    final report = _preflightReport;
    if (report == null) return const SizedBox.shrink();
    final selectedSpecs = _buildSelectedConfigs()
        .map((cfg) => VideoExportPresetSpec.of(cfg.preset))
        .toList(growable: false);

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_isAndroid) ...[
            const AkNotice(
              text: 'Android 前台约束：编码期间请勿切到后台或锁屏，否则可能被系统终止。',
              tone: AkNoticeTone.warning,
            ),
            const SizedBox(height: AkSpacing.s3),
          ],
          if (report.truncatedByLimit) ...[
            AkNotice(
              text:
                  '触发时长截断上限：预计演出达到 ${report.maxDurationSeconds.round()} 秒（${(report.maxDurationSeconds / 60).round()} 分钟），超出部分将被自动截断。',
              tone: AkNoticeTone.danger,
            ),
            const SizedBox(height: AkSpacing.s3),
          ],
          if (report.hasMissingAssets) ...[
            AkNotice(
              text:
                  '检测到 ${report.missingAssets.length} 项缺失或未缓存素材。离线导出时这些素材会被跳过，建议先定位修复或联网缓存。',
              tone: AkNoticeTone.warning,
            ),
            const SizedBox(height: AkSpacing.s3),
          ] else if (!report.hasRisks) ...[
            const AkNotice(
              text: '前置预检通过：未发现缺失素材、[Video] 跳过指令或时长截断风险。',
              tone: AkNoticeTone.success,
            ),
            const SizedBox(height: AkSpacing.s3),
          ],
          _sectionLabel(c, '预估成片指标'),
          const SizedBox(height: AkSpacing.s2),
          Wrap(
            spacing: AkSpacing.s2,
            runSpacing: AkSpacing.s2,
            children: [
              _MetricBox(
                label: '预计总时长',
                value: _formatDuration(report.durationSeconds),
              ),
              _MetricBox(label: '预计总帧数', value: '${report.totalFrames} 帧'),
              _MetricBox(
                label: selectedSpecs.length > 1 ? '合计预估体积' : '粗略预估体积',
                value: _formatBytes(report.estimatedBytes),
              ),
              _MetricBox(
                label: '参考耗时',
                value: _formatDuration(report.estimatedRenderSeconds),
              ),
            ],
          ),
          if (selectedSpecs.length > 1) ...[
            const SizedBox(height: AkSpacing.s2),
            Wrap(
              spacing: AkSpacing.s2,
              runSpacing: AkSpacing.s2,
              children: [
                for (final spec in selectedSpecs)
                  AkTag(
                    '${spec.title} · 约 ${_formatBytes(report.estimatedBytesByPreset[spec.preset] ?? 0)}',
                    tone: AkTagTone.subtle,
                  ),
              ],
            ),
          ],
          if (report.skippedVideos.isNotEmpty) ...[
            const SizedBox(height: AkSpacing.s3),
            AkAccordion(
              title: '将被跳过的 [Video] 指令（${report.skippedVideos.length} 处）',
              subtitle: '离线导出暂不支持内嵌视频播放，将跳过后继续渲染',
              initiallyExpanded: true,
              children: [
                for (final item in report.skippedVideos)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      '• ${item.locationLabel}（第 ${item.line} 行）：${item.resourceKey}',
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.xs,
                        color: c.fgSecondary,
                      ),
                    ),
                  ),
              ],
            ),
          ],
          if (report.missingAssets.isNotEmpty) ...[
            const SizedBox(height: AkSpacing.s3),
            AkAccordion(
              title: '未缓存或缺失素材（${report.missingAssets.length} 项）',
              subtitle: '可点击下方「去定位修复」跳转到首个问题指令',
              initiallyExpanded: true,
              children: [
                for (final asset in report.missingAssets)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      '• [${asset.kind}] ${asset.resourceKey} · ${asset.reason}（${asset.locationLabel}）',
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.xs,
                        color: c.fgSecondary,
                      ),
                    ),
                  ),
              ],
            ),
          ],
          if (report.decisionSummary.isNotEmpty) ...[
            const SizedBox(height: AkSpacing.s3),
            AkAccordion(
              title: '已选分支路线摘要（${report.decisionSummary.length} 处）',
              initiallyExpanded: report.decisionSummary.length <= 6,
              children: [
                for (final line in report.decisionSummary)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      '• $line',
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.xs,
                        color: c.fgSecondary,
                      ),
                    ),
                  ),
              ],
            ),
          ],
          if (report.warnings.isNotEmpty) ...[
            const SizedBox(height: AkSpacing.s3),
            AkAccordion(
              title: '其他提示（${report.warnings.length} 条）',
              initiallyExpanded: false,
              children: [
                for (final w in report.warnings)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      '• $w',
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.xs,
                        color: c.fgSecondary,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBatchCompletedBody(
    AkSemantic c,
    VideoExportBatchResult batch,
  ) {
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(AkSpacing.s3),
            decoration: BoxDecoration(
              color: c.successBg,
              border: Border.all(color: c.success),
            ),
            child: Row(
              children: [
                Icon(Icons.check_circle_outline, color: c.success, size: 22),
                const SizedBox(width: AkSpacing.s2),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '已批量导出 ${batch.items.length} 个视频文件',
                        style: TextStyle(
                          fontFamily: AkTypography.sans,
                          fontSize: AkTypography.md,
                          fontWeight: FontWeight.w700,
                          color: c.fg,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '输出目录：${batch.outputDirectory}（合计 ${_formatBytes(batch.totalBytes)}）',
                        style: TextStyle(
                          fontFamily: AkTypography.sans,
                          fontSize: AkTypography.xs,
                          color: c.fgSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AkSpacing.s3),
          for (final item in batch.items)
            Container(
              margin: const EdgeInsets.only(bottom: AkSpacing.s2),
              padding: const EdgeInsets.all(AkSpacing.s2),
              decoration: BoxDecoration(
                color: c.bgSurface2,
                border: Border.all(color: c.border),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.presetTitle.isNotEmpty
                              ? item.presetTitle
                              : item.outputPath,
                          style: TextStyle(
                            fontFamily: AkTypography.sans,
                            fontSize: AkTypography.sm,
                            fontWeight: FontWeight.w700,
                            color: c.fg,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${item.outputPath} · ${_formatBytes(item.fileBytes)} · ${item.encoderUsed}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: AkTypography.sans,
                            fontSize: AkTypography.xs,
                            color: c.fgSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AkSpacing.s2),
                  AkButton(
                    size: AkControlSize.xs,
                    variant: AkButtonVariant.standard,
                    icon: Icons.play_circle_outline,
                    onPressed: () => _openInSystemPlayer(item),
                    label: '播放',
                  ),
                ],
              ),
            ),
          if (batch.warnings.isNotEmpty) ...[
            const SizedBox(height: AkSpacing.s2),
            AkAccordion(
              title: '导出提示（${batch.warnings.length} 条）',
              children: [
                for (final w in batch.warnings)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      '• $w',
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.xs,
                        color: c.fgSecondary,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildProgressBody(AkSemantic c) {
    final p = _progress;
    final fraction = (p?.fraction ?? 0.0).clamp(0.0, 1.0);
    final pct = '${(fraction * 100).toStringAsFixed(0)}%';
    final reuseRatio = p != null && p.renderedFrames > 0
        ? (p.staticFramesReused * 100 / p.renderedFrames).round()
        : 0;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (p != null) ...[
              AkTag(
                '步骤 ${p.stepIndex}/${p.totalSteps}',
                tone: AkTagTone.accentSoft,
              ),
              const SizedBox(width: AkSpacing.s2),
            ],
            if (p != null && p.totalPresets > 1) ...[
              AkTag(
                '预设 ${p.presetIndex}/${p.totalPresets}',
                tone: AkTagTone.subtle,
              ),
              const SizedBox(width: AkSpacing.s2),
            ],
            Expanded(
              child: Text(
                _cancelling ? '正在中止导出并清理临时文件…' : (p?.label ?? '正在导出…'),
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.md,
                  fontWeight: FontWeight.w600,
                  color: c.fg,
                ),
              ),
            ),
            Text(
              pct,
              style: AkTypography.tabular.copyWith(
                fontSize: AkTypography.md,
                fontWeight: FontWeight.w700,
                color: c.accent,
              ),
            ),
          ],
        ),
        if (p != null && p.detail.isNotEmpty && !_cancelling) ...[
          const SizedBox(height: 4),
          Text(
            p.detail,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.xs,
              color: c.fgSecondary,
            ),
          ),
        ],
        const SizedBox(height: AkSpacing.s3),
        AkProgress(value: fraction, height: 6),
        const SizedBox(height: AkSpacing.s3),
        Wrap(
          spacing: AkSpacing.s2,
          runSpacing: AkSpacing.s2,
          children: [
            AkTag(
              _isBatchMode
                  ? '批量 ${_selectedPresets.length} 个预设'
                  : '${_config.width}×${_config.height} · ${_config.fps}fps · ${_config.format.name.toUpperCase()}',
              tone: AkTagTone.subtle,
            ),
            if (p != null && p.encodingFps > 0.1)
              AkTag(
                '速率 ${p.encodingFps.toStringAsFixed(1)} fps',
                tone: AkTagTone.accentSoft,
              ),
            if (p != null && p.renderedFrames > 0)
              AkTag('静止帧复用 $reuseRatio%', tone: AkTagTone.subtle),
            if (p?.estimatedRemaining != null)
              AkTag(
                '预计剩余 ${_formatRemaining(p!.estimatedRemaining!)}',
                tone: AkTagTone.subtle,
              ),
          ],
        ),
        const SizedBox(height: AkSpacing.s3),
        Text(
          _isAndroid
              ? '离屏渲染与编码期间请保持应用在前台，随时可点击下方取消。'
              : '可点击「最小化到后台」继续编辑其他内容；取消时会自动终止全部编码进程并清理半成品文件。',
          style: TextStyle(
            fontFamily: AkTypography.sans,
            fontSize: AkTypography.xs,
            color: c.fgMuted,
          ),
        ),
      ],
    );
  }

  Widget _buildCompletedBody(AkSemantic c, VideoExportResult res) {
    final reuseRatio = res.totalFrames > 0
        ? (res.staticFramesReused * 100 / res.totalFrames).round()
        : 0;
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(AkSpacing.s3),
            decoration: BoxDecoration(
              color: c.successBg,
              border: Border.all(color: c.success),
            ),
            child: Row(
              children: [
                Icon(Icons.check_circle_outline, color: c.success, size: 22),
                const SizedBox(width: AkSpacing.s2),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '视频导出完成，可直接上传至发布平台',
                        style: TextStyle(
                          fontFamily: AkTypography.sans,
                          fontSize: AkTypography.md,
                          fontWeight: FontWeight.w700,
                          color: c.fg,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _savedGalleryLocation != null
                            ? '已保存到相册：$_savedGalleryLocation'
                            : _isAndroid
                            ? '点击下方「保存到相册」或「分享视频」直接发布到小红书 / B 站'
                            : res.outputPath,
                        style: TextStyle(
                          fontFamily: AkTypography.sans,
                          fontSize: AkTypography.xs,
                          color: c.fgSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: AkSpacing.s2),
            AkNotice(text: _error!, tone: AkNoticeTone.danger),
          ],
          const SizedBox(height: AkSpacing.s3),
          Wrap(
            spacing: AkSpacing.s2,
            runSpacing: AkSpacing.s2,
            children: [
              AkTag('时长 ${_formatDuration(res.durationSeconds)}'),
              AkTag('大小 ${_formatBytes(res.fileBytes)}'),
              AkTag('总帧数 ${res.totalFrames}'),
              AkTag('编码器 ${res.encoderUsed}', tone: AkTagTone.accentSoft),
              AkTag('静止帧复用 $reuseRatio%'),
            ],
          ),
          if (res.warnings.isNotEmpty) ...[
            const SizedBox(height: AkSpacing.s3),
            AkAccordion(
              title: '导出提示（${res.warnings.length} 条）',
              children: [
                for (final w in res.warnings)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      '• $w',
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.xs,
                        color: c.fgSecondary,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _sectionLabel(AkSemantic c, String text) => Text(
    text,
    style: TextStyle(
      fontFamily: AkTypography.sans,
      fontSize: AkTypography.sm,
      fontWeight: FontWeight.w700,
      color: c.fg,
    ),
  );
}

class _MetricBox extends StatelessWidget {
  const _MetricBox({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return Container(
      constraints: const BoxConstraints(minWidth: 120),
      padding: const EdgeInsets.symmetric(
        horizontal: AkSpacing.s3,
        vertical: AkSpacing.s2,
      ),
      decoration: BoxDecoration(
        color: c.bgSurface2,
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.overline,
              color: c.fgMuted,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: AkTypography.tabular.copyWith(
              fontSize: AkTypography.md,
              fontWeight: FontWeight.w700,
              color: c.fg,
            ),
          ),
        ],
      ),
    );
  }
}

class _CompositionPreviewCard extends StatelessWidget {
  const _CompositionPreviewCard({
    required this.projectTitle,
    required this.headerSubtitle,
    required this.layout,
    required this.showFanmadeNotice,
    required this.targets,
    required this.activeIndex,
    required this.previewState,
    required this.catalog,
    required this.loading,
    required this.onSelectTarget,
  });

  final String projectTitle;
  final String headerSubtitle;
  final VideoCanvasLayout layout;
  final bool showFanmadeNotice;
  final List<VideoExportPreviewFrameTarget> targets;
  final int activeIndex;
  final StageState? previewState;
  final MediaCatalog catalog;
  final bool loading;
  final ValueChanged<int> onSelectTarget;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final aspect = switch (layout) {
      VideoCanvasLayout.landscape16x9 => 16 / 9,
      VideoCanvasLayout.portrait9x16 => 9 / 16,
      VideoCanvasLayout.portrait3x4 => 3 / 4,
    };
    final layoutLabel = switch (layout) {
      VideoCanvasLayout.landscape16x9 => '16:9 横屏构图',
      VideoCanvasLayout.portrait9x16 => '9:16 竖屏构图',
      VideoCanvasLayout.portrait3x4 => '3:4 卡片构图',
    };
    final note = resolveVideoExportCompositionHint(layout);

    return Container(
      key: const ValueKey('video-export-composition-preview'),
      padding: const EdgeInsets.all(AkSpacing.s2),
      decoration: BoxDecoration(
        color: c.bgSurface2,
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '实时构图预览',
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.xs,
                    fontWeight: FontWeight.w700,
                    color: c.fg,
                  ),
                ),
              ),
              AkTag(layoutLabel, tone: AkTagTone.accentSoft),
            ],
          ),
          const SizedBox(height: AkSpacing.s2),
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 200),
              child: AspectRatio(
                aspectRatio: aspect,
                child: Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFF0A0C10),
                    border: Border.all(color: c.borderStrong),
                  ),
                  clipBehavior: Clip.hardEdge,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      CustomPaint(
                        painter: _StageCompositionPainter(
                          state: previewState ?? StageState(),
                          catalog: catalog,
                          layout: layout,
                          headerTitle: projectTitle,
                          headerSubtitle: headerSubtitle,
                          showFanmadeNotice: showFanmadeNotice,
                        ),
                      ),
                      if (loading)
                        const Align(
                          alignment: Alignment.topRight,
                          child: Padding(
                            padding: EdgeInsets.all(6),
                            child: AkSpinner(size: 12),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (targets.length > 1) ...[
            const SizedBox(height: AkSpacing.s2),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (var i = 0; i < targets.length; i++)
                  AkChip(
                    label: targets[i].label,
                    selected: i == activeIndex,
                    onTap: () => onSelectTarget(i),
                  ),
              ],
            ),
          ],
          if (note != null) ...[
            const SizedBox(height: AkSpacing.s2),
            AkNotice(text: note, tone: AkNoticeTone.info),
          ],
        ],
      ),
    );
  }
}

/// 轻量级实时构图预览画笔：直接复用 [StageFramePainter.paintStageFrame] 在预览画布内渲染。
class _StageCompositionPainter extends CustomPainter {
  const _StageCompositionPainter({
    required this.state,
    required this.catalog,
    required this.layout,
    required this.headerTitle,
    required this.headerSubtitle,
    required this.showFanmadeNotice,
  });

  final StageState state;
  final MediaCatalog catalog;
  final VideoCanvasLayout layout;
  final String headerTitle;
  final String headerSubtitle;
  final bool showFanmadeNotice;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    canvas.drawRect(
      Rect.fromLTWH(0, 0, w, h),
      Paint()..color = const Color(0xFF0A0C10),
    );

    final painter = StageFramePainter(
      catalog: catalog,
      textures: const {},
      fontFamily: AkTypography.sans,
    );

    if (layout == VideoCanvasLayout.landscape16x9) {
      canvas.save();
      canvas.scale(w / StoryStageLayout.width, h / StoryStageLayout.height);
      painter.paintStageFrame(canvas, state, showDialogue: true);
      canvas.restore();
    } else {
      // 上下氛围延伸渐变底（模拟高斯模糊氛围边，零 CPU readback）。
      canvas.drawRect(
        Rect.fromLTWH(0, 0, w, h),
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color(0xFF151C26),
              Color(0xFF202A38),
              Color(0xFF0B0E14),
            ],
            stops: [0.0, 0.45, 1.0],
          ).createShader(Rect.fromLTWH(0, 0, w, h)),
      );
      final stageH = w * 9 / 16;
      final stageTop = layout == VideoCanvasLayout.portrait9x16
          ? (h - stageH) * 0.44
          : (h - stageH) * 0.50;
      final stageRect = Rect.fromLTWH(0, stageTop, w, stageH);

      canvas.save();
      canvas.translate(0, stageTop);
      canvas.scale(w / StoryStageLayout.width, stageH / StoryStageLayout.height);
      painter.paintStageFrame(canvas, state, showDialogue: true);
      canvas.restore();

      final borderPaint = Paint()
        ..color = const Color(0x55FFFFFF)
        ..strokeWidth = 1;
      canvas.drawLine(
        Offset(0, stageRect.top),
        Offset(w, stageRect.top),
        borderPaint,
      );
      canvas.drawLine(
        Offset(0, stageRect.bottom),
        Offset(w, stageRect.bottom),
        borderPaint,
      );

      if (headerTitle.trim().isNotEmpty || headerSubtitle.trim().isNotEmpty) {
        final padX = w * 0.08;
        final text = TextPainter(
          text: TextSpan(
            text: headerSubtitle.trim().isNotEmpty
                ? '${headerTitle.trim()}\n${headerSubtitle.trim()}'
                : headerTitle.trim(),
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: (w * 0.065).clamp(7.0, 13.0),
              fontWeight: FontWeight.w700,
              color: const Color(0xE6F4F7FB),
              height: 1.25,
            ),
          ),
          maxLines: 2,
          ellipsis: '…',
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: w - padX * 2);
        final top = math.max(4.0, stageTop - text.height - 8);
        canvas.drawRect(
          Rect.fromLTWH(padX - 4, top, 2, text.height),
          Paint()..color = const Color(0xFF00B4F0),
        );
        text.paint(canvas, Offset(padX, top));
        text.dispose();
      }
    }

    if (showFanmadeNotice) {
      final notice = TextPainter(
        text: TextSpan(
          text: '同人二创演出',
          style: TextStyle(
            fontFamily: AkTypography.sans,
            fontSize: (w * 0.04).clamp(6.0, 10.0),
            fontWeight: FontWeight.w600,
            color: const Color(0xD9E6EDF5),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      notice.paint(
        canvas,
        Offset(w - notice.width - 5, h - notice.height - 4),
      );
      notice.dispose();
    }
  }

  @override
  bool shouldRepaint(covariant _StageCompositionPainter oldDelegate) {
    return oldDelegate.state != state ||
        oldDelegate.layout != layout ||
        oldDelegate.headerTitle != headerTitle ||
        oldDelegate.headerSubtitle != headerSubtitle ||
        oldDelegate.showFanmadeNotice != showFanmadeNotice;
  }
}

class _PresetCard extends StatefulWidget {
  const _PresetCard({
    required this.width,
    required this.spec,
    required this.isPrimary,
    required this.checked,
    required this.multiSelect,
    required this.onTap,
    this.onToggleChecked,
  });

  final double width;
  final VideoExportPresetSpec spec;
  final bool isPrimary;
  final bool checked;
  final bool multiSelect;
  final VoidCallback onTap;
  final ValueChanged<bool>? onToggleChecked;

  @override
  State<_PresetCard> createState() => _PresetCardState();
}

class _PresetCardState extends State<_PresetCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final selected = widget.isPrimary || widget.checked;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          width: widget.width,
          padding: const EdgeInsets.all(AkSpacing.s2),
          decoration: BoxDecoration(
            color: widget.isPrimary
                ? c.accentSubtle
                : widget.checked
                ? c.bgSurface2
                : _hovered
                ? c.bgHover
                : c.bgSurface2,
            border: Border.all(
              color: widget.isPrimary
                  ? c.accent
                  : widget.checked
                  ? c.borderStrong
                  : c.border,
              width: widget.isPrimary ? 1.5 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  if (widget.multiSelect) ...[
                    AkCheckbox(
                      key: ValueKey('preset-check-${widget.spec.preset.name}'),
                      value: widget.checked,
                      semanticLabel: '勾选预设 ${widget.spec.title}',
                      onChanged: widget.onToggleChecked == null
                          ? null
                          : (v) => widget.onToggleChecked!(v ?? false),
                    ),
                    const SizedBox(width: 2),
                  ],
                  Expanded(
                    child: Text(
                      widget.spec.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.sm,
                        fontWeight: FontWeight.w700,
                        color: selected ? c.accent : c.fg,
                      ),
                    ),
                  ),
                  AkTag(
                    widget.spec.format.name.toUpperCase(),
                    tone: widget.isPrimary ? AkTagTone.accent : AkTagTone.subtle,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                widget.spec.subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.overline,
                  color: c.fgSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

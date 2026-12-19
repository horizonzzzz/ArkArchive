import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/asset_package.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/ui/stage_frame_painter.dart';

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

/// 视频导出配置与进度弹窗（桌面端支持 MP4 / WebM，Android 端通过系统硬件编码导出 MP4）。
class VideoExportDialog extends StatefulWidget {
  const VideoExportDialog({
    super.key,
    required this.project,
    required this.resources,
    required this.store,
    required this.settings,
    required this.sceneIndex,
    required this.beatIndex,
    @visibleForTesting this.initialResult,
    @visibleForTesting this.initialFfmpegInstallError,
    @visibleForTesting this.autoDetectFfmpeg = true,
  });

  final EditorProject project;
  final EditorPreviewResources resources;
  final AssetStore store;
  final PlaybackSettings settings;
  final int sceneIndex;
  final int beatIndex;
  final VideoExportResult? initialResult;
  final String? initialFfmpegInstallError;
  final bool autoDetectFfmpeg;

  @override
  State<VideoExportDialog> createState() => _VideoExportDialogState();
}

class _VideoExportDialogState extends State<VideoExportDialog> {
  final bool _isAndroid = isAndroidVideoExportSupported;

  late VideoExportConfig _config;
  late final CompiledProject _compiled;
  List<StoryDecisionPrompt> _decisions = const [];
  Map<int, StoryDecisionContext> _decisionContexts = const {};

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

  bool _exporting = false;
  bool _cancelling = false;
  VideoExportCancelToken? _cancelToken;
  VideoExportProgress? _progress;
  VideoExportResult? _result;
  String? _error;
  String? _crfHint;

  bool _savingGallery = false;
  String? _savedGalleryLocation;

  @override
  void initState() {
    super.initState();
    _compiled = widget.project.compile();
    _customFfmpegPath = widget.settings.editorFfmpegPath;
    _config = VideoExportConfig.fromPreset(
      VideoExportPreset.bilibili1080p,
      scope: VideoExportScope.full,
      masterVolume: widget.settings.master,
      bgmVolume: widget.settings.bgm,
      sfxVolume: widget.settings.sfx,
      typingMs: widget.settings.typingMs,
      autoWaitSeconds: widget.settings.autoDelay,
    );
    _result = widget.initialResult;
    if (widget.initialFfmpegInstallError != null &&
        widget.initialFfmpegInstallError!.isNotEmpty) {
      _ffmpegInstallRawDetail = widget.initialFfmpegInstallError;
      _ffmpegInstallError = describeFfmpegInstallFailure(
        widget.initialFfmpegInstallError!,
      );
    }
    _refreshDecisions();
    if (!_isAndroid) {
      _installSpec = FfmpegInstaller.currentHostSpec();
      if (widget.autoDetectFfmpeg && _result == null) {
        _detectingFfmpeg = true;
        unawaited(_detectFfmpeg());
      }
    }
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    _installCancelToken?.cancel();
    super.dispose();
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

  void _applyPreset(VideoExportPreset preset) {
    final spec = VideoExportPresetSpec.of(preset);
    setState(() {
      _crfHint = null;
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

  Future<void> _startExport() async {
    if (_exporting) return;
    if (!_isAndroid && _ffmpeg == null) return;

    final outputPath = await DesktopVideoExporter.pickOutputPath(
      widget.project.title,
      _config.format,
    );
    if (outputPath == null || !mounted) return;

    final token = VideoExportCancelToken();
    setState(() {
      _exporting = true;
      _cancelling = false;
      _cancelToken = token;
      _result = null;
      _savedGalleryLocation = null;
      _error = null;
      _progress = const VideoExportProgress(
        phase: VideoExportPhase.preparing,
        stepIndex: 1,
        totalSteps: 4,
        label: '正在准备导出环境…',
        detail: '初始化舞台与素材队列',
        fraction: 0.01,
      );
    });

    try {
      final res = await DesktopVideoExporter.export(
        project: widget.project,
        resources: widget.resources,
        store: widget.store,
        settings: widget.settings,
        config: _config,
        ffmpeg: _ffmpeg,
        outputPath: outputPath,
        sceneIndex: widget.sceneIndex,
        beatIndex: widget.beatIndex,
        cancelToken: token,
        onProgress: (progress) {
          if (!mounted) return;
          setState(() => _progress = progress);
        },
      );
      if (!mounted) return;
      setState(() {
        _exporting = false;
        _cancelling = false;
        _result = res;
      });
    } on VideoExportCancelledException {
      if (!mounted) return;
      setState(() {
        _exporting = false;
        _cancelling = false;
        _progress = const VideoExportProgress(
          phase: VideoExportPhase.cancelled,
          label: '已取消导出并清理临时文件',
          fraction: 0,
        );
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _exporting = false;
        _cancelling = false;
        _error = e.toString().replaceFirst(RegExp(r'^FormatException:\s*'), '');
      });
    } finally {
      _cancelToken = null;
    }
  }

  void _cancelExport() {
    if (_cancelling) return;
    setState(() => _cancelling = true);
    _cancelToken?.cancel();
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
    final ready =
        _isAndroid ||
        (!_detectingFfmpeg &&
            !_installingFfmpeg &&
            ffmpeg != null &&
            (_config.format == VideoExportFormat.mp4
                ? ffmpeg.supportsMp4
                : ffmpeg.supportsWebm));

    return AkDialog(
      title: _isAndroid ? '导出视频（MP4）' : '导出视频（MP4 / WebM）',
      subtitle: _isAndroid
          ? '系统硬件加速渲染与多轨混音 · 导出后可存相册或直发 B 站 / 小红书'
          : '离屏逐帧渲染与多轨混音 · 适配 B 站与小红书直接发布',
      size: AkDialogSize.lg,
      showCloseButton: !_exporting && !_installingFfmpeg,
      content: _exporting
          ? _buildProgressBody(c)
          : _result != null
          ? _buildCompletedBody(c, _result!)
          : _buildConfigBody(c, ready),
      actions: _buildActions(ready),
    );
  }

  List<Widget> _buildActions(bool ready) {
    if (_exporting) {
      return [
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
    if (_result != null) {
      final res = _result!;
      if (_isAndroid) {
        return [
          AkButton(
            variant: AkButtonVariant.ghost,
            size: AkControlSize.sm,
            onPressed: () => setState(() => _result = null),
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
          onPressed: () => setState(() => _result = null),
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
      AkButton(
        variant: AkButtonVariant.primary,
        size: AkControlSize.sm,
        icon: Icons.movie_creation_outlined,
        onPressed: ready ? _startExport : null,
        label: _isAndroid ? '开始导出 MP4' : '选择保存位置并导出',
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
            AkNotice(text: _error!, tone: AkNoticeTone.danger),
          ],
          const SizedBox(height: AkSpacing.s4),
          _sectionLabel(c, '发布平台预设'),
          const SizedBox(height: AkSpacing.s2),
          LayoutBuilder(
            builder: (context, constraints) {
              const spacing = AkSpacing.s2;
              final available = constraints.maxWidth.isFinite
                  ? constraints.maxWidth
                  : 600.0;
              final cardWidth = available < 440
                  ? (available - spacing) / 2
                  : 204.0;
              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: [
                  for (final spec in presets)
                    _PresetCard(
                      width: cardWidth,
                      spec: spec,
                      selected: _config.preset == spec.preset,
                      onTap: () => _applyPreset(spec.preset),
                    ),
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
              '${_config.width}×${_config.height} · ${_config.fps}fps · ${_config.format.name.toUpperCase()}',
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
              : '离屏逐帧渲染期间可随时取消，取消后会自动终止编码进程并清理临时文件。',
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

class _PresetCard extends StatefulWidget {
  const _PresetCard({
    required this.width,
    required this.spec,
    required this.selected,
    required this.onTap,
  });

  final double width;
  final VideoExportPresetSpec spec;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_PresetCard> createState() => _PresetCardState();
}

class _PresetCardState extends State<_PresetCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final selected = widget.selected;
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
            color: selected
                ? c.accentSubtle
                : _hovered
                ? c.bgHover
                : c.bgSurface2,
            border: Border.all(
              color: selected ? c.accent : c.border,
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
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
                    tone: selected ? AkTagTone.accent : AkTagTone.subtle,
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

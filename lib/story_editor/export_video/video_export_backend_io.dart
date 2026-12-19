import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'package:arknights_story_player/app/update/app_update.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/asset_package.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/runtime/story_audio.dart';
import 'package:arknights_story_player/story_player/runtime/story_engine.dart';
import 'package:arknights_story_player/story_player/script.dart';
import 'package:arknights_story_player/story_player/ui/stage_frame_painter.dart';

import 'audio_timeline_recorder.dart';
import 'ffmpeg_installer.dart';
import 'offline_audio_mixer.dart';
import 'video_export_args.dart';
import 'video_export_config.dart';

export 'ffmpeg_installer.dart';

/// Windows、macOS 与 Linux 桌面端通过外部 FFmpeg 管道导出 MP4 / WebM。
bool get isDesktopVideoExportSupported =>
    Platform.isWindows || Platform.isMacOS || Platform.isLinux;

/// Android 端通过系统原生 MediaCodec + MediaMuxer 硬件编码导出 MP4。
bool get isAndroidVideoExportSupported => Platform.isAndroid;

/// 当前平台是否支持视频导出。
bool get isVideoExportSupported =>
    isDesktopVideoExportSupported || isAndroidVideoExportSupported;

const _androidVideoChannel = MethodChannel('story_editor/video_export');

/// 探测本机 FFmpeg 可执行文件及支持的编码器列表（仅桌面端使用）。
class FfmpegLocator {
  /// 应用内一键安装 FFmpeg 的托管可执行文件路径；在无 path_provider 绑定的纯单测中安全返回 null。
  static Future<String?> managedExecutablePath() async {
    if (!isDesktopVideoExportSupported) return null;
    try {
      final supportDir = await getApplicationSupportDirectory();
      final sep = Platform.pathSeparator;
      final exeName = Platform.isWindows ? 'ffmpeg.exe' : 'ffmpeg';
      return '${supportDir.path}${sep}tools${sep}ffmpeg$sep$exeName';
    } catch (_) {
      return null;
    }
  }

  /// 依次检测：[customPath]、应用内置托管目录、系统 PATH 与桌面常见安装目录。
  static Future<FfmpegEnvironment?> detect({String? customPath}) async {
    if (!isDesktopVideoExportSupported) return null;

    final candidates = <String>[];
    final trimmedCustom = customPath?.trim() ?? '';
    if (trimmedCustom.isNotEmpty) {
      candidates.add(trimmedCustom);
    }

    final managed = await managedExecutablePath();
    if (managed != null &&
        await File(managed).exists() &&
        !candidates.contains(managed)) {
      candidates.add(managed);
    }

    final fromPath = await _findInSystemPath();
    if (fromPath != null && !candidates.contains(fromPath)) {
      candidates.add(fromPath);
    }

    if (Platform.isMacOS) {
      for (final path in const [
        '/opt/homebrew/bin/ffmpeg',
        '/usr/local/bin/ffmpeg',
      ]) {
        if (!candidates.contains(path)) candidates.add(path);
      }
    } else if (Platform.isLinux) {
      for (final path in const ['/usr/bin/ffmpeg', '/usr/local/bin/ffmpeg']) {
        if (!candidates.contains(path)) candidates.add(path);
      }
    }

    for (final candidate in candidates) {
      final env = await probeExecutable(candidate);
      if (env != null) return env;
    }
    return null;
  }

  /// 校验单个 FFmpeg 路径并解析版本行与可用编码器集合。
  static Future<FfmpegEnvironment?> probeExecutable(String path) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return null;
    try {
      final versionResult = await Process.run(trimmed, const [
        '-version',
      ], runInShell: false);
      if (versionResult.exitCode != 0) return null;
      final versionOut = versionResult.stdout.toString().trim();
      final versionLine = versionOut.isEmpty
          ? 'ffmpeg'
          : const LineSplitter().convert(versionOut).first.trim();

      final encoderResult = await Process.run(trimmed, const [
        '-hide_banner',
        '-encoders',
      ], runInShell: false);
      final encoders = <String>{};
      if (encoderResult.exitCode == 0) {
        // FFmpeg -encoders 每行前缀为 6 位能力标志（第 1 位 V/A/S，后 5 位如 F/S/X/B/D/.）。
        final pattern = RegExp(r'^\s*[VAS][A-Z\.]{5}\s+([a-zA-Z0-9_-]+)\s+');
        for (final line in const LineSplitter().convert(
          encoderResult.stdout.toString(),
        )) {
          final match = pattern.firstMatch(line);
          if (match != null) {
            encoders.add(match.group(1)!);
          }
        }
      }
      return FfmpegEnvironment(
        executablePath: trimmed,
        versionLine: versionLine,
        encoders: encoders,
      );
    } on ProcessException {
      return null;
    } on IOException {
      return null;
    }
  }

  /// 打开系统文件选择器，允许用户手动指定本地 FFmpeg 可执行文件。
  static Future<String?> pickExecutable() async {
    if (!isDesktopVideoExportSupported) return null;
    final group = Platform.isWindows
        ? const XTypeGroup(label: 'FFmpeg 可执行文件', extensions: ['exe'])
        : const XTypeGroup(label: 'FFmpeg 可执行文件');
    final file = await openFile(
      acceptedTypeGroups: [group],
      confirmButtonText: '选择 FFmpeg',
    );
    return file?.path;
  }

  static Future<String?> _findInSystemPath() async {
    try {
      final command = Platform.isWindows ? 'where.exe' : 'which';
      final result = await Process.run(command, const [
        'ffmpeg',
      ], runInShell: false);
      if (result.exitCode != 0) return null;
      for (final raw in const LineSplitter().convert(
        result.stdout.toString(),
      )) {
        final line = raw.trim();
        if (line.isNotEmpty && await File(line).exists()) {
          return line;
        }
      }
    } on ProcessException {
      return null;
    } on IOException {
      return null;
    }
    return null;
  }
}

/// 跨桌面端（FFmpeg）与 Android（MediaCodec + MediaMuxer）的统一离屏视频导出器。
class DesktopVideoExporter {
  /// 桌面端打开保存对话框；Android 端直接分配应用缓存导出路径（完成后可存相册或分享）。
  static Future<String?> pickOutputPath(
    String suggestedTitle,
    VideoExportFormat format,
  ) async {
    final ext = format == VideoExportFormat.mp4 ? 'mp4' : 'webm';
    final baseName = sanitizeFileName(suggestedTitle);
    if (isAndroidVideoExportSupported) {
      final cacheDir = await getTemporaryDirectory();
      final exportDir = Directory('${cacheDir.path}/video_exports');
      if (!await exportDir.exists()) {
        await exportDir.create(recursive: true);
      }
      final stamp = DateTime.now().millisecondsSinceEpoch;
      return '${exportDir.path}/${baseName}_$stamp.mp4';
    }
    if (!isDesktopVideoExportSupported) return null;
    final label = format == VideoExportFormat.mp4
        ? 'MP4 视频 (*.mp4)'
        : 'WebM 视频 (*.webm)';
    final location = await getSaveLocation(
      suggestedName: '$baseName.$ext',
      acceptedTypeGroups: [
        XTypeGroup(label: label, extensions: [ext]),
      ],
    );
    if (location == null) return null;
    final path = location.path.trim();
    if (path.isEmpty) return null;
    return path.toLowerCase().endsWith('.$ext') ? path : '$path.$ext';
  }

  /// 桌面端在文件管理器中定位导出的视频文件。
  static Future<void> revealInFileManager(String filePath) async {
    if (!isDesktopVideoExportSupported) return;
    final file = File(filePath);
    if (!await file.exists()) return;
    if (Platform.isWindows) {
      await Process.start('explorer.exe', ['/select,', file.path]);
    } else if (Platform.isMacOS) {
      await Process.start('open', ['-R', file.path]);
    } else if (Platform.isLinux) {
      await Process.start('xdg-open', [file.parent.path]);
    }
  }

  /// 桌面端调用系统默认播放器打开导出的视频文件。
  static Future<void> openInSystemPlayer(String filePath) async {
    if (!isDesktopVideoExportSupported) return;
    final file = File(filePath);
    if (!await file.exists()) {
      throw const FormatException('成片文件不存在，可能已被移动或删除');
    }
    if (Platform.isWindows) {
      await Process.start('explorer.exe', [file.path]);
    } else if (Platform.isMacOS) {
      await Process.start('open', [file.path]);
    } else if (Platform.isLinux) {
      await Process.start('xdg-open', [file.path]);
    }
  }

  /// 生成空音频素材警告文案，供导出告警列表展示。
  @visibleForTesting
  static String formatEmptyAudioWarning(Uri uri) {
    final name = uri.pathSegments.isNotEmpty
        ? uri.pathSegments.last
        : uri.toString();
    return '音频素材为空，已跳过 $name';
  }

  /// 获取待解码音频原始字节；若为空则记录警告并返回 null。
  @visibleForTesting
  static Future<Uint8List?> resolveAudioBytesForExport({
    required Uri uri,
    required Map<Uri, EditorAsset> localByUri,
    required EditorProject project,
    required AssetStore store,
    required void Function(String warning) onWarning,
  }) async {
    final rawBytes =
        localByUri[uri]?.bytes ??
        project.prtsAssets[uri]?.bytes ??
        await store.loadTransient(uri, story: project.derivedFrom);
    if (rawBytes.isEmpty) {
      onWarning(formatEmptyAudioWarning(uri));
      return null;
    }
    return rawBytes;
  }

  /// Android 端将导出的 MP4 写入系统相册（Movies/方舟档案室），返回保存位置说明。
  static Future<String> saveToGallery(
    String filePath,
    String displayName,
  ) async {
    if (!isAndroidVideoExportSupported) {
      throw UnsupportedError('仅 Android 端支持保存到相册');
    }
    final res = await _androidVideoChannel.invokeMethod<String>(
      'saveToGallery',
      {'path': filePath, 'displayName': displayName},
    );
    return res ?? 'Movies/方舟档案室/$displayName';
  }

  /// Android 端通过系统分享面板将导出的 MP4 分享到小红书、B 站或微信等应用。
  static Future<void> shareVideo(String filePath, String displayName) async {
    if (!isAndroidVideoExportSupported) {
      throw UnsupportedError('仅 Android 端支持拉起视频分享');
    }
    await _androidVideoChannel.invokeMethod<bool>('shareVideo', {
      'path': filePath,
      'displayName': displayName,
    });
  }

  /// 执行完整视频导出流程，返回成片摘要；用户取消时抛出 [VideoExportCancelledException]。
  static Future<VideoExportResult> export({
    required EditorProject project,
    required EditorPreviewResources resources,
    required AssetStore store,
    required PlaybackSettings settings,
    required VideoExportConfig config,
    FfmpegEnvironment? ffmpeg,
    required String outputPath,
    required int sceneIndex,
    required int beatIndex,
    required VideoExportCancelToken cancelToken,
    void Function(VideoExportProgress progress)? onProgress,
  }) async {
    if (!isVideoExportSupported) {
      throw UnsupportedError('当前平台暂不支持视频导出');
    }

    final useAndroid = isAndroidVideoExportSupported;
    String? desktopEncoder;
    if (!useAndroid) {
      if (ffmpeg == null) {
        throw const FormatException('未检测到可用的 FFmpeg 环境');
      }
      desktopEncoder = ffmpeg.selectVideoEncoder(config);
      if (desktopEncoder == null) {
        final needed = config.format == VideoExportFormat.mp4
            ? 'H.264（libx264）'
            : 'VP9（libvpx-vp9）';
        throw FormatException('当前 FFmpeg 缺少所需视频编码器：$needed');
      }
    }

    void checkCancelled() {
      if (cancelToken.isCancelled) {
        throw const VideoExportCancelledException();
      }
    }

    final compiled = project.compile();
    final range = resolveExportRange(
      project,
      compiled,
      config.scope,
      sceneIndex: sceneIndex,
      beatIndex: beatIndex,
    );
    if (range.end <= range.start) {
      throw const FormatException('所选导出范围内没有可演出的剧情指令');
    }

    // 步骤 1/4（0% → 10%）：预加载图片、特效与舞台内置资源。
    onProgress?.call(
      const VideoExportProgress(
        phase: VideoExportPhase.preparing,
        stepIndex: 1,
        totalSteps: 4,
        label: '正在加载剧情图片与特效资源…',
        detail: '准备素材目录与着色器',
        fraction: 0.01,
      ),
    );
    checkCancelled();

    final warnings = <String>[];
    final prepared = await resources.prepare(
      project,
      compiled,
      end: range.end,
      audible: false,
      active: () => !cancelToken.isCancelled,
      settings: settings,
      onProgress: (completed, total) {
        if (cancelToken.isCancelled) return;
        final ratio = total > 0 ? (completed / total).clamp(0.0, 1.0) : 1.0;
        onProgress?.call(
          VideoExportProgress(
            phase: VideoExportPhase.preparing,
            stepIndex: 1,
            totalSteps: 4,
            label: '正在加载剧情图片与特效资源…',
            detail: total > 0 ? '已加载 $completed / $total 项素材' : '无需额外网络素材',
            fraction: 0.01 + 0.08 * ratio,
          ),
        );
      },
    );
    StageBundleResources? bundleResources;
    Directory? tempDir;
    Process? encodeProcess;
    var androidSessionActive = false;
    var outputCompleted = false;

    try {
      checkCancelled();
      warnings.addAll(prepared.engine.warnings);

      bundleResources = await StageBundleResources.load(
        onWarning: (msg) {
          if (!warnings.contains(msg)) warnings.add(msg);
        },
      );
      checkCancelled();

      final slicedScript = StoryScript(
        compiled.script.commands.take(range.end).toList(growable: false),
      );
      if (slicedScript.commands.any((c) => c.tag == 'video')) {
        warnings.add('脚本包含 [Video] 内嵌视频指令，当前离线导出会跳过该过场视频并继续渲染后续剧情。');
      }

      StoryEngine createOfflineEngine(StoryAudio audio) => StoryEngine(
        slicedScript,
        audio: audio,
        variables: prepared.catalog.variables,
        effectAssets: prepared.engine.effectAssets,
        typingInterval: Duration(milliseconds: config.typingMs.round()),
        autoWaitSeconds: config.autoWaitSeconds,
        doctorName: settings.effectiveDoctorName,
        characterArtSize: (key) {
          final art = prepared.catalog.character(key);
          return art == null ? null : Offset(art.size.width, art.size.height);
        },
        imageNaturalWidth: (key) => prepared
            .textures[prepared.catalog.image(key, cg: true)]
            ?.width
            .toDouble(),
        manualClock: true,
        randomSeed: config.randomSeed,
      );

      // 步骤 2/4（10% → 20%）：纯逻辑快速预演，确定精确总帧数并捕获完整音轨时间轴。
      final totalRangeCommands = math.max(1, range.end - range.start);
      onProgress?.call(
        VideoExportProgress(
          phase: VideoExportPhase.simulating,
          stepIndex: 2,
          totalSteps: 4,
          label: '正在模拟剧情演出时间轴…',
          detail: '0 / $totalRangeCommands 条指令',
          fraction: 0.10,
        ),
      );

      late final StoryEngine simEngine;
      final audioRecorder = AudioTimelineRecorder(
        catalog: prepared.catalog,
        nowSeconds: () => simEngine.playbackMicros / 1e6,
        onWarning: (msg) {
          if (!warnings.contains(msg)) warnings.add(msg);
        },
      );
      simEngine = createOfflineEngine(audioRecorder);
      final simDriver = ExportFrameDriver(
        engine: simEngine,
        config: config,
        startCommandIndex: range.start,
      );
      final simClock = Stopwatch()..start();
      var lastSimYieldMs = 0;
      try {
        await simDriver.initialize();
        while (await simDriver.stepNextFrame()) {
          final elapsedMs = simClock.elapsedMilliseconds;
          if (elapsedMs - lastSimYieldMs >= 30) {
            lastSimYieldMs = elapsedMs;
            checkCancelled();
            final progressedCmds = (simEngine.cursor - range.start).clamp(
              0,
              totalRangeCommands,
            );
            final cmdRatio = progressedCmds / totalRangeCommands;
            final virtualSec = simDriver.frameIndex / config.fps;
            onProgress?.call(
              VideoExportProgress(
                phase: VideoExportPhase.simulating,
                stepIndex: 2,
                totalSteps: 4,
                label: '正在模拟剧情演出时间轴…',
                detail:
                    '已模拟 $progressedCmds / $totalRangeCommands 条指令 · 虚拟时长 ${_formatShortSec(virtualSec)}',
                fraction: 0.10 + 0.10 * cmdRatio,
              ),
            );
            await Future<void>.delayed(Duration.zero);
          }
        }
      } finally {
        simEngine.dispose();
      }

      checkCancelled();
      final totalFrames = simDriver.frameIndex;
      if (totalFrames <= 0) {
        throw const FormatException('所选范围内未能生成任何演出帧');
      }
      if (simDriver.truncatedByLimit) {
        warnings.add(
          '演出时长达到 ${config.maxDurationSeconds.round()} 秒上限，已自动截断后续内容。',
        );
      }
      final totalDurationSeconds = totalFrames / config.fps;

      // 步骤 3/4（20% → 30%）：按需解码去重音频源并在后台 Isolate 离线浮点混音。
      String? mixedWavPath;
      tempDir = await Directory.systemTemp.createTemp('arkarchive-video-');
      if (config.includeAudio && audioRecorder.events.isNotEmpty) {
        onProgress?.call(
          VideoExportProgress(
            phase: VideoExportPhase.mixingAudio,
            stepIndex: 3,
            totalSteps: 4,
            label: '正在解码并合成多轨音轨…',
            detail: '准备解码 ${audioRecorder.referencedUris.length} 项音频',
            fraction: 0.20,
          ),
        );
        mixedWavPath = await _decodeAndMixAudio(
          project: project,
          store: store,
          config: config,
          useAndroidDecoder: useAndroid,
          ffmpegPath: ffmpeg?.executablePath,
          recorder: audioRecorder,
          totalDurationSeconds: totalDurationSeconds,
          tailFadeOutSeconds: math.min(config.tailHoldSeconds, 0.8),
          tempDir: tempDir,
          cancelToken: cancelToken,
          onProgress: (fraction, detail) {
            onProgress?.call(
              VideoExportProgress(
                phase: VideoExportPhase.mixingAudio,
                stepIndex: 3,
                totalSteps: 4,
                label: '正在解码并合成多轨音轨…',
                detail: detail,
                fraction: fraction,
              ),
            );
          },
          onWarning: (msg) {
            if (!warnings.contains(msg)) warnings.add(msg);
          },
        );
      }
      checkCancelled();

      // 步骤 4/4（30% → 98%）：离屏渲染帧并编码输出。
      final renderEngine = createOfflineEngine(SilentStoryAudio());
      final renderDriver = ExportFrameDriver(
        engine: renderEngine,
        config: config,
        startCommandIndex: range.start,
      );
      final framePainter = StageFramePainter(
        catalog: prepared.catalog,
        textures: prepared.textures,
        slideMask: bundleResources.slideMask,
        slideMaskShader: bundleResources.slideMaskShader,
        sprites: bundleResources.sprites,
        fontFamily: bundleResources.fontFamily,
      );

      var renderedFrames = 0;
      var staticFramesReused = 0;
      Uint8List? cachedRgba;
      (int, String?, int)? lastFrameKey;

      final renderClock = Stopwatch()..start();
      var lastYieldMs = 0;

      bool reportRenderProgress({bool force = false}) {
        final elapsedMs = renderClock.elapsedMilliseconds;
        if (!force && elapsedMs - lastYieldMs < 40) return false;
        lastYieldMs = elapsedMs;
        final fps = elapsedMs > 0 ? renderedFrames * 1000.0 / elapsedMs : 0.0;
        final remainingFrames = math.max(0, totalFrames - renderedFrames);
        final remaining = fps > 0.1
            ? Duration(milliseconds: (remainingFrames * 1000 / fps).round())
            : null;
        final frameRatio = (renderedFrames / totalFrames).clamp(0.0, 1.0);
        onProgress?.call(
          VideoExportProgress(
            phase: VideoExportPhase.renderingFrames,
            stepIndex: 4,
            totalSteps: 4,
            label: '正在渲染并编码视频帧…',
            detail: '第 $renderedFrames / $totalFrames 帧',
            fraction: 0.30 + 0.68 * frameRatio,
            renderedFrames: renderedFrames,
            totalFrames: totalFrames,
            staticFramesReused: staticFramesReused,
            encodingFps: fps,
            estimatedRemaining: remaining,
          ),
        );
        return true;
      }

      if (useAndroid) {
        final bitrate = _androidVideoBitrate(
          config.width,
          config.height,
          config.fps,
          config.crf,
        );
        await _androidVideoChannel.invokeMethod<bool>('startSession', {
          'outputPath': outputPath,
          'width': config.width,
          'height': config.height,
          'fps': config.fps,
          'bitrate': bitrate,
          'audioWavPath': mixedWavPath ?? '',
        });
        androidSessionActive = true;

        void cancelAndroid() {
          unawaited(_androidVideoChannel.invokeMethod<bool>('cancelSession'));
        }

        cancelToken.addListener(cancelAndroid);
        try {
          await renderDriver.initialize();
          reportRenderProgress(force: true);
          while (renderedFrames < totalFrames &&
              await renderDriver.stepNextFrame()) {
            checkCancelled();
            final highlight = renderDriver.highlightedChoiceValue;
            final fadeAlpha = renderDriver.fadeOutAlpha;
            final fadeBucket = (fadeAlpha * 1000).round();
            final frameKey = (
              renderEngine.visualRevision,
              highlight,
              fadeBucket,
            );
            final ptsUs = (renderedFrames * 1000000 / config.fps).round();

            if (lastFrameKey != null && frameKey == lastFrameKey) {
              // 静止帧零字节跨通道复用显存纹理。
              await _androidVideoChannel.invokeMethod<bool>('repeatLastFrame', {
                'ptsUs': ptsUs,
              });
              staticFramesReused++;
            } else {
              final rgba = await framePainter.renderFrameRgba(
                state: renderEngine.state,
                width: config.width,
                height: config.height,
                layout: config.layout,
                showDialogue: true,
                isTyping: renderEngine.typing,
                highlightedChoiceValue: highlight,
                headerTitle: project.title,
                headerSubtitle: range.subtitle,
                showFanmadeNotice: config.showFanmadeNotice,
                fadeOutAlpha: fadeAlpha,
              );
              await _androidVideoChannel.invokeMethod<bool>('pushFrame', {
                'rgba': rgba,
                'ptsUs': ptsUs,
              });
              lastFrameKey = frameKey;
            }
            renderedFrames++;
            reportRenderProgress();
            if (renderedFrames % 2 == 0) {
              await Future<void>.delayed(Duration.zero);
            }
          }

          if (renderedFrames == 0) {
            throw const FormatException('未渲染到任何视频帧，导出中止');
          }
          if (renderedFrames < totalFrames) {
            warnings.add(
              '实际渲染帧数（$renderedFrames）少于预估总帧数（$totalFrames），视频末尾音频可能略长于画面。',
            );
          }

          onProgress?.call(
            VideoExportProgress(
              phase: VideoExportPhase.finalizing,
              stepIndex: 4,
              totalSteps: 4,
              label: '正在合成音轨并封装 MP4…',
              detail: '写入音频流与 MP4 索引',
              fraction: 0.98,
              renderedFrames: renderedFrames,
              totalFrames: totalFrames,
              staticFramesReused: staticFramesReused,
            ),
          );
          await _androidVideoChannel.invokeMethod<bool>('finishSession');
          androidSessionActive = false;
        } finally {
          cancelToken.removeListener(cancelAndroid);
          renderEngine.dispose();
        }
      } else {
        final encodeArgs = buildFfmpegEncodeArgs(
          config: config,
          videoEncoder: desktopEncoder!,
          outputPath: outputPath,
          audioWavPath: mixedWavPath,
        );
        final process = await Process.start(
          ffmpeg!.executablePath,
          encodeArgs,
          runInShell: false,
        );
        encodeProcess = process;
        void killEncode() {
          try {
            process.kill();
          } catch (_) {}
        }

        cancelToken.addListener(killEncode);

        final stderrBuffer = StringBuffer();
        final stderrDone = process.stderr
            .transform(const Utf8Decoder(allowMalformed: true))
            .listen(stderrBuffer.write)
            .asFuture<void>();
        final stdoutDone = process.stdout.drain<void>();
        var stdinBroken = false;
        unawaited(
          process.stdin.done.catchError((Object _) {
            stdinBroken = true;
          }),
        );

        try {
          await renderDriver.initialize();
          reportRenderProgress(force: true);
          while (renderedFrames < totalFrames &&
              await renderDriver.stepNextFrame()) {
            checkCancelled();
            final highlight = renderDriver.highlightedChoiceValue;
            final fadeAlpha = renderDriver.fadeOutAlpha;
            final fadeBucket = (fadeAlpha * 1000).round();
            final frameKey = (
              renderEngine.visualRevision,
              highlight,
              fadeBucket,
            );

            final Uint8List rgba;
            if (cachedRgba != null && frameKey == lastFrameKey) {
              rgba = cachedRgba;
              staticFramesReused++;
            } else {
              rgba = await framePainter.renderFrameRgba(
                state: renderEngine.state,
                width: config.width,
                height: config.height,
                layout: config.layout,
                showDialogue: true,
                isTyping: renderEngine.typing,
                highlightedChoiceValue: highlight,
                headerTitle: project.title,
                headerSubtitle: range.subtitle,
                showFanmadeNotice: config.showFanmadeNotice,
                fadeOutAlpha: fadeAlpha,
              );
              cachedRgba = rgba;
              lastFrameKey = frameKey;
            }

            if (stdinBroken) break;
            process.stdin.add(rgba);
            renderedFrames++;

            if (renderedFrames % 4 == 0) {
              try {
                await process.stdin.flush();
              } on SocketException {
                stdinBroken = true;
                break;
              }
            }
            if (reportRenderProgress() || renderedFrames % 8 == 0) {
              await Future<void>.delayed(Duration.zero);
            }
          }
        } finally {
          cancelToken.removeListener(killEncode);
          renderEngine.dispose();
          cachedRgba = null;
        }

        onProgress?.call(
          VideoExportProgress(
            phase: VideoExportPhase.finalizing,
            stepIndex: 4,
            totalSteps: 4,
            label: '正在完成封装与写入索引…',
            detail: '优化播放器起播索引（faststart）',
            fraction: 0.99,
            renderedFrames: renderedFrames,
            totalFrames: totalFrames,
            staticFramesReused: staticFramesReused,
          ),
        );

        try {
          await process.stdin.flush();
          await process.stdin.close();
        } catch (_) {}

        final exitCode = await process.exitCode;
        await Future.wait([stderrDone, stdoutDone]);
        checkCancelled();

        if (exitCode != 0) {
          final detail = stderrBuffer.toString().trim();
          final hint =
              config.preferHardwareEncoder && desktopEncoder != 'libx264'
              ? '\n提示：当前使用了硬件编码器 $desktopEncoder，可关闭“硬件加速”改用软件编码 libx264 重试。'
              : '';
          throw FormatException(
            'FFmpeg 编码失败（退出码 $exitCode）：${detail.isEmpty ? '未知错误' : detail}$hint',
          );
        }
        if (renderedFrames == 0) {
          throw const FormatException('未渲染到任何视频帧，导出中止');
        }
        if (stdinBroken && renderedFrames < totalFrames) {
          throw FormatException(
            'FFmpeg 输入管道提前关闭，仅写入 $renderedFrames / $totalFrames 帧，导出未完整完成。',
          );
        }
        if (renderedFrames < totalFrames) {
          warnings.add(
            '实际渲染帧数（$renderedFrames）少于预估总帧数（$totalFrames），视频末尾音频可能略长于画面。',
          );
        }
      }

      final outFile = File(outputPath);
      if (!await outFile.exists()) {
        throw const FormatException('编码已结束，但未生成输出视频文件');
      }
      final fileBytes = await outFile.length();
      outputCompleted = true;

      onProgress?.call(
        VideoExportProgress(
          phase: VideoExportPhase.completed,
          stepIndex: 4,
          totalSteps: 4,
          label: '视频导出完成',
          detail: '共导出 $renderedFrames 帧',
          fraction: 1.0,
          renderedFrames: renderedFrames,
          totalFrames: totalFrames,
          staticFramesReused: staticFramesReused,
        ),
      );

      return VideoExportResult(
        outputPath: outputPath,
        durationSeconds: renderedFrames / config.fps,
        totalFrames: renderedFrames,
        staticFramesReused: staticFramesReused,
        fileBytes: fileBytes,
        encoderUsed: useAndroid
            ? 'Android MediaCodec (H.264)'
            : desktopEncoder!,
        warnings: warnings,
      );
    } finally {
      if (!outputCompleted) {
        if (androidSessionActive) {
          try {
            await _androidVideoChannel.invokeMethod<bool>('cancelSession');
          } catch (_) {}
        }
        try {
          encodeProcess?.kill();
        } catch (_) {}
        try {
          final partial = File(outputPath);
          if (await partial.exists()) {
            await partial.delete();
          }
        } catch (_) {}
      }
      bundleResources?.dispose();
      prepared.dispose();
      if (tempDir != null) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  static int _androidVideoBitrate(int width, int height, int fps, int crf) {
    final pixelsPerSec = width * height * fps;
    // 1080p@30fps 基准约 8Mbps，按分辨率与帧率线性伸缩并根据 CRF 微调。
    final base = (pixelsPerSec / (1920 * 1080 * 30) * 8_000_000).round();
    final crfFactor = math.pow(2.0, (19 - crf) / 8.0);
    return (base * crfFactor).round().clamp(2_500_000, 18_000_000);
  }

  static String _formatShortSec(double seconds) {
    final total = seconds.round().clamp(0, 86400);
    final m = total ~/ 60;
    final s = total % 60;
    return m > 0 ? '$m分${s.toString().padLeft(2, '0')}秒' : '$s秒';
  }

  static Future<String?> _decodeAndMixAudio({
    required EditorProject project,
    required AssetStore store,
    required VideoExportConfig config,
    required bool useAndroidDecoder,
    required String? ffmpegPath,
    required AudioTimelineRecorder recorder,
    required double totalDurationSeconds,
    required double tailFadeOutSeconds,
    required Directory tempDir,
    required VideoExportCancelToken cancelToken,
    required void Function(double fraction, String detail) onProgress,
    required void Function(String warning) onWarning,
  }) async {
    final localByUri = {for (final a in project.assets.values) a.uri: a};
    final decodedPcm = <Uri, Float32List>{};
    final uris = recorder.referencedUris.toList();
    var idx = 0;

    for (final uri in uris) {
      if (cancelToken.isCancelled) {
        throw const VideoExportCancelledException();
      }
      onProgress(
        0.20 + 0.07 * (idx / math.max(1, uris.length)),
        '正在解码音频 (${idx + 1} / ${uris.length})：${uri.pathSegments.isNotEmpty ? uri.pathSegments.last : uri.toString()}',
      );
      try {
        final rawBytes = await resolveAudioBytesForExport(
          uri: uri,
          localByUri: localByUri,
          project: project,
          store: store,
          onWarning: onWarning,
        );
        if (rawBytes == null) {
          idx++;
          continue;
        }
        final ext = uri.path.split('.').last.toLowerCase();
        final safeExt = audioFormats.containsKey(ext) ? ext : 'audio';
        final inputFile = File('${tempDir.path}/src_$idx.$safeExt');
        await inputFile.writeAsBytes(rawBytes, flush: true);

        final Float32List? pcm;
        if (useAndroidDecoder) {
          pcm = await _decodeAudioViaAndroid(
            inputPath: inputFile.path,
            outputPcmPath: '${tempDir.path}/pcm_$idx.f32',
            cancelToken: cancelToken,
          );
        } else {
          pcm = await _decodeAudioFileToFloat32Pcm(
            ffmpegPath: ffmpegPath!,
            inputPath: inputFile.path,
            sampleRate: OfflineAudioMixer.defaultSampleRate,
            cancelToken: cancelToken,
          );
        }
        if (pcm != null && pcm.isNotEmpty) {
          decodedPcm[uri] = pcm;
        }
      } catch (e) {
        if (e is VideoExportCancelledException) rethrow;
        onWarning('音频解码失败，已跳过 ${uri.pathSegments.last}：$e');
      }
      idx++;
    }

    if (decodedPcm.isEmpty) return null;

    var decodedBytes = 0;
    for (final pcm in decodedPcm.values) {
      decodedBytes += pcm.lengthInBytes;
    }
    // 估算解码音源 + 混音浮点输出缓冲总内存，超阈值时记录提示方便用户按幕分段导出。
    final mixBufferBytes =
        (totalDurationSeconds * OfflineAudioMixer.defaultSampleRate).round() *
        2 *
        4;
    final estimatedAudioBytes = decodedBytes + mixBufferBytes;
    final warnLimitBytes = useAndroidDecoder
        ? 180 * 1024 * 1024
        : 768 * 1024 * 1024;
    if (estimatedAudioBytes > warnLimitBytes) {
      final mb = (estimatedAudioBytes / (1024 * 1024)).round();
      onWarning('当前音频混音内存占用较高（约 $mb MB），如导出长剧情遇到内存不足可按幕分段导出。');
    }

    onProgress(0.28, '正在后台合成多轨 BGM 与音效…');
    final events = recorder.events;
    // 使用 TransferableTypedData 零拷贝移交 PCM 给后台 Isolate，避免结构化复制导致内存峰值翻倍。
    final transferablePcm = <Uri, TransferableTypedData>{};
    for (final entry in decodedPcm.entries) {
      final pcm = entry.value;
      transferablePcm[entry.key] = TransferableTypedData.fromList([
        pcm.buffer.asUint8List(pcm.offsetInBytes, pcm.lengthInBytes),
      ]);
    }
    decodedPcm.clear();

    final wavTransfer = await Isolate.run(() {
      final isolatePcm = <Uri, Float32List>{};
      for (final entry in transferablePcm.entries) {
        final raw = entry.value.materialize();
        isolatePcm[entry.key] = raw.asFloat32List(0, raw.lengthInBytes ~/ 4);
      }
      final wav = OfflineAudioMixer.mixToWav(
        events: events,
        decodedStereoPcm: isolatePcm,
        totalDurationSeconds: totalDurationSeconds,
        masterVolume: config.masterVolume,
        bgmVolume: config.bgmVolume,
        sfxVolume: config.sfxVolume,
        tailFadeOutSeconds: tailFadeOutSeconds,
      );
      return TransferableTypedData.fromList([wav]);
    });
    if (cancelToken.isCancelled) {
      throw const VideoExportCancelledException();
    }
    final wavBytes = wavTransfer.materialize().asUint8List();
    final wavFile = File('${tempDir.path}/mixed_audio.wav');
    await wavFile.writeAsBytes(wavBytes, flush: true);
    onProgress(0.30, '多轨音轨合成完成');
    return wavFile.path;
  }

  static Future<Float32List?> _decodeAudioViaAndroid({
    required String inputPath,
    required String outputPcmPath,
    required VideoExportCancelToken cancelToken,
  }) async {
    await _androidVideoChannel.invokeMethod<bool>('decodeAudioToPcm', {
      'inputPath': inputPath,
      'outputPath': outputPcmPath,
    });
    if (cancelToken.isCancelled) {
      throw const VideoExportCancelledException();
    }
    final pcmFile = File(outputPcmPath);
    if (!await pcmFile.exists()) return null;
    final bytes = await pcmFile.readAsBytes();
    try {
      await pcmFile.delete();
    } catch (_) {}
    final sampleCount = bytes.length ~/ 4;
    if (sampleCount == 0) return null;
    if (bytes.offsetInBytes % 4 == 0) {
      return bytes.buffer.asFloat32List(bytes.offsetInBytes, sampleCount);
    }
    final aligned = Uint8List(sampleCount * 4);
    aligned.setRange(0, sampleCount * 4, bytes);
    return aligned.buffer.asFloat32List();
  }

  static Future<Float32List?> _decodeAudioFileToFloat32Pcm({
    required String ffmpegPath,
    required String inputPath,
    required int sampleRate,
    required VideoExportCancelToken cancelToken,
  }) async {
    final process = await Process.start(ffmpegPath, [
      '-hide_banner',
      '-loglevel',
      'error',
      '-i',
      inputPath,
      '-vn',
      '-f',
      'f32le',
      '-acodec',
      'pcm_f32le',
      '-ar',
      '$sampleRate',
      '-ac',
      '2',
      'pipe:1',
    ], runInShell: false);
    void killDecode() {
      try {
        process.kill();
      } catch (_) {}
    }

    cancelToken.addListener(killDecode);

    try {
      final builder = BytesBuilder(copy: false);
      final stdoutDone = process.stdout.listen(builder.add).asFuture<void>();
      final stderrFuture = process.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      final exitCode = await process.exitCode;
      await stdoutDone;
      final err = await stderrFuture;
      if (cancelToken.isCancelled) {
        throw const VideoExportCancelledException();
      }
      if (exitCode != 0) {
        throw FormatException(
          err.trim().isEmpty ? '解码退出码 $exitCode' : err.trim(),
        );
      }
      final bytes = builder.takeBytes();
      final sampleCount = bytes.length ~/ 4;
      if (sampleCount == 0) return null;
      final aligned = Uint8List(sampleCount * 4);
      aligned.setRange(0, sampleCount * 4, bytes);
      return aligned.buffer.asFloat32List();
    } finally {
      cancelToken.removeListener(killDecode);
    }
  }
}

class _DigestSink implements Sink<crypto.Digest> {
  crypto.Digest? value;

  @override
  void add(crypto.Digest data) => value = data;

  @override
  void close() {}
}

/// 桌面端应用内一键下载并安装托管 FFmpeg 组件。
///
/// 下载后流式校验 `.gz` 与解压后可执行文件的双重 SHA-256，支持多源代理回退、
/// 实时进度与随时取消，绝不在安装目录残留半截可执行文件。
class FfmpegInstaller {
  static const Duration _connectTimeout = Duration(seconds: 15);
  static const Duration _idleTimeout = Duration(seconds: 30);

  /// 解析当前桌面主机对应的 FFmpeg 静态包规格；不支持的平台/架构返回 null。
  static FfmpegInstallSpec? currentHostSpec() {
    if (!isDesktopVideoExportSupported) return null;
    final arch = _detectHostArch();
    return FfmpegInstallCatalog.resolveForHost(
      os: Platform.operatingSystem,
      arch: arch,
    );
  }

  static String? _detectHostArch() {
    final fromDart = FfmpegInstallCatalog.parseDartRuntimeArch(
      Platform.version,
    );
    if (fromDart != null) return fromDart;
    if (Platform.isWindows) {
      final envArch =
          Platform.environment['PROCESSOR_ARCHITEW6432'] ??
          Platform.environment['PROCESSOR_ARCHITECTURE'];
      if (envArch != null && envArch.trim().isNotEmpty) {
        return FfmpegInstallCatalog.normalizeArch(envArch);
      }
      return 'x64';
    }
    try {
      final result = Process.runSync('uname', const ['-m'], runInShell: false);
      if (result.exitCode == 0) {
        final raw = result.stdout.toString().trim();
        if (raw.isNotEmpty) return FfmpegInstallCatalog.normalizeArch(raw);
      }
    } catch (_) {}
    return null;
  }

  /// 一键下载、校验、解压并探活 FFmpeg，落盘到应用私有 `tools/ffmpeg/` 目录。
  ///
  /// 参数 [client]、[installDirOverride]、[specOverride]、[probeOverride] 仅用于测试注入。
  static Future<FfmpegEnvironment> install({
    VideoExportCancelToken? cancelToken,
    void Function(FfmpegInstallProgress progress)? onProgress,
    http.Client? client,
    Directory? installDirOverride,
    FfmpegInstallSpec? specOverride,
    Future<FfmpegEnvironment?> Function(String path)? probeOverride,
  }) async {
    final spec = specOverride ?? currentHostSpec();
    if (spec == null) {
      throw FormatException(
        '当前平台或架构（${Platform.operatingSystem}）暂不支持一键安装，请手动安装 FFmpeg 并指定路径。',
      );
    }

    final Directory installDir;
    if (installDirOverride != null) {
      installDir = installDirOverride;
    } else {
      final supportDir = await getApplicationSupportDirectory();
      final sep = Platform.pathSeparator;
      installDir = Directory('${supportDir.path}${sep}tools${sep}ffmpeg');
    }
    if (!await installDir.exists()) {
      await installDir.create(recursive: true);
    }

    final sep = Platform.pathSeparator;
    final archivePart = File('${installDir.path}$sep${spec.assetName}.part');
    final binaryPart = File(
      '${installDir.path}$sep${spec.executableName}.part',
    );
    final targetFile = File('${installDir.path}$sep${spec.executableName}');

    void checkCancelled() {
      if (cancelToken?.isCancelled ?? false) {
        throw const FfmpegInstallCancelledException();
      }
    }

    try {
      // 阶段 1（0% → 82%）：依次尝试公开加速代理与 GitHub 直连，边流式落盘边算 SHA-256。
      final sources = FfmpegInstallCatalog.candidateSources(spec);
      String? lastError;
      var downloaded = false;

      for (final source in sources) {
        checkCancelled();
        final hostLabel = source.host;
        onProgress?.call(
          FfmpegInstallProgress(
            phase: FfmpegInstallPhase.downloading,
            label: '正在下载 FFmpeg 组件…',
            detail: '正在连接下载线路：$hostLabel',
            fraction: 0.02,
            totalBytes: spec.estimatedBytes,
            sourceHost: hostLabel,
          ),
        );
        try {
          await _downloadAndVerifyArchive(
            source: source,
            spec: spec,
            destination: archivePart,
            injectedClient: client,
            cancelToken: cancelToken,
            onProgress: onProgress,
          );
          downloaded = true;
          break;
        } on FfmpegInstallCancelledException {
          rethrow;
        } catch (e) {
          lastError = e.toString().replaceFirst(
            RegExp(r'^FormatException:\s*'),
            '',
          );
          await _safeDelete(archivePart);
        }
      }

      if (!downloaded) {
        throw FormatException(
          '所有下载线路均失败（${lastError ?? '网络连接异常'}）。请检查网络后重试，或手动指定本机 FFmpeg 路径。',
        );
      }

      checkCancelled();

      // 阶段 2（82% → 94%）：流式 GZip 解压并二次校验可执行文件 SHA-256。
      onProgress?.call(
        FfmpegInstallProgress(
          phase: FfmpegInstallPhase.extracting,
          label: '正在解压并验证组件完整性…',
          detail: '流式写入 ${spec.executableName}',
          fraction: 0.85,
        ),
      );
      await _extractGzipAndVerify(
        archiveFile: archivePart,
        outputFile: binaryPart,
        expectedBinarySha256: spec.binarySha256,
        cancelToken: cancelToken,
      );
      await _safeDelete(archivePart);

      checkCancelled();

      // macOS / Linux 赋予可执行权限；macOS 尝试移除隔离属性以防拦截。
      if (!Platform.isWindows && specOverride == null) {
        await _ensureUnixExecutable(binaryPart.path);
      } else if (!Platform.isWindows) {
        try {
          await Process.run('chmod', ['+x', binaryPart.path]);
        } catch (_) {}
      }

      // 原子替换为正式可执行文件（Windows 目标已存在时先删后改名）。
      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await binaryPart.rename(targetFile.path);

      // 阶段 3（94% → 100%）：探活校验编码器能力。
      onProgress?.call(
        FfmpegInstallProgress(
          phase: FfmpegInstallPhase.probing,
          label: '正在验证 FFmpeg 编码能力…',
          detail: targetFile.path,
          fraction: 0.96,
        ),
      );
      final probe = probeOverride ?? FfmpegLocator.probeExecutable;
      final env = await probe(targetFile.path);
      if (env == null) {
        await _safeDelete(targetFile);
        throw const FormatException(
          '组件已下载，但无法启动验证（可能被安全软件拦截或架构不兼容）。请检查安全软件设置或手动指定 FFmpeg。',
        );
      }

      onProgress?.call(
        FfmpegInstallProgress(
          phase: FfmpegInstallPhase.completed,
          label: 'FFmpeg 组件安装完成',
          detail: env.versionLine,
          fraction: 1.0,
        ),
      );
      return env;
    } catch (_) {
      await _safeDelete(archivePart);
      await _safeDelete(binaryPart);
      rethrow;
    }
  }

  static Future<void> _downloadAndVerifyArchive({
    required Uri source,
    required FfmpegInstallSpec spec,
    required File destination,
    required http.Client? injectedClient,
    required VideoExportCancelToken? cancelToken,
    required void Function(FfmpegInstallProgress progress)? onProgress,
  }) async {
    final ownClient = injectedClient == null;
    final activeClient = injectedClient ?? http.Client();
    void abortRequest() {
      if (ownClient) {
        try {
          activeClient.close();
        } catch (_) {}
      }
    }

    cancelToken?.addListener(abortRequest);
    IOSink? fileSink;
    StreamSubscription<List<int>>? subscription;
    try {
      final request = http.Request('GET', source)
        ..headers['user-agent'] = '$updateRepository-ffmpeg-installer';
      final response = await activeClient
          .send(request)
          .timeout(_connectTimeout);
      if (cancelToken?.isCancelled ?? false) {
        throw const FfmpegInstallCancelledException();
      }
      if (response.statusCode != 200) {
        throw FormatException('HTTP ${response.statusCode}');
      }

      final totalBytes =
          (response.contentLength != null && response.contentLength! > 0)
          ? response.contentLength!
          : spec.estimatedBytes;

      fileSink = destination.openWrite();
      final digestSink = _DigestSink();
      final hashSink = crypto.sha256.startChunkedConversion(digestSink);

      var received = 0;
      var lastReportedBytes = 0;
      final clock = Stopwatch()..start();
      var lastReportMs = 0;
      final completer = Completer<void>();

      void reportNow({bool force = false}) {
        final nowMs = clock.elapsedMilliseconds;
        if (!force &&
            received - lastReportedBytes < 256 * 1024 &&
            nowMs - lastReportMs < 200) {
          return;
        }
        lastReportedBytes = received;
        lastReportMs = nowMs;
        final ratio = (received / math.max(1, totalBytes)).clamp(0.0, 1.0);
        onProgress?.call(
          FfmpegInstallProgress(
            phase: FfmpegInstallPhase.downloading,
            label: '正在下载 FFmpeg 组件…',
            detail:
                '${_formatMb(received)} / ${_formatMb(totalBytes)} · 线路 ${source.host}',
            fraction: 0.02 + 0.80 * ratio,
            receivedBytes: received,
            totalBytes: totalBytes,
            sourceHost: source.host,
          ),
        );
      }

      subscription = response.stream
          .timeout(_idleTimeout)
          .listen(
            (chunk) {
              if (cancelToken?.isCancelled ?? false) {
                unawaited(subscription?.cancel());
                if (!completer.isCompleted) {
                  completer.completeError(
                    const FfmpegInstallCancelledException(),
                  );
                }
                return;
              }
              fileSink!.add(chunk);
              hashSink.add(chunk);
              received += chunk.length;
              reportNow();
            },
            onError: (Object error, StackTrace stackTrace) {
              if (!completer.isCompleted) {
                if (cancelToken?.isCancelled ?? false) {
                  completer.completeError(
                    const FfmpegInstallCancelledException(),
                  );
                } else {
                  completer.completeError(error, stackTrace);
                }
              }
            },
            onDone: () {
              if (!completer.isCompleted) {
                completer.complete();
              }
            },
            cancelOnError: true,
          );

      await completer.future;
      await fileSink.flush();
      await fileSink.close();
      fileSink = null;
      hashSink.close();

      if (cancelToken?.isCancelled ?? false) {
        throw const FfmpegInstallCancelledException();
      }

      onProgress?.call(
        FfmpegInstallProgress(
          phase: FfmpegInstallPhase.verifying,
          label: '正在校验文件完整性（SHA-256）…',
          detail: '核对官方数字摘要',
          fraction: 0.83,
          receivedBytes: received,
          totalBytes: totalBytes,
          sourceHost: source.host,
        ),
      );

      final actualSha = digestSink.value?.toString().toLowerCase() ?? '';
      final expectedSha = spec.archiveSha256.trim().toLowerCase();
      if (expectedSha.isNotEmpty && actualSha != expectedSha) {
        throw const FormatException('压缩包 SHA-256 校验不一致，已自动切换备用线路');
      }
    } on TimeoutException {
      if (cancelToken?.isCancelled ?? false) {
        throw const FfmpegInstallCancelledException();
      }
      throw const FormatException('下载连接超时');
    } on FfmpegInstallCancelledException {
      rethrow;
    } catch (e) {
      if (cancelToken?.isCancelled ?? false) {
        throw const FfmpegInstallCancelledException();
      }
      rethrow;
    } finally {
      cancelToken?.removeListener(abortRequest);
      try {
        await subscription?.cancel();
      } catch (_) {}
      try {
        await fileSink?.close();
      } catch (_) {}
      if (ownClient) {
        try {
          activeClient.close();
        } catch (_) {}
      }
    }
  }

  static Future<void> _extractGzipAndVerify({
    required File archiveFile,
    required File outputFile,
    required String expectedBinarySha256,
    required VideoExportCancelToken? cancelToken,
  }) async {
    final digestSink = _DigestSink();
    final hashSink = crypto.sha256.startChunkedConversion(digestSink);
    final sink = outputFile.openWrite();
    try {
      await for (final chunk in archiveFile.openRead().transform(
        gzip.decoder,
      )) {
        if (cancelToken?.isCancelled ?? false) {
          throw const FfmpegInstallCancelledException();
        }
        sink.add(chunk);
        hashSink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      hashSink.close();
    } catch (_) {
      try {
        await sink.close();
      } catch (_) {}
      rethrow;
    }

    final expected = expectedBinarySha256.trim().toLowerCase();
    final actual = digestSink.value?.toString().toLowerCase() ?? '';
    if (expected.isNotEmpty && actual != expected) {
      throw const FormatException('解压后的 FFmpeg 文件完整性校验失败');
    }
  }

  static Future<void> _ensureUnixExecutable(String filePath) async {
    final chmod = await Process.run('chmod', [
      '+x',
      filePath,
    ], runInShell: false);
    if (chmod.exitCode != 0) {
      throw FormatException('无法设置 FFmpeg 可执行权限：${chmod.stderr}');
    }
    if (Platform.isMacOS) {
      try {
        await Process.run('xattr', [
          '-d',
          'com.apple.quarantine',
          filePath,
        ], runInShell: false);
      } catch (_) {}
    }
  }

  static Future<void> _safeDelete(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  static String _formatMb(int bytes) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';

import 'ffmpeg_installer.dart';
import 'video_export_config.dart';

export 'ffmpeg_installer.dart';

/// 非 IO 平台（Web 存根）不支持视频导出。
bool get isDesktopVideoExportSupported => false;

bool get isAndroidVideoExportSupported => false;

bool get isVideoExportSupported => false;

class FfmpegLocator {
  static Future<String?> managedExecutablePath() async => null;

  static Future<FfmpegEnvironment?> detect({String? customPath}) async => null;

  static Future<String?> pickExecutable() async => null;
}

class FfmpegInstaller {
  static FfmpegInstallSpec? currentHostSpec() => null;

  static Future<FfmpegEnvironment> install({
    VideoExportCancelToken? cancelToken,
    void Function(FfmpegInstallProgress progress)? onProgress,
  }) async {
    throw UnsupportedError('当前平台不支持应用内安装 FFmpeg');
  }
}

class DesktopVideoExporter {
  static Future<String?> pickOutputPath(
    String suggestedTitle,
    VideoExportFormat format,
  ) async => null;

  static Future<String?> pickOutputDirectory(String suggestedTitle) async =>
      null;

  static Future<VideoExportPreflightReport> preflight({
    required EditorProject project,
    required EditorPreviewResources resources,
    required AssetStore store,
    required PlaybackSettings settings,
    required List<VideoExportConfig> configs,
    required int sceneIndex,
    required int beatIndex,
    VideoExportCancelToken? cancelToken,
    MediaCatalog? catalogOverride,
  }) async {
    throw UnsupportedError('视频导出支持 Windows、macOS、Linux 桌面端与 Android 手机端');
  }

  static Future<VideoExportBatchResult> exportBatch({
    required EditorProject project,
    required EditorPreviewResources resources,
    required AssetStore store,
    required PlaybackSettings settings,
    required List<VideoExportPresetTarget> targets,
    required String outputDirectory,
    required FfmpegEnvironment ffmpeg,
    required int sceneIndex,
    required int beatIndex,
    required VideoExportCancelToken cancelToken,
    void Function(VideoExportProgress progress)? onProgress,
  }) async {
    throw UnsupportedError('多预设批量导出目前仅支持桌面端');
  }

  static Future<void> revealInFileManager(String filePath) async {}

  static Future<void> openInSystemPlayer(String filePath) async {}

  static Future<String> saveToGallery(
    String filePath,
    String displayName,
  ) async {
    throw UnsupportedError('当前平台不支持保存到相册');
  }

  static Future<void> shareVideo(String filePath, String displayName) async {
    throw UnsupportedError('当前平台不支持分享视频');
  }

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
    throw UnsupportedError('视频导出支持 Windows、macOS、Linux 桌面端与 Android 手机端');
  }
}

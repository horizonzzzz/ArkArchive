import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as image;

import 'package:arknights_story_player/story_editor/agent/editor_lore_provider.dart';
import 'package:arknights_story_player/story_editor/preview_runner/preview_runner.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/command_catalog.dart';
import 'package:arknights_story_player/story_editor/shared/editor_patch.dart';
import 'package:arknights_story_player/story_editor/shared/editor_workspace_service.dart';
import 'package:arknights_story_player/story_editor/tools/story_editor_tool_registry.dart';

Uint8List? _encodeAssetThumbnailJpeg(Uint8List bytes) {
  try {
    final decoded = image.decodeImage(bytes);
    if (decoded == null) return null;
    final resized = decoded.width > 480
        ? image.copyResize(decoded, width: 480)
        : decoded;
    return image.encodeJpg(resized, quality: 72);
  } catch (_) {
    return null;
  }
}

/// 在独立顶层函数内调用 `Isolate.run`，避免捕获实例方法的 `this` 上下文导致无法跨 Isolate 传递。
Future<Uint8List?> _runEncodeAssetThumbnailJpeg(Uint8List bytes) {
  final copy = Uint8List.fromList(bytes);
  return Isolate.run(() => _encodeAssetThumbnailJpeg(copy));
}

Future<Uint8List?> _runBuildAssetContactSheetJpeg(
  List<Uint8List> encodedImages,
) {
  final copies = [for (final item in encodedImages) Uint8List.fromList(item)];
  return Isolate.run(() => _buildAssetContactSheetJpeg(copies));
}

Future<Uint8List?> _runEncodeComicSinglePageJpeg(Uint8List bytes) {
  final copy = Uint8List.fromList(bytes);
  return Isolate.run(() => _encodeComicSinglePageJpeg(copy));
}

Uint8List? _encodeComicSinglePageJpeg(Uint8List bytes) {
  try {
    final decoded = image.decodeImage(bytes);
    if (decoded == null) return null;
    var target = decoded;
    const maxWidth = 1024;
    const maxHeight = 1800;
    final scale = math.min(
      1.0,
      math.min(maxWidth / decoded.width, maxHeight / decoded.height),
    );
    if (scale < 1.0) {
      target = image.copyResize(
        decoded,
        width: math.max(1, (decoded.width * scale).round()),
        height: math.max(1, (decoded.height * scale).round()),
        interpolation: image.Interpolation.average,
      );
    }
    return Uint8List.fromList(image.encodeJpg(target, quality: 82));
  } catch (_) {
    return null;
  }
}

Future<Uint8List?> _runBuildComicContactSheetJpeg(
  List<({int pageNum, Uint8List bytes})> pages, {
  required bool tallStrip,
}) {
  final copies = [
    for (final p in pages)
      (pageNum: p.pageNum, bytes: Uint8List.fromList(p.bytes)),
  ];
  return Isolate.run(
    () => _buildComicContactSheetJpeg(copies, tallStrip: tallStrip),
  );
}

Uint8List? _buildComicContactSheetJpeg(
  List<({int pageNum, Uint8List bytes})> pages, {
  required bool tallStrip,
}) {
  try {
    final decoded = <({int pageNum, image.Image img})>[];
    for (final item in pages) {
      final img = image.decodeImage(item.bytes);
      if (img != null) decoded.add((pageNum: item.pageNum, img: img));
    }
    if (decoded.isEmpty) return null;
    final count = decoded.length;
    final cols = count <= 4 ? 2 : 3;
    final rows = (count / cols).ceil();
    final (cellWidth, cellHeight) = switch (count) {
      <= 2 => tallStrip ? (420, 960) : (540, 760),
      <= 4 => tallStrip ? (400, 860) : (500, 700),
      _ => tallStrip ? (340, 760) : (420, 600),
    };
    const gap = 8;
    final width = cols * cellWidth + (cols + 1) * gap;
    final height = rows * cellHeight + (rows + 1) * gap;
    final sheet = image.Image(width: width, height: height);
    image.fill(sheet, color: image.ColorRgb8(24, 28, 34));

    for (var i = 0; i < count; i++) {
      final col = i % cols;
      final row = i ~/ cols;
      final x = gap + col * (cellWidth + gap);
      final y = gap + row * (cellHeight + gap);
      final src = decoded[i].img;
      final scale = math.min(cellWidth / src.width, cellHeight / src.height);
      final targetW = math.max(1, (src.width * scale).round());
      final targetH = math.max(1, (src.height * scale).round());
      final fitted = image.copyResize(
        src,
        width: targetW,
        height: targetH,
        interpolation: image.Interpolation.average,
      );
      image.compositeImage(
        sheet,
        fitted,
        dstX: x + (cellWidth - targetW) ~/ 2,
        dstY: y + (cellHeight - targetH) ~/ 2,
      );

      final tag = 'P${decoded[i].pageNum}';
      final badgeW = 24 + tag.length * 14;
      image.fillRect(
        sheet,
        x1: x + 4,
        y1: y + 4,
        x2: x + 4 + badgeW,
        y2: y + 36,
        color: image.ColorRgba8(18, 22, 28, 228),
      );
      image.drawString(
        sheet,
        tag,
        font: image.arial24,
        x: x + 12,
        y: y + 8,
        color: image.ColorRgb8(255, 224, 96),
      );
    }
    return Uint8List.fromList(image.encodeJpg(sheet, quality: 80));
  } catch (_) {
    return null;
  }
}

Uint8List? _buildAssetContactSheetJpeg(List<Uint8List> encodedImages) {
  try {
    final decodedImages = <image.Image>[];
    for (final bytes in encodedImages) {
      final decoded = image.decodeImage(bytes);
      if (decoded != null) decodedImages.add(decoded);
    }
    if (decodedImages.isEmpty) return null;
    const cellWidth = 320;
    const cellHeight = 180;
    const gap = 6;
    final count = decodedImages.length;
    final cols = count <= 4 ? 2 : 3;
    final rows = (count / cols).ceil();
    final width = cols * cellWidth + (cols + 1) * gap;
    final height = rows * cellHeight + (rows + 1) * gap;
    final sheet = image.Image(width: width, height: height);
    image.fill(sheet, color: image.ColorRgb8(24, 28, 34));
    for (var i = 0; i < count; i++) {
      final col = i % cols;
      final row = i ~/ cols;
      final x = gap + col * (cellWidth + gap);
      final y = gap + row * (cellHeight + gap);
      final src = decodedImages[i];
      final scale = math.min(cellWidth / src.width, cellHeight / src.height);
      final targetW = math.max(1, (src.width * scale).round());
      final targetH = math.max(1, (src.height * scale).round());
      final fitted = image.copyResize(
        src,
        width: targetW,
        height: targetH,
        interpolation: image.Interpolation.average,
      );
      image.compositeImage(
        sheet,
        fitted,
        dstX: x + (cellWidth - targetW) ~/ 2,
        dstY: y + (cellHeight - targetH) ~/ 2,
      );

      final tag = '${i + 1}';
      final badgeW = tag.length == 1 ? 36 : 48;
      image.fillRect(
        sheet,
        x1: x + 4,
        y1: y + 4,
        x2: x + 4 + badgeW,
        y2: y + 36,
        color: image.ColorRgba8(18, 22, 28, 220),
      );
      image.drawString(
        sheet,
        tag,
        font: image.arial24,
        x: x + 12,
        y: y + 8,
        color: image.ColorRgb8(255, 224, 96),
      );
    }
    return Uint8List.fromList(image.encodeJpg(sheet, quality: 78));
  } catch (_) {
    return null;
  }
}

/// 工具返回的图像输出，供内置 Agent 转为消息附图或由 MCP 转为 `image` content block。
class StoryToolImageOutput {
  const StoryToolImageOutput({
    required this.bytes,
    required this.mimeType,
    this.label,
    this.frameId,
    this.metadata = const <String, Object?>{},
  });

  final Uint8List bytes;
  final String mimeType;
  final String? label;
  final String? frameId;
  final Map<String, Object?> metadata;
}

/// `asset_preview` 视觉对照图中单个候选的编号与标签映射。
class StoryAssetPreviewVisualEntry {
  const StoryAssetPreviewVisualEntry({
    required this.gridIndex,
    required this.key,
    required this.label,
  });

  final int gridIndex;
  final String key;
  final String label;

  Map<String, Object?> toJson() => {
    'gridIndex': gridIndex,
    'key': key,
    'label': label,
  };
}

/// 宿主侧解析出的受控附件，用于 `source_read` 与 `asset_import(attachmentRef)`。
class StoryToolResolvedAttachment {
  const StoryToolResolvedAttachment({
    required this.id,
    required this.name,
    required this.bytes,
    required this.mimeType,
    this.canImportAsProjectAsset = false,
    this.importDeniedMessage,
  });

  final String id;
  final String name;
  final Uint8List bytes;
  final String mimeType;
  final bool canImportAsProjectAsset;
  final String? importDeniedMessage;
}

/// 共享工具执行器的统一返回结构。
class StoryToolExecutionResult {
  StoryToolExecutionResult({
    required Map<String, Object?> payload,
    this.isError = false,
    List<StoryToolImageOutput> images = const <StoryToolImageOutput>[],
    this.previewReport,
    this.validateResult,
    this.patchOutcome,
    this.reusedPreview = false,
    List<StoryAssetPreviewVisualEntry> previewVisualEntries =
        const <StoryAssetPreviewVisualEntry>[],
    this.previewGridMode = '',
    String? jsonText,
  }) : payload = Map<String, Object?>.unmodifiable(payload),
       images = List<StoryToolImageOutput>.unmodifiable(images),
       previewVisualEntries = List<StoryAssetPreviewVisualEntry>.unmodifiable(
         previewVisualEntries,
       ),
       jsonText = jsonText ?? jsonEncode(payload);

  final String jsonText;
  final Map<String, Object?> payload;
  final bool isError;
  final List<StoryToolImageOutput> images;
  final PreviewReport? previewReport;
  final StoryValidateResult? validateResult;
  final PatchOutcome? patchOutcome;

  /// `story_preview` 是否复用了当前版本与路线的既有报告。
  final bool reusedPreview;

  /// `asset_preview` 产出的 `[1]..[N]` 编号映射。
  final List<StoryAssetPreviewVisualEntry> previewVisualEntries;

  /// `asset_preview` 图像布局模式：`single`、`contact_sheet` 或空串。
  final String previewGridMode;
}

class _LoadedAssetPreviewThumb {
  const _LoadedAssetPreviewThumb({
    required this.key,
    required this.label,
    required this.bytes,
  });

  final String key;
  final String label;
  final Uint8List bytes;
}

class _AssetPreviewBuildResult {
  const _AssetPreviewBuildResult({
    this.queued = 0,
    this.gridMode = '',
    this.grid = const [],
    this.images = const [],
  });

  static const empty = _AssetPreviewBuildResult();

  final int queued;
  final String gridMode;
  final List<StoryAssetPreviewVisualEntry> grid;
  final List<StoryToolImageOutput> images;
}

/// 剧情编辑器共享工具执行器，统一承载内置 Agent 与 MCP 的工具校验与执行逻辑。
///
/// 不包含对话消息、压缩、预算早停、`image_propose` 或 `attachment_usage_propose` 状态；
/// 这些宿主策略通过可选回调注入。
class StoryEditorToolExecutor {
  StoryEditorToolExecutor({
    required this.workspace,
    required this.previewService,
    required this.sessionProvider,
    this.loreProvider,
    this.assetThumbnailLoader,
    this.assetImportMode = StoryAssetImportMode.attachmentRef,
    this.previewChecksProvider,
    this.attachmentResolver,
    this.onBeforePatchApply,
    this.onBeforePatchCheck,
    this.onBeforeFirstWrite,
    this.onPatchCommitted,
    this.onValidationCompleted,
    this.onPreviewCompleted,
    this.onPreviewError,
    this.affectedBeatRefsProvider,
    this.previewReportLookup,
    this.activeReportProvider,
    this.validationProvider,
    this.enableTurnDedupe = true,
  });

  static const int _maxAssetPreviewThumbnails = 9;
  static const Duration _assetPreviewThumbnailTimeout = Duration(seconds: 10);
  static const int _loreResultBudget = 16000;

  final EditorWorkspaceService workspace;
  final StoryPreviewService previewService;
  final EditorSession? Function() sessionProvider;
  final EditorLoreProvider? loreProvider;
  final Future<Uint8List?> Function(String assetKey)? assetThumbnailLoader;
  final StoryAssetImportMode assetImportMode;
  final PreviewChecks Function(EditorWorkspaceService workspace)?
  previewChecksProvider;
  final StoryToolResolvedAttachment? Function(String ref)? attachmentResolver;

  /// `story_patch` 写前钩子：用于在真正落盘前同步编辑器未失焦手改。
  final FutureOr<void> Function()? onBeforePatchApply;

  /// `story_patch` 写前策略门控（如修订次数预算上限）；返回非空时阻断本次写入。
  final StoryToolExecutionResult? Function()? onBeforePatchCheck;

  /// 首次正式写入前的快照钩子。
  final FutureOr<void> Function()? onBeforeFirstWrite;

  /// `story_patch` 正式落盘后的回调，便于宿主记录变更摘要与范围统计。
  final FutureOr<void> Function(
    PatchOutcome outcome,
    List<Map<String, Object?>> operations,
  )?
  onPatchCommitted;

  /// 静态校验完成后的回调（覆盖 `story_validate` 与 `story_patch` 写后校验）。
  final void Function(StoryValidateResult result)? onValidationCompleted;

  /// 试播成功完成后的回调（覆盖缓存命中与新跑报告）。
  final void Function(
    PreviewReport report, {
    required String routeKey,
    required bool reused,
  })?
  onPreviewCompleted;

  /// 试播异常时的回调。
  final void Function(String message)? onPreviewError;

  /// 提供当前回合已改动的分镜/指令引用，用于优先挑选 `beatSummaries`。
  final Set<String> Function()? affectedBeatRefsProvider;

  /// 宿主若自行维护试播报告缓存，可通过下列回调与执行器共享同一真源。
  final PreviewReport? Function(String routeKey)? previewReportLookup;
  final PreviewReport? Function()? activeReportProvider;
  final (StoryValidateResult?, int?) Function()? validationProvider;

  /// 是否启用“同一回合”去重；内置对话助手为 true，MCP 无回合边界时传 false。
  final bool enableTurnDedupe;

  final Map<String, PreviewReport> _previewByRoute = <String, PreviewReport>{};
  final Set<String> _previewedAssetKeysInTurn = <String>{};
  final Map<String, int> _loreCallCountsInTurn = <String, int>{};
  PreviewReport? _lastReport;
  StoryValidateResult? _lastValidate;
  int? _lastValidateRevision;
  String? _lastPreviewError;

  PreviewReport? get lastReport => activeReportProvider?.call() ?? _lastReport;
  StoryValidateResult? get lastValidate =>
      validationProvider?.call().$1 ?? _lastValidate;
  int? get lastValidateRevision =>
      validationProvider?.call().$2 ?? _lastValidateRevision;
  String? get lastPreviewError => _lastPreviewError;

  /// 清空当前回合的素材预览去重表（不影响试播缓存与档案去重表）。
  void clearPreviewedAssets() {
    _previewedAssetKeysInTurn.clear();
  }

  /// 清空当前回合的素材预览与档案检索去重缓存。
  void resetTurnCaches() {
    _previewedAssetKeysInTurn.clear();
    _loreCallCountsInTurn.clear();
  }

  /// 标记内部试播报告过期并清空缓存。
  void clearPreviewCaches() {
    for (final report in _previewByRoute.values) {
      previewService.markReportStale(report.reportId);
    }
    _previewByRoute.clear();
    _lastReport = null;
    _lastPreviewError = null;
  }

  /// 清空执行器维护的全部缓存（会话切换或重置时调用）。
  void resetAllCaches() {
    resetTurnCaches();
    clearPreviewCaches();
    _lastValidate = null;
    _lastValidateRevision = null;
  }

  /// 计算分支路线的稳定缓存键。
  static String routeKey(Map<String, String>? route) {
    final entries = (route?.entries.toList() ?? <MapEntry<String, String>>[])
      ..sort((a, b) => a.key.compareTo(b.key));
    return jsonEncode(Map<String, String>.fromEntries(entries));
  }

  /// 执行单个共享工具并返回结构化结果（含可选图像输出）。
  ///
  /// [allowImages] 控制 `asset_preview` 是否加载缩略图/对照拼图；
  /// [allowEvidenceImages] 控制 `evidence_read(includeImage=true)` 是否附带帧图。
  Future<StoryToolExecutionResult> execute(
    String toolName,
    Map<String, Object?> arguments, {
    bool allowImages = false,
    bool allowEvidenceImages = false,
    bool Function()? isActive,
    bool Function()? isWriteLeaseValid,
    void Function(void Function() listener)? addCancelListener,
    void Function(void Function() listener)? removeCancelListener,
    void Function(PreviewCancellationToken token)? onPreviewTokenCreated,
    void Function(PreviewCancellationToken token)? onPreviewTokenDisposed,
  }) async {
    final activeCheck = isActive ?? () => true;
    final writeLeaseCheck =
        isWriteLeaseValid ?? (() => sessionProvider()?.canWrite == true);
    try {
      switch (toolName) {
        case 'source_read':
          return await _toolSourceRead(arguments);
        case 'story_read':
          return await _toolStoryRead(arguments);
        case 'command_catalog':
          return _toolCommandCatalog(arguments);
        case 'asset_search':
          return await _toolAssetSearch(arguments);
        case 'asset_preview':
          return await _toolAssetPreview(
            arguments,
            allowImages: allowImages,
            isActive: activeCheck,
          );
        case 'story_validate':
          return await _toolStoryValidate();
        case 'story_preview':
          return await _toolStoryPreview(
            arguments,
            isActive: activeCheck,
            onPreviewTokenCreated: onPreviewTokenCreated,
            onPreviewTokenDisposed: onPreviewTokenDisposed,
          );
        case 'evidence_read':
          return _toolEvidenceRead(
            arguments,
            allowEvidenceImages: allowEvidenceImages,
          );
        case 'lore_search':
          return await _toolLoreSearch(
            arguments,
            isActive: activeCheck,
            addCancelListener: addCancelListener,
            removeCancelListener: removeCancelListener,
          );
        case 'lore_read':
          return await _toolLoreRead(
            arguments,
            allowImages: allowImages,
            isActive: activeCheck,
            addCancelListener: addCancelListener,
            removeCancelListener: removeCancelListener,
          );
        case 'asset_import':
          return await _toolAssetImport(
            arguments,
            isActive: activeCheck,
            isWriteLeaseValid: writeLeaseCheck,
          );
        case 'story_patch':
          return await _toolStoryPatch(
            arguments,
            isActive: activeCheck,
            isWriteLeaseValid: writeLeaseCheck,
            onPreviewTokenCreated: onPreviewTokenCreated,
            onPreviewTokenDisposed: onPreviewTokenDisposed,
          );
        default:
          return _toolError('NOT_AUTHORIZED', '工具 $toolName 未授权。');
      }
    } on EditorToolError catch (error) {
      final index = error.failedOpIndex;
      final ops = arguments['operations'];
      final operation =
          index != null && ops is List && index >= 0 && index < ops.length
          ? ops[index]
          : null;
      final example =
          toolName == 'story_patch' &&
              error.code == EditorToolError.invalidOperation &&
              operation is Map
          ? StoryEditorToolRegistry.patchExample(operation['op'])
          : null;
      return StoryToolExecutionResult(
        isError: true,
        payload: {
          'ok': false,
          ...error.toJson(),
          'revision': workspace.revision,
          'exampleOperation': ?example,
        },
      );
    } on LoreProviderException catch (error) {
      return _toolError(error.code, error.message);
    } catch (error) {
      return _toolError('TOOL_FAILED', '$error');
    }
  }

  /// 构建离屏试播请求，自动填充稳定引用映射与默认关键帧采样点。
  PreviewRequest buildPreviewRequest({Map<String, String>? route}) {
    final project = workspace.project;
    final samples = _defaultSamples(project);
    final commandRefByIndex = <int, String>{};
    final beatRefByCoord = <String, String>{};
    var flatIndex = 0;
    for (var s = 0; s < project.scenes.length; s++) {
      final scene = project.scenes[s];
      for (var b = 0; b < scene.beats.length; b++) {
        final beatRef = workspace.refs.beatRefAt(s, b);
        if (beatRef != null) beatRefByCoord['$s.$b'] = beatRef;
        final beat = scene.beats[b];
        for (var c = 0; c < beat.commands.length; c++) {
          final cmdRef = workspace.refs.commandRefAt(s, b, c);
          if (cmdRef != null) commandRefByIndex[flatIndex] = cmdRef;
          flatIndex++;
        }
      }
    }
    final routeByIndex = <int, String>{};
    final routeByRef = <String, String>{};
    if (route != null && route.isNotEmpty) {
      final indexByRef = <String, int>{
        for (final entry in commandRefByIndex.entries) entry.value: entry.key,
      };
      for (final entry in route.entries) {
        final index = indexByRef[entry.key];
        if (index != null) {
          routeByIndex[index] = entry.value;
        } else {
          routeByRef[entry.key] = entry.value;
        }
      }
    }
    final previewRoute = PreviewRoute(
      byCommandIndex: routeByIndex,
      byCommandRef: routeByRef,
    );
    final checks =
        previewChecksProvider?.call(workspace) ?? const PreviewChecks();
    return PreviewRequest(
      project: project,
      revision: workspace.revision,
      range: const PreviewRange(),
      profile: PreviewProfile.export,
      route: previewRoute,
      playback: const PreviewPlaybackSettings(
        typingIntervalMs: 1,
        autoWaitSeconds: 0.02,
      ),
      samples: samples,
      sampleRouteEnd: true,
      width: 960,
      height: 540,
      evidence: const {PreviewEvidenceKind.trace, PreviewEvidenceKind.frames},
      checks: checks,
      maxFrames: 6,
      commandRefByIndex: commandRefByIndex,
      beatRefByCoord: beatRefByCoord,
    );
  }

  /// 执行或复用当前版本与路线的离屏试播。
  Future<PreviewReport?> runPreview({
    Map<String, String>? route,
    bool Function()? isActive,
    void Function(PreviewCancellationToken token)? onPreviewTokenCreated,
    void Function(PreviewCancellationToken token)? onPreviewTokenDisposed,
  }) async {
    final activeCheck = isActive ?? () => true;
    if (!activeCheck()) return null;
    final key = routeKey(route);
    final cached = _currentPreviewForRoute(key);
    if (cached != null) {
      _lastReport = cached;
      onPreviewCompleted?.call(cached, routeKey: key, reused: true);
      return cached;
    }
    final token = PreviewCancellationToken();
    onPreviewTokenCreated?.call(token);
    try {
      final request = buildPreviewRequest(route: route);
      final report = await previewService.run(request, cancelToken: token);
      if (!activeCheck()) return null;
      _previewByRoute[key] = report;
      _lastReport = report;
      onPreviewCompleted?.call(report, routeKey: key, reused: false);
      return report;
    } catch (error) {
      if (!activeCheck()) return null;
      final message = '试播失败：$error';
      _lastPreviewError = message;
      onPreviewError?.call(message);
      return null;
    } finally {
      onPreviewTokenDisposed?.call(token);
    }
  }

  /// 静态校验未通过时返回醒目警告，避免被 `preview.verdict=passed` 掩盖。
  String? staticValidationWarning() {
    final (validation, revision) = validationProvider?.call() ??
        (_lastValidate, _lastValidateRevision);
    if (validation == null ||
        revision != workspace.revision ||
        validation.ok) {
      return null;
    }
    final details = <String>[
      for (final issue in validation.issues) '${issue['message'] ?? '静态校验错误'}',
      for (final issue in validation.missingAssets)
        issue['assetKey'] != null
            ? '缺失素材 ${issue['assetKey']}：${issue['message'] ?? ''}'
            : '${issue['message'] ?? '缺失素材'}',
    ].where((item) => item.trim().isNotEmpty).toList();
    final head = details.take(3).join('；');
    final suffix = details.isEmpty
        ? ''
        : '：$head${details.length > 3 ? ' 等 ${details.length} 项' : ''}';
    return '警告：静态校验未通过（不可视为可交付）$suffix';
  }

  /// 生成供工具返回的试播摘要 JSON 对象。
  Map<String, Object?> buildPreviewSummary(PreviewReport report) {
    final validationWarning = staticValidationWarning();
    final (beats, omittedBeats) = selectedBeatSummaries(report);
    final issues = visiblePreviewIssues(report);
    return {
      'validationWarning': ?validationWarning,
      'reportId': report.reportId,
      'revision': report.revision,
      'status': report.status.name,
      'verdict': report.verdict.name,
      'stale': report.stale,
      'totalDurationMs': report.totalDurationMs,
      'autoSweepMs': report.totalDurationMs,
      'fixedDelayMs': report.fixedDelayMs,
      'estimatedReadingSeconds': report.estimatedReadingSeconds,
      'framesRenderedWithAssets': report.framesRenderedWithAssets,
      'issues': [for (final issue in issues) issue.toJson()],
      'issueTotal': report.issues.length,
      'issuesOmitted': report.issues.length - issues.length,
      'route': report.request.route.toJson(),
      'coveredDecisions': [
        for (final decision in report.coveredDecisions.take(12))
          decision.toJson(),
      ],
      'coveredDecisionTotal': report.coveredDecisions.length,
      'coveredBeatCount': report.coveredBeats.length,
      'beatSummaries': [for (final beat in beats) beat.toJson()],
      'beatSummariesOmitted': omittedBeats,
      'musicAtEnd': report.musicAtEnd,
      'partialVerification': report.partialVerification,
      'skippedVideoCommands': report.skippedVideoCommands,
      'nextCursor': null,
      'truncated':
          report.status == PreviewStatus.truncated ||
          omittedBeats > 0 ||
          report.trace.length > 20 ||
          issues.length < report.issues.length ||
          report.uncoveredDecisions.length > 12 ||
          report.coveredDecisions.length > 12,
      'note':
          '仅覆盖报告中的路线，快扫和作品预计时长均无法验证成片时长。'
          '演出 warning 按意图判断。可用 evidence_read 按 beatRef、commandRef 或时间查询细节。',
      'uncoveredDecisions': [
        for (final decision in report.uncoveredDecisions.take(12))
          decision.toJson(),
      ],
      'uncoveredDecisionTotal': report.uncoveredDecisions.length,
      'conditions': [
        for (final condition in report.conditions) condition.toJson(),
      ],
      if (report.uncheckedConditions.isNotEmpty)
        'uncheckedConditions': report.uncheckedConditions,
      'frames': [
        for (final frame in report.frames)
          {
            'frameId': frame.frameId,
            'timecode': frame.timecode,
            'actualMs': frame.actualMs,
            'beatRef': frame.beatRef,
            'beatLabel': frame.beatLabel,
            'commandRef': frame.commandRef,
            'label': frame.label,
            'hasPng': frame.pngBytes != null && !frame.imageOmitted,
          },
      ],
      'trace': [
        for (final entry in _sliceTraceHeadTail(
          report.trace,
          head: 10,
          tail: 10,
        ))
          {
            'commandRef': entry.commandRef,
            'tag': entry.tag,
            'startMs': entry.startMs,
            'endMs': entry.endMs,
          },
      ],
      'traceTotal': report.trace.length,
      'traceTruncated': report.trace.length > 20,
      if (report.trace.length > 20)
        ..._traceTruncationMeta(report, head: 10, tail: 10),
    };
  }

  /// 过滤并限流试播问题列表：优先保留全部阻断项，非阻断项同码最多 3 条。
  List<PreviewIssue> visiblePreviewIssues(PreviewReport report) {
    final counts = <String, int>{};
    final result = <PreviewIssue>[];
    for (final issue in [
      ...report.blockingIssues,
      ...report.issues.where((issue) => !issue.isBlocking),
    ]) {
      final count = counts[issue.code] ?? 0;
      if ((count >= 3 && !issue.isBlocking) || result.length >= 20) continue;
      counts[issue.code] = count + 1;
      result.add(issue);
    }
    return result;
  }

  /// 挑选最多 8 个分镜摘要，优先保留首尾及本次改动相关分镜。
  (List<PreviewBeatSummary>, int) selectedBeatSummaries(PreviewReport report) {
    final beats = report.beatSummaries;
    if (beats.length <= 8) return (beats, 0);
    final selected = <int>{0, beats.length - 1};
    final edited = <String>{};
    final affectedRefs = affectedBeatRefsProvider?.call() ?? const <String>{};
    for (final ref in affectedRefs) {
      final beat = workspace.refs.beatLocation(ref);
      final command = workspace.refs.commandLocation(ref);
      if (beat != null) {
        edited.add(ref);
      } else if (command != null) {
        final beatRef = workspace.refs.beatRefAt(command.scene, command.beat);
        if (beatRef != null) edited.add(beatRef);
      }
    }
    for (final (index, beat) in beats.indexed) {
      if (selected.length >= 7) break;
      if (!edited.contains(beat.beatRef)) continue;
      selected.add(index);
    }
    for (final index in selected.toList()) {
      if (index > 0 && selected.length < 8) selected.add(index - 1);
      if (index + 1 < beats.length && selected.length < 8) {
        selected.add(index + 1);
      }
    }
    final indexes = selected.toList()..sort();
    return (
      [for (final index in indexes) beats[index]],
      beats.length - indexes.length,
    );
  }

  Future<StoryToolExecutionResult> _toolSourceRead(
    Map<String, Object?> args,
  ) async {
    final ref = _str(args['attachmentRef']) ?? _str(args['ref']);
    if (ref == null || ref.trim().isEmpty) {
      return _toolError(
        'INVALID_OPERATION',
        'source_read 需要 attachmentRef 或 ref。',
      );
    }
    final attachment = attachmentResolver?.call(ref);
    if (attachment != null) {
      final isImage = attachment.mimeType.startsWith('image/');
      final text = attachment.mimeType.startsWith('text/')
          ? utf8.decode(attachment.bytes, allowMalformed: true)
          : null;
      return StoryToolExecutionResult(
        payload: {
          'ref': attachment.id,
          'name': attachment.name,
          'mediaType': attachment.mimeType,
          'sizeBytes': attachment.bytes.length,
          'text': text,
          'note': isImage
              ? '此工具只返回图片元数据。请读取对话中的图片输入。若看不到任务必需的画面，请说明缺项。'
              : text == null
              ? '二进制附件仅返回元数据'
              : '',
        },
      );
    }
    final result = await workspace.sourceRead(
      sessionId: sessionProvider()?.id,
      attachmentRef: ref,
    );
    return StoryToolExecutionResult(
      payload: {
        'ref': result.ref,
        'name': result.name,
        'mediaType': result.mediaType,
        'purpose': result.purpose,
        'sizeBytes': result.sizeBytes,
        'text': result.text,
        'note': result.note,
      },
    );
  }

  Future<StoryToolExecutionResult> _toolStoryRead(
    Map<String, Object?> args,
  ) async {
    final session = sessionProvider();
    final result = await workspace.storyRead(
      sessionId: session?.id,
      view: _str(args['view']) ?? 'outline',
      ref: _str(args['ref']),
      scope: session?.scope,
      cursor: _int(args['cursor']),
      limit: _int(args['limit']),
      compareRevision: _int(args['compareRevision']),
    );
    return StoryToolExecutionResult(
      payload: {
        'view': result.view,
        'revision': result.revision,
        'items': result.items,
        if (result.source != null) 'source': result.source,
        'nextCursor': result.nextCursor,
        'truncated': result.nextCursor != null,
        if (result.lineMap.isNotEmpty) 'lineMap': result.lineMap,
        'note': result.note,
      },
    );
  }

  StoryToolExecutionResult _toolCommandCatalog(Map<String, Object?> args) {
    final rawCommands = args['commands'];
    final commandNames = rawCommands is List
        ? [
            for (final item in rawCommands)
              if (item is String && item.trim().isNotEmpty) item.trim(),
          ]
        : null;
    final query = CommandCatalog.instance.query(
      keyword: _str(args['keyword']),
      category: _str(args['category']),
      commandName: _str(args['command']) ?? _str(args['commandName']),
      commandNames: commandNames,
    );
    return StoryToolExecutionResult(payload: query.toJson());
  }

  Future<StoryToolExecutionResult> _toolAssetSearch(
    Map<String, Object?> args,
  ) async {
    final result = await workspace.assetSearch(
      sessionId: sessionProvider()?.id,
      keyword: _str(args['keyword']),
      type: _str(args['type']),
      category: _str(args['category']),
      includeMaterials: args['includeMaterials'] != false,
      limit: _int(args['limit']),
      cursor: _int(args['cursor']),
    );
    return StoryToolExecutionResult(
      payload: {
        ...result.toJson(),
        'truncated': result.nextCursor != null,
        'nextCursor': result.nextCursor,
      },
    );
  }

  Future<StoryToolExecutionResult> _toolAssetPreview(
    Map<String, Object?> args, {
    required bool allowImages,
    required bool Function() isActive,
  }) async {
    final includeMaterials = args['includeMaterials'] != false;
    final force = args['force'] == true;
    final rawKeys = args['assetKeys'];
    final batchKeys = <String>[];
    final seenBatchKeys = <String>{};
    var truncated = false;
    if (rawKeys is List) {
      for (final item in rawKeys) {
        final trimmed = _str(item);
        if (trimmed == null || !seenBatchKeys.add(trimmed.toLowerCase())) {
          continue;
        }
        if (batchKeys.length >= _maxAssetPreviewThumbnails) {
          truncated = true;
          break;
        }
        batchKeys.add(trimmed);
      }
    }
    if (batchKeys.isNotEmpty) {
      final items = <Map<String, Object?>>[];
      final imageCandidates =
          <({String key, String label, Map<String, Object?> item})>[];
      var alreadyPreviewedCount = 0;
      for (final key in batchKeys) {
        final preview = await workspace.assetPreview(
          sessionId: sessionProvider()?.id,
          assetKey: key,
          includeMaterials: includeMaterials,
        );
        final item = <String, Object?>{'requestedKey': key, ...preview};
        items.add(item);
        if (!allowImages ||
            !preview.containsKey('key') ||
            !_isImageAssetKind(preview['kind'])) {
          continue;
        }
        final normalizedKey = key.toLowerCase();
        if (!force &&
            enableTurnDedupe &&
            _previewedAssetKeysInTurn.contains(normalizedKey)) {
          item['alreadyPreviewedInTurn'] = true;
          alreadyPreviewedCount++;
          continue;
        }
        imageCandidates.add((
          key: key,
          label: _str(preview['semanticLabel']) ?? _str(preview['name']) ?? key,
          item: item,
        ));
      }
      final built = allowImages && imageCandidates.isNotEmpty
          ? await _buildAssetPreviewImages([
              for (final candidate in imageCandidates)
                (key: candidate.key, label: candidate.label),
            ], isActive)
          : _AssetPreviewBuildResult.empty;
      if (built.grid.isNotEmpty) {
        final gridIndexByKey = {
          for (final entry in built.grid)
            entry.key.toLowerCase(): entry.gridIndex,
        };
        for (final candidate in imageCandidates) {
          final gridIndex = gridIndexByKey[candidate.key.toLowerCase()];
          if (gridIndex != null) {
            candidate.item['gridIndex'] = gridIndex;
          }
        }
      }
      final allImageKeysAlreadyPreviewed =
          allowImages && imageCandidates.isEmpty && alreadyPreviewedCount > 0;
      final notes = <String>[
        if (truncated) '每次最多预览 9 个素材键，超出部分已忽略。',
        if (allImageKeysAlreadyPreviewed)
          '本轮已预览过这些素材，无需重复拉图；确需重看可传 force=true。',
      ];
      return StoryToolExecutionResult(
        payload: {
          'ok': true,
          'items': items,
          'visualThumbnailsQueued': built.queued,
          if (built.queued > 0) 'gridMode': built.gridMode,
          if (built.queued > 0)
            'visualGrid': [for (final entry in built.grid) entry.toJson()],
          if (allImageKeysAlreadyPreviewed) 'alreadyPreviewedInTurn': true,
          if (notes.isNotEmpty) 'note': notes.join(' '),
        },
        images: built.images,
        previewVisualEntries: built.grid,
        previewGridMode: built.gridMode,
      );
    }

    final key = _str(args['assetKey']) ?? _str(args['ref']);
    final keyword = _str(args['keyword']);
    final result = await workspace.assetPreview(
      sessionId: sessionProvider()?.id,
      assetKey: key,
      keyword: keyword,
      includeMaterials: includeMaterials,
    );
    var built = _AssetPreviewBuildResult.empty;
    var alreadyPreviewed = false;
    if (allowImages) {
      final candidates = <({String key, String label})>[];
      if (result.containsKey('key') && _isImageAssetKind(result['kind'])) {
        final resolvedKey = key ?? '${result['key']}';
        if (!force &&
            enableTurnDedupe &&
            _previewedAssetKeysInTurn.contains(resolvedKey.toLowerCase())) {
          result['alreadyPreviewedInTurn'] = true;
          alreadyPreviewed = true;
        } else {
          candidates.add((
            key: resolvedKey,
            label:
                _str(result['semanticLabel']) ??
                _str(result['name']) ??
                resolvedKey,
          ));
        }
      } else if (key == null && result['items'] is List) {
        var already = 0;
        for (final item in result['items'] as List) {
          if (item is! Map || !_isImageAssetKind(item['kind'])) continue;
          final itemKey = _str(item['key']);
          if (itemKey == null) continue;
          if (!force &&
              enableTurnDedupe &&
              _previewedAssetKeysInTurn.contains(itemKey.toLowerCase())) {
            item['alreadyPreviewedInTurn'] = true;
            already++;
            continue;
          }
          if (candidates.any(
            (candidate) => candidate.key.toLowerCase() == itemKey.toLowerCase(),
          )) {
            continue;
          }
          candidates.add((
            key: itemKey,
            label: _str(item['semanticLabel']) ?? _str(item['name']) ?? itemKey,
          ));
          if (candidates.length >= _maxAssetPreviewThumbnails) break;
        }
        if (candidates.isEmpty && already > 0) {
          alreadyPreviewed = true;
          result['alreadyPreviewedInTurn'] = true;
        }
      }
      if (candidates.isNotEmpty) {
        built = await _buildAssetPreviewImages(candidates, isActive);
      }
    }
    if (built.queued > 0) {
      return StoryToolExecutionResult(
        payload: {
          ...result,
          'visualThumbnailsQueued': built.queued,
          'gridMode': built.gridMode,
          'visualGrid': [for (final entry in built.grid) entry.toJson()],
        },
        images: built.images,
        previewVisualEntries: built.grid,
        previewGridMode: built.gridMode,
      );
    }
    if (alreadyPreviewed) {
      final existingNote = _str(result['note']);
      const hint = '本轮已预览过该素材，无需重复拉图；确需重看可传 force=true。';
      return StoryToolExecutionResult(
        payload: {
          ...result,
          'visualThumbnailsQueued': 0,
          'alreadyPreviewedInTurn': true,
          'note': existingNote == null ? hint : '$existingNote $hint',
        },
      );
    }
    return StoryToolExecutionResult(
      payload: {...result, 'visualThumbnailsQueued': 0},
    );
  }

  Future<_AssetPreviewBuildResult> _buildAssetPreviewImages(
    List<({String key, String label})> candidates,
    bool Function() isActive,
  ) async {
    if (candidates.isEmpty || !isActive()) {
      return _AssetPreviewBuildResult.empty;
    }
    final unique = <String, ({String key, String label})>{};
    for (final candidate in candidates) {
      final trimmed = candidate.key.trim();
      if (trimmed.isEmpty) continue;
      unique.putIfAbsent(
        trimmed.toLowerCase(),
        () => (key: trimmed, label: candidate.label),
      );
    }
    if (unique.isEmpty) return _AssetPreviewBuildResult.empty;

    final deadline = DateTime.now().add(_assetPreviewThumbnailTimeout);
    final loaded = await Future.wait<_LoadedAssetPreviewThumb?>(
      unique.values.map((candidate) async {
        try {
          final localAsset =
              workspace.project.assets[candidate.key] ??
              workspace.stagedAssets[candidate.key];
          Uint8List? rawBytes;
          if (localAsset != null) {
            if (!localAsset.isImage || localAsset.bytes.isEmpty) return null;
            rawBytes = localAsset.bytes;
          } else if (assetThumbnailLoader != null) {
            final remaining = deadline.difference(DateTime.now());
            if (remaining <= Duration.zero) return null;
            rawBytes = await assetThumbnailLoader!(
              candidate.key,
            ).timeout(remaining);
          }
          if (rawBytes == null || rawBytes.isEmpty) return null;
          final jpeg = await _runEncodeAssetThumbnailJpeg(rawBytes);
          if (jpeg == null || jpeg.isEmpty) return null;
          return _LoadedAssetPreviewThumb(
            key: candidate.key,
            label: candidate.label,
            bytes: jpeg,
          );
        } catch (_) {
          // 单张缩略图加载超时、失败或解码失败时降级为纯文本元数据。
          return null;
        }
      }),
    );
    if (!isActive()) return _AssetPreviewBuildResult.empty;
    final thumbs = <_LoadedAssetPreviewThumb>[for (final item in loaded) ?item];
    if (thumbs.isEmpty) return _AssetPreviewBuildResult.empty;

    final grid = <StoryAssetPreviewVisualEntry>[
      for (final (index, thumb) in thumbs.indexed)
        StoryAssetPreviewVisualEntry(
          gridIndex: index + 1,
          key: thumb.key,
          label: thumb.label,
        ),
    ];
    final StoryToolImageOutput output;
    final String gridMode;
    if (thumbs.length == 1) {
      final single = thumbs.single;
      gridMode = 'single';
      output = StoryToolImageOutput(
        bytes: single.bytes,
        mimeType: 'image/jpeg',
        label: single.key,
        metadata: <String, Object?>{
          'gridMode': gridMode,
          'entries': [for (final entry in grid) entry.toJson()],
        },
      );
    } else {
      final encodedThumbs = [for (final thumb in thumbs) thumb.bytes];
      final sheetBytes = await _runBuildAssetContactSheetJpeg(encodedThumbs);
      if (!isActive()) return _AssetPreviewBuildResult.empty;
      if (sheetBytes == null || sheetBytes.isEmpty) {
        return _AssetPreviewBuildResult.empty;
      }
      gridMode = 'contact_sheet';
      output = StoryToolImageOutput(
        bytes: sheetBytes,
        mimeType: 'image/jpeg',
        label: 'contact_sheet',
        metadata: <String, Object?>{
          'gridMode': gridMode,
          'entries': [for (final entry in grid) entry.toJson()],
        },
      );
    }
    if (enableTurnDedupe) {
      for (final thumb in thumbs) {
        _previewedAssetKeysInTurn.add(thumb.key.toLowerCase());
      }
    }
    return _AssetPreviewBuildResult(
      queued: thumbs.length,
      gridMode: gridMode,
      grid: grid,
      images: [output],
    );
  }

  Future<StoryToolExecutionResult> _toolStoryValidate() async {
    final result = await workspace.storyValidate(
      sessionId: sessionProvider()?.id,
    );
    _lastValidate = result;
    _lastValidateRevision = workspace.revision;
    onValidationCompleted?.call(result);
    return StoryToolExecutionResult(
      payload: result.toJson(),
      validateResult: result,
    );
  }

  Future<StoryToolExecutionResult> _toolStoryPreview(
    Map<String, Object?> args, {
    required bool Function() isActive,
    void Function(PreviewCancellationToken token)? onPreviewTokenCreated,
    void Function(PreviewCancellationToken token)? onPreviewTokenDisposed,
  }) async {
    final rawRoute = args['route'];
    final route = <String, String>{};
    if (rawRoute != null && rawRoute is! Map) {
      return _toolError('INVALID_OPERATION', 'route 应为指令引用到选项值的对象。');
    }
    if (rawRoute is Map) {
      for (final entry in rawRoute.entries) {
        final key = _str(entry.key);
        final value = _str(entry.value);
        final location = key == null
            ? null
            : workspace.refs.commandLocation(key);
        final command = location == null
            ? null
            : workspace
                  .project
                  .scenes[location.scene]
                  .beats[location.beat]
                  .commands[location.command];
        if ((command?.parsedRaw?.tag ?? command?.tag) != 'decision' ||
            value == null) {
          return _toolError(
            'INVALID_OPERATION',
            '路线键必须是当前作品的 decision 指令引用，值须为非空选项字符串。请用 story_read 核对 $key。',
          );
        }
        route[key!] = value;
      }
    }
    final cached = _currentPreviewForRoute(routeKey(route));
    final report = await runPreview(
      route: route.isEmpty ? null : route,
      isActive: isActive,
      onPreviewTokenCreated: onPreviewTokenCreated,
      onPreviewTokenDisposed: onPreviewTokenDisposed,
    );
    if (report == null) {
      return _toolError('PREVIEW_FAILED', _lastPreviewError ?? '试播失败');
    }
    final reused = identical(cached, report);
    return StoryToolExecutionResult(
      payload: {
        'ok': true,
        'preview': buildPreviewSummary(report),
        if (reused) 'note': '已复用当前版本和路线的试播证据。可调用 evidence_read 核对细节。',
      },
      previewReport: report,
      reusedPreview: reused,
    );
  }

  StoryToolExecutionResult _toolEvidenceRead(
    Map<String, Object?> args, {
    required bool allowEvidenceImages,
  }) {
    final reportId = _str(args['reportId']) ?? lastReport?.reportId;
    if (reportId == null || reportId.isEmpty) {
      return _toolError('INVALID_OPERATION', '缺少 reportId。');
    }
    final frameId = _str(args['frameId']);
    final includeImage = args['includeImage'] == true;
    final wantsImage =
        allowEvidenceImages &&
        includeImage &&
        frameId != null &&
        frameId.isNotEmpty;
    final slice = previewService.evidenceRead(
      reportId,
      fromMs: _num(args['fromMs']),
      toMs: _num(args['toMs']),
      frameId: frameId,
      commandIndex: _int(args['commandIndex']),
      commandRef: _str(args['commandRef']),
      beatRef: _str(args['beatRef']),
      includePng: wantsImage,
    );
    final images = <StoryToolImageOutput>[];
    if (wantsImage) {
      for (final frame in slice.frames) {
        final png = frame.pngBytes;
        if (png == null || png.isEmpty || frame.imageOmitted) continue;
        images.add(
          StoryToolImageOutput(
            bytes: png,
            mimeType: 'image/png',
            label: frame.frameId,
            frameId: frame.frameId,
            metadata: <String, Object?>{
              'reportId': slice.reportId,
              'frameId': frame.frameId,
              'beatRef': frame.beatRef,
              'commandRef': frame.commandRef,
              'timecode': frame.timecode,
            },
          ),
        );
      }
    }
    return StoryToolExecutionResult(
      payload: slice.toJson(),
      images: images,
    );
  }

  /// 执行只读考据工具（`lore_search` / `lore_read`），供工作区与 MCP 全局模式复用。
  static Future<StoryToolExecutionResult> executeLoreTool({
    required EditorLoreProvider? loreProvider,
    required String toolName,
    required Map<String, Object?> arguments,
    bool allowImages = false,
    bool Function()? isActive,
    void Function(void Function() listener)? addCancelListener,
    void Function(void Function() listener)? removeCancelListener,
    Map<String, int>? dedupeCounts,
  }) async {
    final activeCheck = isActive ?? () => true;
    try {
      if (toolName == 'lore_search') {
        return await _executeLoreSearch(
          loreProvider: loreProvider,
          args: arguments,
          isActive: activeCheck,
          addCancelListener: addCancelListener,
          removeCancelListener: removeCancelListener,
          dedupeCounts: dedupeCounts,
        );
      }
      if (toolName == 'lore_read') {
        return await _executeLoreRead(
          loreProvider: loreProvider,
          args: arguments,
          allowImages: allowImages,
          isActive: activeCheck,
          addCancelListener: addCancelListener,
          removeCancelListener: removeCancelListener,
          dedupeCounts: dedupeCounts,
        );
      }
      return _toolError('NOT_AUTHORIZED', '工具 $toolName 不是受支持的考据工具。');
    } on LoreProviderException catch (error) {
      return _toolError(error.code, error.message);
    } catch (error) {
      return _toolError('TOOL_FAILED', '$error');
    }
  }

  Future<StoryToolExecutionResult> _toolLoreSearch(
    Map<String, Object?> args, {
    required bool Function() isActive,
    void Function(void Function() listener)? addCancelListener,
    void Function(void Function() listener)? removeCancelListener,
  }) => _executeLoreSearch(
    loreProvider: loreProvider,
    args: args,
    isActive: isActive,
    addCancelListener: addCancelListener,
    removeCancelListener: removeCancelListener,
    dedupeCounts: enableTurnDedupe ? _loreCallCountsInTurn : null,
  );

  static Future<StoryToolExecutionResult> _executeLoreSearch({
    required EditorLoreProvider? loreProvider,
    required Map<String, Object?> args,
    required bool Function() isActive,
    void Function(void Function() listener)? addCancelListener,
    void Function(void Function() listener)? removeCancelListener,
    Map<String, int>? dedupeCounts,
  }) async {
    final provider = loreProvider;
    if (provider == null) {
      return _toolError('NOT_AUTHORIZED', 'lore_search 未配置本地档案检索。');
    }
    final rawScope = args['scope'];
    final scope = rawScope == null
        ? LoreSearchScope.all
        : switch (_str(rawScope)) {
            'all' => LoreSearchScope.all,
            'dialogue' => LoreSearchScope.dialogue,
            'story' => LoreSearchScope.story,
            'character' => LoreSearchScope.character,
            _ => null,
          };
    if (scope == null) {
      return _toolError(
        'INVALID_OPERATION',
        'scope 仅支持 all / dialogue / story / character。',
      );
    }
    final rawLineTypes = args['lineTypes'];
    if (rawLineTypes != null && rawLineTypes is! List) {
      return _toolError('INVALID_OPERATION', 'lineTypes 必须是字符串数组。');
    }
    final lineTypes = rawLineTypes is List
        ? <String>[
            for (final item in rawLineTypes)
              if (item is String && item.trim().isNotEmpty) item.trim(),
          ]
        : const <String>[];
    final rawSourceTypes = args['sourceTypes'];
    if (rawSourceTypes != null && rawSourceTypes is! List) {
      return _toolError('INVALID_OPERATION', 'sourceTypes 必须是字符串数组。');
    }
    final sourceTypes = rawSourceTypes is List
        ? <String>[
            for (final item in rawSourceTypes)
              if (item is String && item.trim().isNotEmpty) item.trim(),
          ]
        : const <String>[];
    for (final s in sourceTypes) {
      if (!const {
        'story',
        'module',
        'voice',
        'skin',
        'roguelike',
        'music',
        'comic',
      }.contains(s.toLowerCase())) {
        return _toolError(
          'INVALID_OPERATION',
          'sourceTypes 仅支持 story / module / voice / skin / roguelike / music / comic：$s',
        );
      }
    }
    final sort = args['sort'] == null ? 'relevance' : _str(args['sort']);
    if (sort != 'relevance' && sort != 'storyOrder') {
      return _toolError(
        'INVALID_OPERATION',
        'sort 仅支持 relevance / storyOrder。',
      );
    }
    final query = _str(args['query']) ?? '';
    final chapter = _str(args['chapter']);
    final groupType = _str(args['groupType']);
    final speaker = _str(args['speaker']);
    final personId = _str(args['personId']);
    final formId = _str(args['formId']);
    if (query.isEmpty &&
        chapter == null &&
        groupType == null &&
        speaker == null &&
        personId == null &&
        formId == null &&
        sourceTypes.isEmpty) {
      return _toolError(
        'INVALID_OPERATION',
        'lore_search 至少需要 query、chapter、groupType、speaker、personId、formId 或 sourceTypes 之一。',
      );
    }
    final limit = math.min(20, math.max(1, _int(args['limit']) ?? 8));
    final maxHitsPerStory = math.min(
      5,
      math.max(1, _int(args['maxHitsPerStory']) ?? 3),
    );
    final request = LoreSearchRequest(
      scope: scope,
      query: query,
      chapter: chapter,
      groupType: groupType,
      speaker: speaker,
      personId: personId,
      formId: formId,
      lineTypes: lineTypes,
      sourceTypes: sourceTypes,
      sort: sort!,
      limit: limit,
      maxHitsPerStory: maxHitsPerStory,
    );
    final dedupeKey = _loreDedupeKey('lore_search', args);
    final duplicate = _duplicateLoreNotice(
      'lore_search',
      dedupeKey,
      dedupeCounts,
    );
    if (duplicate != null) return duplicate;
    return _executeLoreCall(
      dedupeKey,
      dedupeCounts: dedupeCounts,
      isActive: isActive,
      addCancelListener: addCancelListener,
      removeCancelListener: removeCancelListener,
      invoke: (token) async {
        final result = await provider.search(request, cancelToken: token);
        return result.toJson();
      },
    );
  }

  Future<StoryToolExecutionResult> _toolLoreRead(
    Map<String, Object?> args, {
    required bool allowImages,
    required bool Function() isActive,
    void Function(void Function() listener)? addCancelListener,
    void Function(void Function() listener)? removeCancelListener,
  }) => _executeLoreRead(
    loreProvider: loreProvider,
    args: args,
    allowImages: allowImages,
    isActive: isActive,
    addCancelListener: addCancelListener,
    removeCancelListener: removeCancelListener,
    dedupeCounts: enableTurnDedupe ? _loreCallCountsInTurn : null,
  );

  static Future<StoryToolExecutionResult> _executeLoreRead({
    required EditorLoreProvider? loreProvider,
    required Map<String, Object?> args,
    bool allowImages = false,
    required bool Function() isActive,
    void Function(void Function() listener)? addCancelListener,
    void Function(void Function() listener)? removeCancelListener,
    Map<String, int>? dedupeCounts,
  }) async {
    final provider = loreProvider;
    if (provider == null) {
      return _toolError('NOT_AUTHORIZED', 'lore_read 未配置本地档案检索。');
    }
    final target = _str(args['target']);
    if (target != 'story' &&
        target != 'character' &&
        target != 'roguelike' &&
        target != 'music' &&
        target != 'comic') {
      return _toolError(
        'INVALID_OPERATION',
        'target 必填，仅支持 story / character / roguelike / music / comic。',
      );
    }
    if (target == 'story') {
      final storyPath = _str(args['storyPath']);
      if (storyPath == null) {
        return _toolError('INVALID_OPERATION', 'target=story 时 storyPath 必填。');
      }
      final view = args['view'] == null
          ? LoreStoryReadView.text
          : switch (_str(args['view'])) {
              'text' => LoreStoryReadView.text,
              'raw' => LoreStoryReadView.raw,
              _ => null,
            };
      if (view == null) {
        return _toolError('INVALID_OPERATION', 'view 仅支持 text / raw。');
      }
      final limit = view == LoreStoryReadView.raw
          ? math.min(120, math.max(1, _int(args['limit']) ?? 60))
          : math.min(100, math.max(1, _int(args['limit']) ?? 40));
      final before = math.min(60, math.max(0, _int(args['before']) ?? 20));
      final after = math.min(80, math.max(0, _int(args['after']) ?? 40));
      final startIndex = math.max(0, _int(args['startIndex']) ?? 0);
      final startCommandIndex = math.max(
        0,
        _int(args['startCommandIndex']) ?? 0,
      );
      final request = LoreStoryReadRequest(
        storyPath: storyPath,
        view: view,
        anchorCommandIndex: _int(args['anchorCommandIndex']),
        anchorLineIndex: _int(args['anchorLineIndex']),
        before: before,
        after: after,
        startIndex: startIndex,
        startCommandIndex: startCommandIndex,
        limit: limit,
      );
      final dedupeKey = _loreDedupeKey('lore_read', args);
      final duplicate = _duplicateLoreNotice(
        'lore_read',
        dedupeKey,
        dedupeCounts,
      );
      if (duplicate != null) return duplicate;
      return _executeLoreCall(
        dedupeKey,
        dedupeCounts: dedupeCounts,
        isActive: isActive,
        addCancelListener: addCancelListener,
        removeCancelListener: removeCancelListener,
        invoke: (token) async {
          final result = await provider.readStory(request, cancelToken: token);
          return result.toJson();
        },
      );
    }
    if (target == 'roguelike') {
      final topicId = _str(args['topicId']);
      final entryId = _str(args['entryId']);
      final section = args['section'] == null
          ? LoreRoguelikeSection.summary
          : switch (_str(args['section'])) {
              'summary' => LoreRoguelikeSection.summary,
              'relics' || 'relic' => LoreRoguelikeSection.relics,
              'squads' || 'squad' => LoreRoguelikeSection.squads,
              'endings' || 'ending' => LoreRoguelikeSection.endings,
              _ => null,
            };
      if (section == null) {
        return _toolError(
          'INVALID_OPERATION',
          'target=roguelike 时 section 仅支持 summary / relics / squads / endings。',
        );
      }
      final cursor = math.max(0, _int(args['cursor']) ?? 0);
      final limit = math.min(50, math.max(1, _int(args['limit']) ?? 20));
      final request = LoreRoguelikeReadRequest(
        topicId: topicId,
        section: section,
        entryId: entryId,
        cursor: cursor,
        limit: limit,
        maxCharsBudget: _loreResultBudget,
      );
      final dedupeKey = _loreDedupeKey('lore_read', args);
      final duplicate = _duplicateLoreNotice(
        'lore_read',
        dedupeKey,
        dedupeCounts,
      );
      if (duplicate != null) return duplicate;
      return _executeLoreCall(
        dedupeKey,
        dedupeCounts: dedupeCounts,
        isActive: isActive,
        addCancelListener: addCancelListener,
        removeCancelListener: removeCancelListener,
        pageCursor: cursor,
        pagedListKey: 'items',
        invoke: (token) async {
          final result = await provider.readRoguelike(
            request,
            cancelToken: token,
          );
          return result.toJson();
        },
      );
    }
    if (target == 'music') {
      final albumCid = _str(args['albumCid']);
      final songCid = _str(args['songCid']);
      final cursor = math.max(0, _int(args['cursor']) ?? 0);
      final limit = math.min(50, math.max(1, _int(args['limit']) ?? 20));
      final request = LoreMusicReadRequest(
        albumCid: albumCid,
        songCid: songCid,
        cursor: cursor,
        limit: limit,
        maxCharsBudget: _loreResultBudget,
      );
      final dedupeKey = _loreDedupeKey('lore_read', args);
      final duplicate = _duplicateLoreNotice(
        'lore_read',
        dedupeKey,
        dedupeCounts,
      );
      if (duplicate != null) return duplicate;
      return _executeLoreCall(
        dedupeKey,
        dedupeCounts: dedupeCounts,
        isActive: isActive,
        addCancelListener: addCancelListener,
        removeCancelListener: removeCancelListener,
        pageCursor: cursor,
        pagedListKey: (songCid == null || songCid.isEmpty)
            ? ((albumCid == null || albumCid.isEmpty) ? 'albums' : 'songs')
            : null,
        invoke: (token) async {
          final result = await provider.readMusic(request, cancelToken: token);
          return result.toJson();
        },
      );
    }
    if (target == 'comic') {
      final comicCid = _str(args['comicCid']);
      final episodeCid = _str(args['episodeCid']);
      final startPage = math.max(1, _int(args['startPage']) ?? 1);
      final pageCount = math.min(6, math.max(1, _int(args['pageCount']) ?? 4));
      final rawPageNumbers = args['pageNumbers'];
      if (rawPageNumbers != null && rawPageNumbers is! List) {
        return _toolError('INVALID_OPERATION', 'pageNumbers 必须是正整数数组。');
      }
      final pageNumbers = <int>[];
      if (rawPageNumbers is List) {
        for (final item in rawPageNumbers) {
          final parsed = _int(item);
          if (parsed == null || parsed < 1) {
            return _toolError('INVALID_OPERATION', 'pageNumbers 仅支持正整数页码。');
          }
          pageNumbers.add(parsed);
        }
      }
      final rawDetailMode = args['detailMode'];
      final detailMode = rawDetailMode == null
          ? LoreComicDetailMode.sheet
          : switch (_str(rawDetailMode)) {
              'sheet' => LoreComicDetailMode.sheet,
              'single' => LoreComicDetailMode.single,
              _ => null,
            };
      if (detailMode == null) {
        return _toolError(
          'INVALID_OPERATION',
          'detailMode 仅支持 sheet / single。',
        );
      }
      final requestedIncludeImages = args['includeImages'] is bool
          ? args['includeImages'] as bool
          : episodeCid != null;
      final effectiveIncludeImages =
          episodeCid != null && requestedIncludeImages && allowImages;
      final cursor = math.max(0, _int(args['cursor']) ?? 0);
      final limit = math.min(50, math.max(1, _int(args['limit']) ?? 20));
      final request = LoreComicReadRequest(
        comicCid: comicCid,
        episodeCid: episodeCid,
        startPage: startPage,
        pageCount: pageCount,
        pageNumbers: pageNumbers,
        includeImages: effectiveIncludeImages,
        detailMode: detailMode,
        cursor: cursor,
        limit: limit,
        maxCharsBudget: _loreResultBudget,
      );
      final dedupeKey = _loreDedupeKey('lore_read', args);
      final duplicate = _duplicateLoreNotice(
        'lore_read',
        dedupeKey,
        dedupeCounts,
      );
      if (duplicate != null) return duplicate;
      final token = LoreCancelToken();
      void onCancel() => token.cancel();
      addCancelListener?.call(onCancel);
      try {
        if (token.isCancelled || !isActive()) {
          return _toolError('CANCELLED', '运行已停止，已取消档案读取。');
        }
        final result = await provider.readComic(request, cancelToken: token);
        if (token.isCancelled || !isActive()) {
          return _toolError('CANCELLED', '运行已停止，已取消档案读取。');
        }
        final payload = Map<String, Object?>.of(result.toJson());
        final notices = <String>[
          for (final n in result.notices) n,
        ];
        final images = <StoryToolImageOutput>[];
        final visualEntries = <StoryAssetPreviewVisualEntry>[];
        var gridMode = '';

        if (episodeCid != null) {
          payload['visionSupported'] = allowImages;
          if (requestedIncludeImages && !allowImages) {
            payload['imagesReturned'] = 0;
            notices.add(
              '当前模型不支持图片多模态理解，未拉取漫画页面图像；如需查看画面与气泡对白，请切换支持视觉的多模态模型。',
            );
          } else if (effectiveIncludeImages && result.rawPages.isNotEmpty) {
            final isSingle =
                result.rawPages.length == 1 ||
                detailMode == LoreComicDetailMode.single;
            final tallStrip = result.comicType == 3;
            Uint8List? encodedJpeg;
            if (isSingle) {
              final page = result.rawPages.first;
              encodedJpeg = await _runEncodeComicSinglePageJpeg(page.bytes);
              if (encodedJpeg != null && encodedJpeg.isNotEmpty) {
                gridMode = 'comic_single';
                visualEntries.add(
                  StoryAssetPreviewVisualEntry(
                    gridIndex: page.pageNum,
                    key: 'P${page.pageNum}',
                    label:
                        '第 ${page.pageNum} 页${page.doublePage ? '（跨页）' : ''}',
                  ),
                );
              }
            } else {
              encodedJpeg = await _runBuildComicContactSheetJpeg([
                for (final p in result.rawPages)
                  (pageNum: p.pageNum, bytes: p.bytes),
              ], tallStrip: tallStrip);
              if (encodedJpeg != null && encodedJpeg.isNotEmpty) {
                gridMode = 'comic_contact_sheet';
                for (final p in result.rawPages) {
                  visualEntries.add(
                    StoryAssetPreviewVisualEntry(
                      gridIndex: p.pageNum,
                      key: 'P${p.pageNum}',
                      label: '第 ${p.pageNum} 页${p.doublePage ? '（跨页）' : ''}',
                    ),
                  );
                }
              }
            }
            if (token.isCancelled || !isActive()) {
              return _toolError('CANCELLED', '运行已停止，已取消档案读取。');
            }
            if (encodedJpeg != null && encodedJpeg.isNotEmpty) {
              final rangeLabel = visualEntries.length == 1
                  ? visualEntries.first.key
                  : '${visualEntries.first.key}-${visualEntries.last.key}';
              final titleLabel =
                  '${result.comicTitle ?? comicCid} ${result.episodeLabel ?? episodeCid} $rangeLabel'
                      .trim();
              images.add(
                StoryToolImageOutput(
                  bytes: encodedJpeg,
                  mimeType: 'image/jpeg',
                  label: titleLabel,
                  metadata: {
                    'kind': gridMode,
                    'comicCid': comicCid,
                    'comicTitle': result.comicTitle ?? '',
                    'episodeCid': episodeCid,
                    'episodeLabel': result.episodeLabel ?? '',
                    'direction': result.direction ?? 'right',
                    'totalPages': result.totalPages ?? 0,
                  },
                ),
              );
              payload['imagesReturned'] = 1;
              payload['visualMode'] = gridMode;
              payload['visualGrid'] = [
                for (final e in visualEntries) e.toJson(),
              ];
              final isRtl = (result.direction ?? '').toLowerCase() == 'left';
              payload['readingOrderHint'] = isRtl
                  ? '拼图格按左上角页码 P1/P2... 从小到大顺序阅读；本漫为日漫右向左排版，单页内分镜与对白气泡请按右上→左下顺序阅读。若局部小字模糊，可对该页传 detailMode="single" 与 pageNumbers=[页码] 查看高清大图。'
                  : '拼图格按左上角页码 P1/P2... 从小到大顺序阅读；若局部小字模糊，可对该页传 detailMode="single" 与 pageNumbers=[页码] 查看高清大图。';
            } else {
              payload['imagesReturned'] = 0;
              notices.add('漫画页面拼图编码失败，请重试或改用单页模式读取。');
            }
          } else {
            payload['imagesReturned'] = 0;
          }
        }
        if (notices.isNotEmpty) payload['notices'] = notices;

        final bounded = _boundLorePayload(
          payload,
          pageCursor: cursor,
          pagedListKey: episodeCid == null
              ? ((comicCid == null || comicCid.isEmpty) ? 'comics' : 'episodes')
              : null,
        );
        if (bounded == null) {
          return _toolError(
            'RESULT_TOO_LARGE',
            '结果过大且无法安全裁剪，请收窄检索条件或分页读取。',
          );
        }
        if (dedupeCounts != null) {
          dedupeCounts[dedupeKey] = (dedupeCounts[dedupeKey] ?? 0) + 1;
        }
        return StoryToolExecutionResult(
          payload: bounded.$1,
          jsonText: bounded.$2,
          images: images,
          previewVisualEntries: visualEntries,
          previewGridMode: gridMode,
        );
      } finally {
        removeCancelListener?.call(onCancel);
      }
    }
    final personId = _str(args['personId']);
    if (personId == null) {
      return _toolError('INVALID_OPERATION', 'target=character 时 personId 必填。');
    }
    final section = args['section'] == null
        ? LoreCharacterSection.all
        : switch (_str(args['section'])) {
            'all' => LoreCharacterSection.all,
            'profile' => LoreCharacterSection.profile,
            'appearances' => LoreCharacterSection.appearances,
            'modules' => LoreCharacterSection.modules,
            'voices' => LoreCharacterSection.voices,
            'skins' => LoreCharacterSection.skins,
            _ => null,
          };
    if (section == null) {
      return _toolError(
        'INVALID_OPERATION',
        'section 仅支持 all / profile / appearances / modules / voices / skins。',
      );
    }
    final formId = _str(args['formId']);
    final entryId = _str(args['entryId']);
    final cursor = math.max(0, _int(args['cursor']) ?? 0);
    final limit = math.min(50, math.max(1, _int(args['limit']) ?? 20));
    final request = LoreCharacterReadRequest(
      personId: personId,
      section: section,
      formId: formId,
      entryId: entryId,
      cursor: cursor,
      limit: limit,
      maxCharsBudget: _loreResultBudget,
    );
    final dedupeKey = _loreDedupeKey('lore_read', args);
    final duplicate = _duplicateLoreNotice(
      'lore_read',
      dedupeKey,
      dedupeCounts,
    );
    if (duplicate != null) return duplicate;
    final pagedListKey = switch (section) {
      LoreCharacterSection.all || LoreCharacterSection.appearances =>
        'appearances',
      LoreCharacterSection.modules => 'modules',
      LoreCharacterSection.voices => 'voices',
      LoreCharacterSection.skins => 'skins',
      LoreCharacterSection.profile => null,
    };
    return _executeLoreCall(
      dedupeKey,
      dedupeCounts: dedupeCounts,
      isActive: isActive,
      addCancelListener: addCancelListener,
      removeCancelListener: removeCancelListener,
      pageCursor: cursor,
      pagedListKey: pagedListKey,
      invoke: (token) async {
        final result = await provider.readCharacter(
          request,
          cancelToken: token,
        );
        return result.toJson();
      },
    );
  }

  Future<StoryToolExecutionResult> _toolAssetImport(
    Map<String, Object?> args, {
    required bool Function() isActive,
    required bool Function() isWriteLeaseValid,
  }) async {
    if (!isWriteLeaseValid()) {
      return _toolError('NOT_AUTHORIZED', '当前会话无写入许可、已停止或写租约已被接管。');
    }
    final session = sessionProvider();
    if (session == null || session.leaseToken == null) {
      return _toolError('NOT_AUTHORIZED', '当前会话无写入许可、已停止或写租约已被接管。');
    }
    if (assetImportMode == StoryAssetImportMode.filePath) {
      final filePath = _str(args['filePath']) ?? _str(args['directoryPath']);
      if (filePath == null || filePath.trim().isEmpty) {
        return _toolError('INVALID_OPERATION', 'asset_import 需要 filePath。');
      }
      final result = await workspace.assetImport(
        sessionId: session.id,
        leaseToken: session.leaseToken!,
        directoryPath: filePath,
        name: _str(args['name']),
      );
      if (!isActive()) {
        return _toolError('SESSION_REVOKED', '运行已终止，导入结果未生效。');
      }
      return StoryToolExecutionResult(
        payload: {'ok': true, ...result.toJson()},
      );
    }

    if (_str(args['directoryPath']) != null || _str(args['filePath']) != null) {
      return _toolError('NOT_AUTHORIZED', '内置 Agent 不允许导入任意磁盘路径。');
    }
    final ref = _str(args['attachmentRef']) ?? _str(args['ref']);
    if (ref == null || ref.trim().isEmpty) {
      return _toolError('INVALID_OPERATION', 'asset_import 需要 attachmentRef。');
    }
    final attachment = attachmentResolver?.call(ref);
    if (attachment == null) {
      return _toolError('NOT_AUTHORIZED', '附件未在本轮登记，禁止导入素材库。');
    }
    if (!attachment.canImportAsProjectAsset) {
      return _toolError(
        'NOT_AUTHORIZED',
        attachment.importDeniedMessage ??
            '附件 ${attachment.id} 仅用于理解/参考，未标注为作品素材，禁止写入素材库。',
      );
    }
    final result = await workspace.assetImport(
      sessionId: session.id,
      leaseToken: session.leaseToken!,
      bytes: attachment.bytes,
      name: attachment.name,
    );
    if (!isActive()) {
      return _toolError('SESSION_REVOKED', '运行已终止，导入结果未生效。');
    }
    return StoryToolExecutionResult(
      payload: {
        'ok': true,
        'assetKey': result.assetKey,
        'name': result.name,
        'sizeBytes': result.sizeBytes,
        'reused': result.reused,
      },
    );
  }

  Future<StoryToolExecutionResult> _toolStoryPatch(
    Map<String, Object?> args, {
    required bool Function() isActive,
    required bool Function() isWriteLeaseValid,
    void Function(PreviewCancellationToken token)? onPreviewTokenCreated,
    void Function(PreviewCancellationToken token)? onPreviewTokenDisposed,
  }) async {
    // 写前再次核对有效性、写入许可与租约；即使版本号未变，被接管也拒绝。
    if (!isActive() || !isWriteLeaseValid()) {
      return _toolError('NOT_AUTHORIZED', '当前会话无写入许可、已停止或写租约已被接管，拒绝写入。');
    }
    final rawOps = args['operations'];
    if (rawOps is! List) {
      return _toolError('INVALID_OPERATION', 'story_patch 需要 operations 数组。');
    }
    final operations = <Map<String, Object?>>[];
    for (final item in rawOps) {
      if (item is! Map) {
        return _toolError('INVALID_OPERATION', 'operations 中的每个操作必须是对象。');
      }
      operations.add(item.map((key, value) => MapEntry(key.toString(), value)));
    }
    final dryRun = args['dryRun'] == true;
    final baseRevision = _int(args['baseRevision']);
    if (baseRevision == null) {
      // 不回退当前版本号：漏传时拿最新版本提交旧计划会绕过冲突检测，静默覆盖手改。
      return _toolError(
        'INVALID_OPERATION',
        'story_patch 必须携带 baseRevision（从 story_read 获取的当前作品版本号）。',
      );
    }
    final requestId = _str(args['requestId']);

    if (!dryRun) {
      await onBeforePatchApply?.call();
      if (!isActive() || !isWriteLeaseValid()) {
        return _toolError('NOT_AUTHORIZED', '当前会话无写入许可、已停止或写租约已被接管，拒绝写入。');
      }
      final gateResult = onBeforePatchCheck?.call();
      if (gateResult != null) return gateResult;
      await onBeforeFirstWrite?.call();
      if (!isActive() || !isWriteLeaseValid()) {
        return _toolError('NOT_AUTHORIZED', '当前会话无写入许可、已停止或写租约已被接管，拒绝写入。');
      }
    }

    final session = sessionProvider();
    if (session == null || session.leaseToken == null) {
      return _toolError('NOT_AUTHORIZED', '当前会话无写入许可、已停止或写租约已被接管，拒绝写入。');
    }
    final outcome = await workspace.applyPatch(
      sessionId: session.id,
      leaseToken: session.leaseToken!,
      baseRevision: baseRevision,
      operations: operations,
      requestId: requestId,
      dryRun: dryRun,
    );
    if (!isActive()) {
      return _toolError('SESSION_REVOKED', '运行已终止，迟到写入结果被丢弃。');
    }

    Map<String, Object?>? validationJson;
    Map<String, Object?>? previewJson;
    StoryValidateResult? validation;
    PreviewReport? previewReport;
    if (outcome.applied && !outcome.dryRun) {
      await onPatchCommitted?.call(outcome, operations);
      for (final report in _previewByRoute.values) {
        previewService.markReportStale(report.reportId);
      }
      _previewByRoute.clear();

      // 写后自动校验与试播：先把旧报告标记过期，再跑新一轮证据。
      validation = await workspace.storyValidate(sessionId: session.id);
      if (!isActive()) {
        return _toolError('SESSION_REVOKED', '运行已终止，迟到验证结果被丢弃。');
      }
      _lastValidate = validation;
      _lastValidateRevision = workspace.revision;
      onValidationCompleted?.call(validation);
      validationJson = {
        'ok': validation.ok,
        'revision': validation.revision,
        'issues': validation.issues,
        'missingAssets': validation.missingAssets,
      };
      previewReport = await runPreview(
        isActive: isActive,
        onPreviewTokenCreated: onPreviewTokenCreated,
        onPreviewTokenDisposed: onPreviewTokenDisposed,
      );
      if (previewReport != null) {
        previewJson = buildPreviewSummary(previewReport);
      } else {
        previewJson = {'error': _lastPreviewError ?? '试播未完成', 'stale': true};
      }
    }

    return StoryToolExecutionResult(
      payload: {
        'ok': outcome.dryRun ? true : outcome.applied,
        'applied': outcome.applied,
        'dryRun': outcome.dryRun,
        'replayed': outcome.replayed,
        'revision': outcome.revision,
        'warnings': outcome.warnings,
        'changes': outcome.changes,
        'affectedRefs': outcome.affectedRefs,
        'affectedScenes': outcome.affectedScenes,
        'removedRefs': outcome.removedRefs,
        'validation': ?validationJson,
        'preview': ?previewJson,
      },
      patchOutcome: outcome,
      validateResult: validation,
      previewReport: previewReport,
    );
  }

  PreviewReport? _currentPreviewForRoute(String key) {
    final externalLookup = previewReportLookup;
    if (externalLookup != null) return externalLookup(key);
    final report = _previewByRoute[key];
    return report != null &&
            !report.stale &&
            report.revision == workspace.revision
        ? report
        : null;
  }

  static String _loreDedupeKey(String toolName, Map<String, Object?> args) =>
      '$toolName|${_canonicalLoreValue(args)}';

  static StoryToolExecutionResult? _duplicateLoreNotice(
    String toolName,
    String key,
    Map<String, int>? dedupeCounts,
  ) {
    if (dedupeCounts == null) return null;
    final count = dedupeCounts[key] ?? 0;
    if (count < 1) return null;
    dedupeCounts[key] = count + 1;
    return StoryToolExecutionResult(
      payload: {
        'ok': true,
        'duplicate': true,
        'notice':
            '本轮已执行过完全相同的 $toolName 调用，请复用已有结果；如需更多内容请调整检索条件或分页参数。',
      },
    );
  }

  static String _canonicalLoreValue(Object? value) {
    if (value is Map) {
      final entries = <String, Object?>{
        for (final entry in value.entries) entry.key.toString(): entry.value,
      };
      final keys = entries.keys.toList()..sort();
      return '{${keys.map((key) => '${jsonEncode(key)}:${_canonicalLoreValue(entries[key])}').join(',')}}';
    }
    if (value is List) {
      return '[${value.map(_canonicalLoreValue).join(',')}]';
    }
    return jsonEncode(value);
  }

  static Future<StoryToolExecutionResult> _executeLoreCall(
    String dedupeKey, {
    required bool Function() isActive,
    required Future<Map<String, Object?>> Function(LoreCancelToken token) invoke,
    Map<String, int>? dedupeCounts,
    void Function(void Function() listener)? addCancelListener,
    void Function(void Function() listener)? removeCancelListener,
    int? pageCursor,
    String? pagedListKey,
  }) async {
    final token = LoreCancelToken();
    void onCancel() => token.cancel();
    addCancelListener?.call(onCancel);
    try {
      if (token.isCancelled || !isActive()) {
        return _toolError('CANCELLED', '运行已停止，已取消档案读取。');
      }
      final payload = await invoke(token);
      if (token.isCancelled || !isActive()) {
        return _toolError('CANCELLED', '运行已停止，已取消档案读取。');
      }
      final bounded = _boundLorePayload(
        payload,
        pageCursor: pageCursor,
        pagedListKey: pagedListKey,
      );
      if (bounded == null) {
        return _toolError(
          'RESULT_TOO_LARGE',
          '结果过大且无法安全裁剪，请收窄检索条件或分页读取。',
        );
      }
      // 仅在调用成功返回后记入本轮去重计数，避免失败或取消后阻塞同参重试。
      if (dedupeCounts != null) {
        dedupeCounts[dedupeKey] = (dedupeCounts[dedupeKey] ?? 0) + 1;
      }
      return StoryToolExecutionResult(
        payload: bounded.$1,
        jsonText: bounded.$2,
      );
    } finally {
      removeCancelListener?.call(onCancel);
    }
  }

  /// 将档案结果控制在字符预算内，超出时按列表尾部批量裁剪并同步修正分页游标。
  static (Map<String, Object?>, String)? _boundLorePayload(
    Map<String, Object?> payload, {
    int? pageCursor,
    String? pagedListKey,
  }) {
    var encoded = jsonEncode(payload);
    if (encoded.length <= _loreResultBudget) {
      return (payload, encoded);
    }
    final decoded = jsonDecode(encoded) as Map;
    final mutable = <String, Object?>{
      for (final entry in decoded.entries) entry.key.toString(): entry.value,
    };
    final initialPagedCount = pagedListKey != null && mutable[pagedListKey] is List
        ? (mutable[pagedListKey] as List).length
        : null;
    mutable['truncated'] = true;
    final notices = <String>[
      for (final item in (mutable['notices'] as List?) ?? const []) '$item',
    ];
    const notice = '返回内容超出 16000 字符预算，已按条目安全裁剪；请收窄范围或使用分页参数继续读取。';
    if (!notices.contains(notice)) notices.add(notice);
    mutable['notices'] = notices;
    encoded = jsonEncode(mutable);
    while (encoded.length > _loreResultBudget) {
      if (!_trimLargestLoreList(mutable, encoded.length)) {
        return null;
      }
      if (pageCursor != null &&
          pagedListKey != null &&
          initialPagedCount != null &&
          mutable[pagedListKey] is List) {
        final kept = (mutable[pagedListKey] as List).length;
        if (kept < initialPagedCount && kept > 0) {
          mutable['nextCursor'] = pageCursor + kept;
        }
      }
      encoded = jsonEncode(mutable);
    }
    return (mutable, encoded);
  }

  static bool _trimLargestLoreList(
    Map<String, Object?> root,
    int currentLength,
  ) {
    final candidates = <List<dynamic>>[];
    void visit(Object? node, String? key) {
      if (node is Map) {
        for (final entry in node.entries) {
          visit(entry.value, entry.key.toString());
        }
      } else if (node is List) {
        if (key != 'notices' && node.isNotEmpty) {
          candidates.add(node);
        }
        for (final item in node) {
          visit(item, null);
        }
      }
    }

    visit(root, null);
    if (candidates.isEmpty) return false;
    List<dynamic>? best;
    var bestLength = -1;
    for (final list in candidates) {
      final length = jsonEncode(list).length;
      if (length > bestLength) {
        best = list;
        bestLength = length;
      }
    }
    if (best == null || bestLength <= 0) return false;
    final count = best.length;
    final excess = currentLength - _loreResultBudget;
    final drop = math.min(
      count,
      math.max(1, ((excess + 32) / bestLength * count).ceil()),
    );
    best.removeRange(count - drop, count);
    return true;
  }

  List<PreviewSample> _defaultSamples(EditorProject project) {
    const sampleTags = {
      'dialogue',
      'dialog',
      'subtitle',
      'sticker',
      'charslot',
      'character',
      'background',
      'image',
      'show',
      'scene',
      'title',
      'cg',
      'decision',
      'choice',
    };
    const transitionTags = {'background', 'image', 'cg', 'scene', 'title'};
    final candidates =
        <({int index, double offsetMs, String label, int priority})>[];
    var index = 0;
    for (var s = 0; s < project.scenes.length; s++) {
      final scene = project.scenes[s];
      for (var b = 0; b < scene.beats.length; b++) {
        final beat = scene.beats[b];
        for (var c = 0; c < beat.commands.length; c++) {
          final edit = beat.commands[c];
          final raw = edit.parsedRaw;
          final tag = raw?.tag ?? edit.tag;
          String value(String key) => raw?.value(key) ?? edit.value(key);
          if (sampleTags.contains(tag)) {
            if ((tag == 'subtitle' || tag == 'sticker') &&
                value('text').trim().isEmpty) {
              index++;
              continue;
            }
            final priority = switch (tag) {
              'subtitle' || 'sticker' => 5,
              'decision' || 'choice' => 4,
              'charslot' || 'character' when value('focus').isNotEmpty => 4,
              _ when transitionTags.contains(tag) => 3,
              'dialogue'
                  when value('text').isNotEmpty ||
                      raw?.text.isNotEmpty == true =>
                2,
              _ => 1,
            };
            final ref = workspace.refs.commandRefAt(s, b, c);
            final baseLabel = ref ?? '第 ${index + 1} 条';
            if (tag == 'subtitle' && c + 1 < beat.commands.length) {
              final next = beat.commands[c + 1];
              final delaySec = next.tag == 'delay'
                  ? (double.tryParse(next.value('time')) ?? 0)
                  : 0.0;
              if (delaySec > 0) {
                // 有额外固定停留时，在 delay 内取样，避开字幕刚开始显示的时刻。
                candidates.add((
                  index: index + 1,
                  offsetMs: ((delaySec * 1000) / 2).clamp(0, 2000).toDouble(),
                  label: '$baseLabel(字幕停留)',
                  priority: priority,
                ));
                index++;
                continue;
              }
            }
            var offsetMs = 0.0;
            if (transitionTags.contains(tag)) {
              final fadeSec =
                  double.tryParse(value('fadetime')) ??
                  double.tryParse(value('duration')) ??
                  0.0;
              if (fadeSec.isFinite && fadeSec > 0) {
                offsetMs = fadeSec * 1000;
              }
            }
            candidates.add((
              index: index,
              offsetMs: offsetMs,
              label: baseLabel,
              priority: priority,
            ));
          }
          index++;
        }
      }
    }
    if (candidates.isEmpty) return const [];
    final best = List.of(candidates)
      ..sort((a, b) {
        final score = b.priority.compareTo(a.priority);
        return score == 0 ? a.index.compareTo(b.index) : score;
      });
    final picked = {
      candidates.first.index: candidates.first,
      candidates.last.index: candidates.last,
    };
    for (final item in best) {
      if (picked.length >= 5) break;
      picked.putIfAbsent(item.index, () => item);
    }
    final ordered = picked.values.toList()
      ..sort((a, b) => a.index.compareTo(b.index));
    return [
      for (final item in ordered)
        PreviewSample.atCommand(
          item.index,
          offset: item.offsetMs,
          label: item.label,
        ),
    ];
  }

  List<PreviewCommandTrace> _sliceTraceHeadTail(
    List<PreviewCommandTrace> trace, {
    required int head,
    required int tail,
  }) {
    if (trace.length <= head + tail) return trace;
    return [...trace.take(head), ...trace.skip(trace.length - tail)];
  }

  Map<String, Object?> _traceTruncationMeta(
    PreviewReport report, {
    required int head,
    required int tail,
  }) {
    final trace = report.trace;
    final omittedStart = trace[head];
    final omittedEnd = trace[trace.length - tail - 1];
    final omittedCount = trace.length - head - tail;
    final fromMs = omittedStart.startMs.round();
    final toMs = (omittedEnd.endMs ?? omittedEnd.startMs).round();
    return {
      'traceHeadCount': head,
      'traceTailCount': tail,
      'traceOmittedCount': omittedCount,
      'traceOmittedRange': {
        'fromRef': omittedStart.commandRef,
        'toRef': omittedEnd.commandRef,
        'fromMs': fromMs,
        'toMs': toMs,
      },
      'traceNote':
          '轨迹共 ${trace.length} 条，已保留前 $head 条与末 $tail 条，'
          '省略中间 $omittedCount 条（${omittedStart.commandRef}..${omittedEnd.commandRef} @$fromMs-${toMs}ms）。'
          '如需查看省略区段，请调用 evidence_read(reportId="${report.reportId}", fromMs=$fromMs, toMs=$toMs) 或传 commandRef。',
    };
  }

  static bool _isImageAssetKind(Object? kind) {
    final normalized = kind is String ? kind.trim().toLowerCase() : '';
    return normalized == 'image' ||
        normalized == 'background' ||
        normalized == 'cg' ||
        normalized == 'character';
  }

  static StoryToolExecutionResult _toolError(String code, String message) =>
      StoryToolExecutionResult(
        isError: true,
        payload: {'ok': false, 'code': code, 'message': message},
      );

  static String? _str(Object? value) =>
      value is String && value.trim().isNotEmpty ? value.trim() : null;

  static double? _num(Object? value) {
    final parsed = value is num
        ? value.toDouble()
        : double.tryParse('${value ?? ''}');
    return parsed != null && parsed.isFinite ? parsed : null;
  }

  static int? _int(Object? value) =>
      value is num && value.isFinite && value == value.truncate()
      ? value.toInt()
      : null;
}

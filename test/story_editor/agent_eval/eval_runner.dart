import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/builtin_agent_controller.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/agent/editor_agent_bridge.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/preview_runner/preview_runner.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/file_cache.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';

import '../../helpers/editor_storage_fake.dart';
import '../../helpers/memory_cache.dart';
import 'eval_config.dart';
import 'eval_recording_adapter.dart';
import 'eval_scenarios.dart';

/// 评估用例执行状态。
enum EvalCaseStatus { passed, warning, failed, skipped }

/// 自动确认或门控交互的审计事件。
class EvalConfirmEvent {
  const EvalConfirmEvent({
    required this.timestamp,
    required this.kind,
    required this.proposalId,
    required this.action,
    this.detail = '',
  });

  final DateTime timestamp;
  final String kind;
  final String proposalId;
  final String action;
  final String detail;

  Map<String, Object?> toJson(Iterable<String> secrets) => <String, Object?>{
    'timestamp': timestamp.toUtc().toIso8601String(),
    'kind': kind,
    'proposalId': proposalId,
    'action': action,
    if (detail.isNotEmpty) 'detail': redactEvalSecrets(detail, secrets),
  };
}

/// 单个用例的量化诊断与交付指标。
class EvalCaseMetrics {
  const EvalCaseMetrics({
    required this.modelRequestCount,
    required this.promptTokens,
    required this.completionTokens,
    required this.totalTokens,
    required this.tokensKnown,
    required this.durationMs,
    required this.toolCallCounts,
    required this.toolErrorCounts,
    required this.toolErrorSamples,
    required this.anomalies,
    required this.sceneCount,
    required this.beatCount,
    required this.commandCount,
    required this.customAssetCount,
    required this.patchCount,
    required this.previewFrameCount,
    required this.compileOk,
    required this.validationOk,
    this.compileError,
    this.validationErrorCount = 0,
    this.deliveryVerdict,
    this.deliveryVisualVerified = false,
    this.deliveryUnresolvedIssues = const <String>[],
  });

  final int modelRequestCount;
  final int promptTokens;
  final int completionTokens;
  final int totalTokens;
  final bool tokensKnown;
  final int durationMs;
  final Map<String, int> toolCallCounts;
  final Map<String, int> toolErrorCounts;
  final List<String> toolErrorSamples;
  final List<String> anomalies;
  final int sceneCount;
  final int beatCount;
  final int commandCount;
  final int customAssetCount;
  final int patchCount;
  final int previewFrameCount;
  final bool compileOk;
  final String? compileError;
  final bool validationOk;
  final int validationErrorCount;
  final String? deliveryVerdict;
  final bool deliveryVisualVerified;
  final List<String> deliveryUnresolvedIssues;

  int get totalToolErrors =>
      toolErrorCounts.values.fold<int>(0, (sum, count) => sum + count);

  Map<String, Object?> toJson(Iterable<String> secrets) => <String, Object?>{
    'modelRequestCount': modelRequestCount,
    'promptTokens': tokensKnown ? promptTokens : null,
    'completionTokens': tokensKnown ? completionTokens : null,
    'totalTokens': tokensKnown ? totalTokens : null,
    'durationMs': durationMs,
    'toolCallCounts': toolCallCounts,
    'toolErrorCounts': toolErrorCounts,
    'totalToolErrors': totalToolErrors,
    'toolErrorSamples': [
      for (final sample in toolErrorSamples) redactEvalSecrets(sample, secrets),
    ],
    'anomalies': anomalies,
    'sceneCount': sceneCount,
    'beatCount': beatCount,
    'commandCount': commandCount,
    'customAssetCount': customAssetCount,
    'patchCount': patchCount,
    'previewFrameCount': previewFrameCount,
    'compileOk': compileOk,
    if (compileError != null)
      'compileError': redactEvalSecrets(compileError!, secrets),
    'validationOk': validationOk,
    'validationErrorCount': validationErrorCount,
    if (deliveryVerdict != null) 'deliveryVerdict': deliveryVerdict,
    'deliveryVisualVerified': deliveryVisualVerified,
    'deliveryUnresolvedIssues': [
      for (final issue in deliveryUnresolvedIssues)
        redactEvalSecrets(issue, secrets),
    ],
  };
}

/// 单个用例的完整执行结果。
class EvalCaseResult {
  const EvalCaseResult({
    required this.scenarioId,
    required this.scenarioTitle,
    required this.status,
    required this.outputDir,
    required this.turnsExecuted,
    required this.metrics,
    this.skipReason,
    this.errorMessage,
  });

  final String scenarioId;
  final String scenarioTitle;
  final EvalCaseStatus status;
  final String outputDir;
  final int turnsExecuted;
  final EvalCaseMetrics metrics;
  final String? skipReason;
  final String? errorMessage;

  Map<String, Object?> toJson(Iterable<String> secrets) => <String, Object?>{
    'scenarioId': scenarioId,
    'scenarioTitle': scenarioTitle,
    'status': status.name,
    'outputDir': outputDir,
    'turnsExecuted': turnsExecuted,
    if (skipReason != null)
      'skipReason': redactEvalSecrets(skipReason!, secrets),
    if (errorMessage != null)
      'errorMessage': redactEvalSecrets(errorMessage!, secrets),
    'metrics': metrics.toJson(secrets),
  };
}

/// 一整批评估运行的结果汇总。
class EvalBatchResult {
  const EvalBatchResult({
    required this.runId,
    required this.runDir,
    required this.summaryMarkdownPath,
    required this.summaryJsonPath,
    required this.results,
  });

  final String runId;
  final String runDir;
  final String summaryMarkdownPath;
  final String summaryJsonPath;
  final List<EvalCaseResult> results;
}

/// 检测会话轨迹与模型请求记录中的典型异常模式。
List<String> detectEvalAnomalies({
  required List<EvalModelRequestRecord> modelRequests,
  required List<AgentChatMessage> messages,
  required List<EvalAttachmentSpec> allAttachments,
  required bool compileOk,
  required bool validationOk,
  required bool hasWritePatch,
  required bool hasValidPreviewAfterWrite,
  required bool budgetExceeded,
  required bool timedOut,
  required bool stuckConfirmation,
  required bool uncaughtError,
}) {
  final anomalies = <String>{};

  // 1. 连续 >= 3 次完全相同的 (toolName, canonicalArgs) 调用
  String? prevSignature;
  var repeatStreak = 0;
  for (final record in modelRequests) {
    for (final call in record.toolCalls) {
      final signature = '${call.name}::${_canonicalJson(call.arguments)}';
      if (signature == prevSignature) {
        repeatStreak++;
        if (repeatStreak >= 3) {
          anomalies.add('REPEATED_IDENTICAL_TOOL_CALL');
        }
      } else {
        prevSignature = signature;
        repeatStreak = 1;
      }
    }
  }

  // 2. 消息历史中存在未配对的 assistant.toolCalls[].id
  final respondedToolCallIds = <String>{
    for (final message in messages)
      if (message.role == AgentMessageRole.tool &&
          (message.toolCallId?.isNotEmpty ?? false))
        message.toolCallId!,
  };
  for (final message in messages) {
    if (message.role != AgentMessageRole.assistant) continue;
    for (final call in message.toolCalls) {
      if (call.id.isNotEmpty && !respondedToolCallIds.contains(call.id)) {
        anomalies.add('UNPAIRED_TOOL_CALL_ID');
        break;
      }
    }
  }

  // 3. 图片附件被误用 source_read 读取
  final imageAttachmentIds = <String>{
    for (final att in allAttachments)
      if (att.mimeType.startsWith('image/')) att.id,
  };
  final imageAttachmentNames = <String>{
    for (final att in allAttachments)
      if (att.mimeType.startsWith('image/')) att.fileName,
  };
  if (imageAttachmentIds.isNotEmpty) {
    for (final record in modelRequests) {
      for (final call in record.toolCalls) {
        if (call.name != 'source_read') continue;
        final target =
            (call.arguments['attachmentRef'] ?? call.arguments['ref'])
                ?.toString()
                .trim() ??
            '';
        if (imageAttachmentIds.contains(target) ||
            imageAttachmentNames.contains(target) ||
            target.isEmpty) {
          anomalies.add('SOURCE_READ_ON_IMAGE_ATTACHMENT');
        }
      }
    }
  }

  if (!compileOk) anomalies.add('COMPILE_FAILED');
  if (!validationOk) anomalies.add('VALIDATION_ERRORS');
  if (hasWritePatch && !hasValidPreviewAfterWrite) {
    anomalies.add('NO_PREVIEW_AFTER_WRITE');
  }
  if (budgetExceeded) anomalies.add('BUDGET_EXCEEDED');
  if (timedOut) anomalies.add('TIMED_OUT');
  if (stuckConfirmation) anomalies.add('STUCK_CONFIRMATION');
  if (uncaughtError) anomalies.add('UNCAUGHT_ERROR');

  final ordered = anomalies.toList()..sort();
  return ordered;
}

/// 基于真实 `EditorAgentBridge` 的无头全链路批量评估执行器。
class AgentEvalRunner {
  AgentEvalRunner({
    required this.config,
    this.chatModelAdapterFactory,
    this.imageGenServiceFactory,
    this.previewServiceFactory,
    this.assetStoreFactory,
    this.runId,
    this.onLog,
  });

  final AgentEvalConfig config;
  final ChatModelAdapter Function(EvalScenario scenario)?
  chatModelAdapterFactory;
  final ImageGenService Function(
    EvalScenario scenario,
    List<EvalMockImageGenRecord> mockRecords,
  )?
  imageGenServiceFactory;
  final StoryPreviewService? Function(
    EvalScenario scenario,
    AssetStore store,
    EditorPreviewResources previewResources,
  )?
  previewServiceFactory;
  final AssetStore Function(EvalScenario scenario)? assetStoreFactory;
  final String? runId;
  final void Function(String line)? onLog;

  void _log(String message) {
    final logger = onLog;
    if (logger == null) return;
    logger(redactEvalSecrets(message, config.secrets));
  }

  String _formatModelRecordLog(String scenarioId, EvalModelRequestRecord rec) {
    final durSec = (rec.durationMs / 1000).toStringAsFixed(1);
    final tok = rec.totalTokens ?? rec.promptTokens;
    final tokText = tok == null ? '-' : '$tok';
    final detail = rec.errorCategory != null
        ? 'err=${rec.errorCategory}${rec.budgetExceeded ? '(budget)' : ''}'
        : rec.toolCalls.isEmpty
        ? 'reply(${rec.responseText.trim().length}字)'
        : 'tools=[${_compactToolList(rec.toolCalls)}]';
    return '[eval][$scenarioId][T${rec.turnIndex}][req#${rec.seq}] '
        '${durSec}s | tok=$tokText | imgs=${rec.inputImageCount} | $detail';
  }

  static String _compactToolList(List<AgentToolCall> calls) {
    final counts = <String, int>{};
    for (final call in calls) {
      counts[call.name] = (counts[call.name] ?? 0) + 1;
    }
    return counts.entries
        .map((e) => e.value > 1 ? '${e.key}x${e.value}' : e.key)
        .join(', ');
  }

  String _resolveRunId() {
    if (runId != null && runId!.trim().isNotEmpty) return runId!.trim();
    final now = DateTime.now().toUtc();
    String p2(int v) => v.toString().padLeft(2, '0');
    return '${now.year}${p2(now.month)}${p2(now.day)}_'
        '${p2(now.hour)}${p2(now.minute)}${p2(now.second)}';
  }

  /// 执行指定场景列表（为空时使用 `config.cases` 过滤默认 5 个场景）并落盘汇总报告。
  Future<EvalBatchResult> runBatch([List<EvalScenario>? inputScenarios]) async {
    final resolvedRunId = _resolveRunId();
    final runDir = Directory(
      '${config.outputDir}${Platform.pathSeparator}$resolvedRunId',
    );
    await runDir.create(recursive: true);

    final allScenarios = inputScenarios ?? await buildDefaultEvalScenarios();
    final filter = config.cases.toSet();
    final selected = filter.isEmpty
        ? allScenarios
        : [
            for (final scenario in allScenarios)
              if (filter.contains(scenario.id)) scenario,
          ];

    _log(
      '[eval] 开始批次 $resolvedRunId | 模型=${config.chatModelId} '
      '| 视觉=${config.supportsVision} | 生图=${config.imageMode.name} '
      '| 场景(${selected.length})=${selected.map((s) => s.id).join(', ')}',
    );

    final results = <EvalCaseResult>[];
    for (final scenario in selected) {
      results.add(await runCase(scenario, runDir: runDir));
    }

    final summaryJsonPath =
        '${runDir.path}${Platform.pathSeparator}summary.json';
    final summaryMdPath = '${runDir.path}${Platform.pathSeparator}summary.md';
    await _writeBatchSummary(
      runId: resolvedRunId,
      runDir: runDir,
      results: results,
      summaryJsonPath: summaryJsonPath,
      summaryMdPath: summaryMdPath,
    );

    return EvalBatchResult(
      runId: resolvedRunId,
      runDir: runDir.path,
      summaryMarkdownPath: summaryMdPath,
      summaryJsonPath: summaryJsonPath,
      results: results,
    );
  }

  /// 执行单个场景并导出完整调试产物到 `<runDir>/<scenario.id>/`。
  Future<EvalCaseResult> runCase(
    EvalScenario scenario, {
    required Directory runDir,
  }) async {
    final caseDir = Directory(
      '${runDir.path}${Platform.pathSeparator}${scenario.id}',
    );
    await caseDir.create(recursive: true);

    if (scenario.requiresImageGen &&
        config.imageMode == EvalImageMode.disabled) {
      final skippedResult = EvalCaseResult(
        scenarioId: scenario.id,
        scenarioTitle: scenario.title,
        status: EvalCaseStatus.skipped,
        outputDir: caseDir.path,
        turnsExecuted: 0,
        skipReason: '当前配置 imageMode=disabled，已跳过需要生图的场景。',
        metrics: const EvalCaseMetrics(
          modelRequestCount: 0,
          promptTokens: 0,
          completionTokens: 0,
          totalTokens: 0,
          tokensKnown: false,
          durationMs: 0,
          toolCallCounts: <String, int>{},
          toolErrorCounts: <String, int>{},
          toolErrorSamples: <String>[],
          anomalies: <String>[],
          sceneCount: 0,
          beatCount: 0,
          commandCount: 0,
          customAssetCount: 0,
          patchCount: 0,
          previewFrameCount: 0,
          compileOk: true,
          validationOk: true,
        ),
      );
      await File('${caseDir.path}${Platform.pathSeparator}trace.json')
          .writeAsString(
            const JsonEncoder.withIndent('  ')
                .convert(skippedResult.toJson(config.secrets)),
          );
      return skippedResult;
    }

    if (scenario.requiresVision && !config.supportsVision) {
      final skippedResult = EvalCaseResult(
        scenarioId: scenario.id,
        scenarioTitle: scenario.title,
        status: EvalCaseStatus.skipped,
        outputDir: caseDir.path,
        turnsExecuted: 0,
        skipReason: '当前配置 supportsVision=false，已跳过需要视觉能力的场景。',
        metrics: const EvalCaseMetrics(
          modelRequestCount: 0,
          promptTokens: 0,
          completionTokens: 0,
          totalTokens: 0,
          tokensKnown: false,
          durationMs: 0,
          toolCallCounts: <String, int>{},
          toolErrorCounts: <String, int>{},
          toolErrorSamples: <String>[],
          anomalies: <String>[],
          sceneCount: 0,
          beatCount: 0,
          commandCount: 0,
          customAssetCount: 0,
          patchCount: 0,
          previewFrameCount: 0,
          compileOk: true,
          validationOk: true,
        ),
      );
      await File('${caseDir.path}${Platform.pathSeparator}trace.json')
          .writeAsString(
            const JsonEncoder.withIndent('  ')
                .convert(skippedResult.toJson(config.secrets)),
          );
      return skippedResult;
    }

    final storage = EditorStorageFake();
    storage.projects[scenario.initialProject.id] = scenario.initialProject;

    final store = assetStoreFactory != null
        ? assetStoreFactory!(scenario)
        : _createDefaultAssetStore();
    final previewResources = EditorPreviewResources(store);
    final mockImageRecords = <EvalMockImageGenRecord>[];
    final imageGenService = imageGenServiceFactory != null
        ? imageGenServiceFactory!(scenario, mockImageRecords)
        : _createImageGenService(mockImageRecords, store, previewResources);
    final innerAdapter = chatModelAdapterFactory != null
        ? chatModelAdapterFactory!(scenario)
        : const DartanticChatModelAdapter();
    final recordingAdapter = EvalRecordingChatModelAdapter(
      inner: innerAdapter,
      maxRequestsPerTurn: config.maxModelRequestsPerTurn,
      maxRequestsPerCase: config.maxModelRequestsPerCase,
      secrets: config.secrets,
      onRecord: (rec) => _log(_formatModelRecordLog(scenario.id, rec)),
    );

    final settingsRepo = AiSettingsRepository(
      store: store,
      secretStore: MemoryAiSecretStore(),
    );
    await settingsRepo.loadSettings();
    await _configureSettings(settingsRepo);

    final confirmEvents = <EvalConfirmEvent>[];
    var patchCount = 0;
    EditorProject latestProject = scenario.initialProject;
    final notices = <String>[];

    final bridge = EditorAgentBridge(
      storage: storage,
      store: store,
      aiSettingsRepository: settingsRepo,
      chatModelAdapter: recordingAdapter,
      imageGenService: imageGenService,
      previewService: previewServiceFactory?.call(
        scenario,
        store,
        previewResources,
      ),
      previewResources: previewResources,
      materialIndexProvider: () => previewResources.materialIndex,
      catalogProvider: () => previewResources.pickerCatalog(),
      activeContextProvider: () => const EditorActiveContext(),
      onProjectMerged: (project) => latestProject = project,
      onProjectSavedAsNew: (_) {},
      onPlayWorkingCopy: (_) async {},
      onCompareBeforeAfter: (_, _) {},
      onLocateIssue: (_) {},
      onNotice: (message, {isError = false}) =>
          notices.add(redactEvalSecrets(message, config.secrets)),
      onLivePatchApplied:
          (
            next, {
            required String turnId,
            required String summary,
            required List<String> affectedBeatRefs,
          }) {
            latestProject = next;
            patchCount++;
            _log(
              '[eval][${scenario.id}][patch#$patchCount] '
              'beats=[${affectedBeatRefs.join(',')}] $summary',
            );
          },
    );

    final stopwatch = Stopwatch()..start();
    final DateTime? caseDeadline = config.caseTimeoutSeconds > 0
        ? DateTime.now().add(Duration(seconds: config.caseTimeoutSeconds))
        : null;
    final timeoutLabel = config.caseTimeoutSeconds > 0
        ? '${config.caseTimeoutSeconds}s'
        : '不限';
    var timedOut = false;
    var stuckConfirmation = false;
    var uncaughtError = false;
    String? errorMessage;
    var turnsExecuted = 0;

    final handledAttachmentProposals = <String>{};
    final handledConfirmProposals = <String>{};
    final handledActiveProposals = <String>{};
    final savedFrames = <Map<String, Object?>>[];
    final savedFrameHashes = <int>{};
    final framesDir = Directory(
      '${caseDir.path}${Platform.pathSeparator}frames',
    );

    try {
      _log(
        '[eval][${scenario.id}] 开始（共 ${scenario.turns.length} 轮，'
        '超时 $timeoutLabel，'
        '预算 ${config.maxModelRequestsPerTurn}/${config.maxModelRequestsPerCase}）',
      );
      await bridge.bindProject(scenario.initialProject);
      if (!bridge.isReady) {
        throw StateError('EditorAgentBridge 绑定初始工程失败');
      }

      for (var i = 0; i < scenario.turns.length; i++) {
        if (caseDeadline != null && DateTime.now().isAfter(caseDeadline)) {
          timedOut = true;
          errorMessage = '用例总超时（${config.caseTimeoutSeconds}s）';
          break;
        }
        final turn = scenario.turns[i];
        turnsExecuted = i + 1;
        recordingAdapter.beginTurn(turnsExecuted);
        _log(
          '[eval][${scenario.id}][T$turnsExecuted/${scenario.turns.length}] '
          '发送用户消息（附件=${turn.attachments.length}）',
        );

        final drafts = [for (final att in turn.attachments) att.toDraft()];
        final sendFuture = bridge.sendMessage(turn.prompt, drafts);

        final turnOutcome = await _waitForTurnWithConfirmations(
          scenarioId: scenario.id,
          bridge: bridge,
          sendFuture: sendFuture,
          policy: scenario.confirmPolicy,
          deadline: caseDeadline,
          isBudgetExceeded: () => recordingAdapter.budgetExceeded,
          confirmEvents: confirmEvents,
          handledAttachmentProposals: handledAttachmentProposals,
          handledConfirmProposals: handledConfirmProposals,
          handledActiveProposals: handledActiveProposals,
        );

        if (turnOutcome.timedOut) {
          timedOut = true;
          errorMessage = turnOutcome.reason;
          bridge.stop();
          await Future<void>.delayed(const Duration(milliseconds: 50));
          break;
        }
        if (turnOutcome.stuckConfirmation) {
          stuckConfirmation = true;
          errorMessage = turnOutcome.reason;
          bridge.stop();
          break;
        }

        // 在每轮结束后及时落盘本轮回传的试播帧（下一轮会清理历史试播帧字节）
        await _extractMessageFrames(
          messages: bridge.controller?.messages ?? const <AgentChatMessage>[],
          turnIndex: turnsExecuted,
          framesDir: framesDir,
          savedFrames: savedFrames,
          seenHashes: savedFrameHashes,
        );

        if (recordingAdapter.budgetExceeded) {
          errorMessage = recordingAdapter.budgetExceededReason;
          break;
        }
        if (bridge.runState == BuiltinAgentRunState.failed) {
          errorMessage = bridge.errorText ?? '运行失败';
          break;
        }
      }

      // 终态补抓一次最终报告里的帧
      final report = bridge.controller?.lastReport;
      if (report != null) {
        await _extractReportFrames(
          report: report,
          framesDir: framesDir,
          savedFrames: savedFrames,
          seenHashes: savedFrameHashes,
        );
      }

      latestProject = bridge.workspace?.project ?? latestProject;
      final messages =
          bridge.controller?.messages ?? const <AgentChatMessage>[];
      final delivery = bridge.controller?.lastDelivery;

      // 编译与静态校验
      bool compileOk = true;
      String? compileError;
      String finalStoryText = '';
      var commandCount = 0;
      try {
        final compiled = latestProject.compile();
        finalStoryText = compiled.source;
        commandCount = compiled.script.commands.length;
      } catch (error) {
        compileOk = false;
        compileError = redactEvalSecrets(error.toString(), config.secrets);
        finalStoryText = '// 编译失败：$compileError\n';
      }

      bool validationOk = true;
      int validationErrorCount = 0;
      if (bridge.workspace != null) {
        try {
          // 不传 sessionId，避免超时/熔断触发 bridge.stop() 撤销会话后误报 SESSION_REVOKED。
          final validate = await bridge.workspace!.storyValidate();
          validationOk = validate.ok;
          validationErrorCount =
              validate.issues.length + validate.missingAssets.length;
        } catch (error) {
          validationOk = false;
          validationErrorCount = 1;
          notices.add(redactEvalSecrets('静态校验异常：$error', config.secrets));
        }
      }

      // 工具调用分布与错误统计
      final toolCallCounts = <String, int>{};
      final toolErrorCounts = <String, int>{};
      final toolErrorSamples = <String>[];
      var hasWritePatch = false;
      var hasExplicitPreviewAfterLastWrite = false;
      var sawPatchInMessages = false;

      for (final message in messages) {
        if (message.role != AgentMessageRole.tool) continue;
        final name = message.toolName ?? 'unknown';
        toolCallCounts[name] = (toolCallCounts[name] ?? 0) + 1;
        final isErr = isToolErrorMessage(message.text);
        if (isErr) {
          toolErrorCounts[name] = (toolErrorCounts[name] ?? 0) + 1;
          if (toolErrorSamples.length < 20) {
            final compact = message.text.replaceAll(RegExp(r'\s+'), ' ').trim();
            final snippet = compact.length > 240
                ? '${compact.substring(0, 240)}…'
                : compact;
            toolErrorSamples.add(
              redactEvalSecrets('[$name] $snippet', config.secrets),
            );
          }
        }
        if (name == 'story_patch' && !isErr && !_isDryRunPatch(message.text)) {
          hasWritePatch = true;
          sawPatchInMessages = true;
          hasExplicitPreviewAfterLastWrite = false;
        } else if (name == 'story_preview' && !isErr && sawPatchInMessages) {
          hasExplicitPreviewAfterLastWrite = true;
        }
      }

      final hasValidPreviewReport =
          report != null &&
          !report.stale &&
          report.revision == bridge.workspace?.revision;
      final hasValidPreviewAfterWrite =
          hasExplicitPreviewAfterLastWrite || hasValidPreviewReport;

      final allAttachments = <EvalAttachmentSpec>[
        for (final turn in scenario.turns) ...turn.attachments,
      ];
      final anomalies = detectEvalAnomalies(
        modelRequests: recordingAdapter.records,
        messages: messages,
        allAttachments: allAttachments,
        compileOk: compileOk,
        validationOk: validationOk,
        hasWritePatch: hasWritePatch || patchCount > 0,
        hasValidPreviewAfterWrite: hasValidPreviewAfterWrite,
        budgetExceeded: recordingAdapter.budgetExceeded,
        timedOut: timedOut,
        stuckConfirmation: stuckConfirmation,
        uncaughtError: uncaughtError,
      );

      final usage = recordingAdapter.summarizeUsage();
      stopwatch.stop();

      final beatCount = latestProject.scenes.fold<int>(
        0,
        (sum, scene) => sum + scene.beats.length,
      );
      final metrics = EvalCaseMetrics(
        modelRequestCount: recordingAdapter.caseRequestCount,
        promptTokens: usage.prompt,
        completionTokens: usage.completion,
        totalTokens: usage.total,
        tokensKnown: usage.anyKnown,
        durationMs: stopwatch.elapsedMilliseconds,
        toolCallCounts: toolCallCounts,
        toolErrorCounts: toolErrorCounts,
        toolErrorSamples: toolErrorSamples,
        anomalies: anomalies,
        sceneCount: latestProject.scenes.length,
        beatCount: beatCount,
        commandCount: commandCount,
        customAssetCount: latestProject.assets.length,
        patchCount: patchCount,
        previewFrameCount: savedFrames.length,
        compileOk: compileOk,
        compileError: compileError,
        validationOk: validationOk,
        validationErrorCount: validationErrorCount,
        deliveryVerdict: delivery?.verdict.name,
        deliveryVisualVerified: delivery?.visualVerified ?? false,
        deliveryUnresolvedIssues:
            delivery?.unresolvedIssues ?? const <String>[],
      );

      final status = _classifyCaseStatus(
        anomalies: anomalies,
        compileOk: compileOk,
        runState: bridge.runState,
      );

      // 落盘产物（全部经脱敏）
      await _writeCaseArtifacts(
        caseDir: caseDir,
        scenario: scenario,
        status: status,
        turnsExecuted: turnsExecuted,
        errorMessage: errorMessage,
        metrics: metrics,
        modelRequests: recordingAdapter.records,
        messages: messages,
        confirmEvents: confirmEvents,
        mockImageRecords: mockImageRecords,
        savedFrames: savedFrames,
        notices: notices,
        finalStoryText: finalStoryText,
        finalProject: latestProject,
      );

      _log(
        '[eval][${scenario.id}] 完成 status=${status.name} '
        'dur=${(metrics.durationMs / 1000).toStringAsFixed(1)}s '
        'turns=$turnsExecuted/${scenario.turns.length} '
        'req=${metrics.modelRequestCount} '
        'tok=${metrics.tokensKnown ? metrics.totalTokens : '-'} '
        'patch=${metrics.patchCount} toolErr=${metrics.totalToolErrors} '
        'frames=${metrics.previewFrameCount} '
        'anomalies=[${metrics.anomalies.join(',')}]',
      );

      return EvalCaseResult(
        scenarioId: scenario.id,
        scenarioTitle: scenario.title,
        status: status,
        outputDir: caseDir.path,
        turnsExecuted: turnsExecuted,
        metrics: metrics,
        errorMessage: errorMessage == null
            ? null
            : redactEvalSecrets(errorMessage, config.secrets),
      );
    } catch (error, stackTrace) {
      stopwatch.stop();
      uncaughtError = true;
      errorMessage = redactEvalSecrets('$error\n$stackTrace', config.secrets);
      final metrics = EvalCaseMetrics(
        modelRequestCount: recordingAdapter.caseRequestCount,
        promptTokens: recordingAdapter.summarizeUsage().prompt,
        completionTokens: recordingAdapter.summarizeUsage().completion,
        totalTokens: recordingAdapter.summarizeUsage().total,
        tokensKnown: recordingAdapter.summarizeUsage().anyKnown,
        durationMs: stopwatch.elapsedMilliseconds,
        toolCallCounts: const <String, int>{},
        toolErrorCounts: const <String, int>{},
        toolErrorSamples: const <String>[],
        anomalies: const <String>['UNCAUGHT_ERROR'],
        sceneCount: latestProject.scenes.length,
        beatCount: latestProject.scenes.fold<int>(
          0,
          (sum, s) => sum + s.beats.length,
        ),
        commandCount: 0,
        customAssetCount: latestProject.assets.length,
        patchCount: patchCount,
        previewFrameCount: savedFrames.length,
        compileOk: false,
        compileError: errorMessage,
        validationOk: false,
      );
      await _writeCaseArtifacts(
        caseDir: caseDir,
        scenario: scenario,
        status: EvalCaseStatus.failed,
        turnsExecuted: turnsExecuted,
        errorMessage: errorMessage,
        metrics: metrics,
        modelRequests: recordingAdapter.records,
        messages: bridge.controller?.messages ?? const <AgentChatMessage>[],
        confirmEvents: confirmEvents,
        mockImageRecords: mockImageRecords,
        savedFrames: savedFrames,
        notices: notices,
        finalStoryText: '// 执行异常：$errorMessage\n',
        finalProject: latestProject,
      );
      return EvalCaseResult(
        scenarioId: scenario.id,
        scenarioTitle: scenario.title,
        status: EvalCaseStatus.failed,
        outputDir: caseDir.path,
        turnsExecuted: turnsExecuted,
        metrics: metrics,
        errorMessage: errorMessage,
      );
    } finally {
      bridge.dispose();
      previewResources.dispose();
      store.close();
    }
  }

  AssetStore _createDefaultAssetStore() {
    if (!config.enableOfficialAssetDownload) {
      return AssetStore(cache: MemoryCache());
    }
    final cacheDir = Directory(config.assetCacheDir);
    cacheDir.createSync(recursive: true);
    return AssetStore(cache: FileCache(supportDirectory: () async => cacheDir));
  }

  /// 按官方素材键解析参考图字节（复用评估跑道的 `AssetStore` 与 `MediaCatalog`）。
  @visibleForTesting
  static Future<Uint8List?> resolveOfficialAsset(
    String refId,
    AssetStore store,
    EditorPreviewResources previewResources,
  ) async {
    final trimmed = refId.trim();
    if (trimmed.isEmpty) return null;
    MediaCatalog catalog;
    try {
      catalog = await previewResources.pickerCatalog();
    } catch (_) {
      return null;
    }
    final candidates = <Uri>[];
    final characterBody = catalog.character(trimmed)?.body;
    if (characterBody != null) {
      candidates.add(characterBody);
    } else if (catalog.backgroundPpu.containsKey(trimmed.toLowerCase())) {
      candidates.add(catalog.image(trimmed, cg: false));
    } else {
      candidates.add(catalog.image(trimmed, cg: false));
      candidates.add(catalog.image(trimmed, cg: true));
    }
    for (final uri in candidates) {
      try {
        final bytes = await store.loadTransient(uri);
        if (bytes.isNotEmpty && detectImageMimeType(bytes) != null) {
          return bytes;
        }
      } catch (_) {
        // 单个候选失败时继续尝试下一候选，最终由生图服务统一返回 REFERENCE_FETCH_FAILED。
      }
    }
    return null;
  }

  ImageGenService _createImageGenService(
    List<EvalMockImageGenRecord> mockRecords,
    AssetStore store,
    EditorPreviewResources previewResources,
  ) {
    Future<Uint8List?> resolver(String refId) =>
        resolveOfficialAsset(refId, store, previewResources);
    if (config.imageMode == EvalImageMode.mock) {
      return ImageGenService(
        clientFactory: () => EvalMockImageGenClient(records: mockRecords),
        resolveOfficialAsset: resolver,
      );
    }
    return ImageGenService(resolveOfficialAsset: resolver);
  }

  Future<void> _configureSettings(AiSettingsRepository repo) async {
    final modelProfile = AiModelProfile(
      modelId: config.chatModelId,
      supportsVision: config.supportsVision,
      supportsThinking: config.reasoningEffort.isNotEmpty,
      reasoningEfforts: config.reasoningEffort.isNotEmpty
          ? <String>[config.reasoningEffort]
          : const <String>[],
      reasoningEffort: config.reasoningEffort,
      contextWindowTokens: config.contextWindowTokens,
    );
    await repo.saveChatConfig(
      AiChatConfig(
        enabled: true,
        activeProviderId: 'default',
        providers: [
          AiChatProviderProfile(
            id: 'default',
            name: 'Default',
            baseUrl: config.chatBaseUrl,
            activeModelId: config.chatModelId,
            allowLanHttp: config.allowLanHttp,
            modelProfiles: <String, AiModelProfile>{
              config.chatModelId: modelProfile,
            },
          ),
        ],
      ),
      newApiKey: config.chatApiKey,
    );

    if (config.imageMode == EvalImageMode.mock) {
      await repo.saveImageConfig(
        const AiImageConfig(
          enabled: true,
          baseUrl: AgentEvalConfig.defaultMockImageBaseUrl,
          modelId: AgentEvalConfig.defaultMockImageModelId,
          status: ImageServiceStatus.verified,
        ),
        newApiKey: AgentEvalConfig.defaultMockImageApiKey,
      );
    } else if (config.imageMode == EvalImageMode.real) {
      await repo.saveImageConfig(
        AiImageConfig(
          enabled: true,
          baseUrl: config.imageBaseUrl,
          modelId: config.imageModelId,
          allowLanHttp: config.imageAllowLanHttp,
          status: ImageServiceStatus.configured,
        ),
        newApiKey: config.imageApiKey,
      );
    } else {
      await repo.saveImageConfig(const AiImageConfig(enabled: false));
    }
  }

  /// 驱动一轮对话直到真正落定，期间按策略自动处理生图确认、生成图采用和附件用途升级。
  Future<({bool timedOut, bool stuckConfirmation, String? reason})>
  _waitForTurnWithConfirmations({
    required String scenarioId,
    required EditorAgentBridge bridge,
    required Future<void> sendFuture,
    required EvalConfirmPolicy policy,
    required DateTime? deadline,
    required bool Function() isBudgetExceeded,
    required List<EvalConfirmEvent> confirmEvents,
    required Set<String> handledAttachmentProposals,
    required Set<String> handledConfirmProposals,
    required Set<String> handledActiveProposals,
  }) async {
    var sendCompleted = false;
    unawaited(sendFuture.whenComplete(() => sendCompleted = true));

    // 等待 `sendFuture` 结束，或遇到超时。
    while (!sendCompleted) {
      if (deadline != null && DateTime.now().isAfter(deadline)) {
        return (
          timedOut: true,
          stuckConfirmation: false,
          reason: '单轮执行超时（${config.caseTimeoutSeconds}s）',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }

    var sameStateStuckTicks = 0;
    var triggeredFollowUpAction = false;
    String? lastPendingKey;

    while (true) {
      if (isBudgetExceeded()) {
        // 控制器遇到 cancelled 异常时可能提前退出 _driveLoop 且仍停留在 running 态，
        // 这里主动 stop 以同步终态并立即返回。
        bridge.stop();
        return (timedOut: false, stuckConfirmation: false, reason: null);
      }
      if (deadline != null && DateTime.now().isAfter(deadline)) {
        return (
          timedOut: true,
          stuckConfirmation: false,
          reason: '等待确认或恢复执行超时（${config.caseTimeoutSeconds}s）',
        );
      }

      final controller = bridge.controller;
      if (controller == null) {
        return (timedOut: false, stuckConfirmation: false, reason: null);
      }
      final state = bridge.runState;

      // 1. 处理附件用途升级确认
      final attProposal = controller.pendingAttachmentUsageProposal;
      if (state == BuiltinAgentRunState.awaitingAttachmentConfirmation &&
          attProposal != null) {
        final pid = attProposal.proposalId;
        if (!handledAttachmentProposals.add(pid)) {
          sameStateStuckTicks++;
          if (sameStateStuckTicks > 200) {
            return (
              timedOut: false,
              stuckConfirmation: true,
              reason: '附件用途提议 $pid 处理后仍停留等待状态',
            );
          }
          await Future<void>.delayed(const Duration(milliseconds: 25));
          continue;
        }
        sameStateStuckTicks = 0;
        triggeredFollowUpAction = true;
        if (policy.acceptAttachmentUpgrade) {
          _log('[eval][$scenarioId][confirm] attachment_usage $pid -> accept');
          confirmEvents.add(
            EvalConfirmEvent(
              timestamp: DateTime.now().toUtc(),
              kind: 'attachment_usage',
              proposalId: pid,
              action: 'accept',
              detail: attProposal.fileName,
            ),
          );
          bridge.attachmentUsageActions.onAccept?.call();
        } else {
          confirmEvents.add(
            EvalConfirmEvent(
              timestamp: DateTime.now().toUtc(),
              kind: 'attachment_usage',
              proposalId: pid,
              action: 'reject',
              detail: attProposal.fileName,
            ),
          );
          bridge.attachmentUsageActions.onReject?.call();
        }
        await Future<void>.delayed(const Duration(milliseconds: 40));
        continue;
      }

      // 2. 处理生图提议确认
      final pendingImage = controller.pendingImageProposal;
      if (state == BuiltinAgentRunState.awaitingImageConfirmation &&
          pendingImage != null) {
        final pid = pendingImage.proposalId;
        if (!handledConfirmProposals.add(pid)) {
          sameStateStuckTicks++;
          if (sameStateStuckTicks > 200) {
            return (
              timedOut: false,
              stuckConfirmation: true,
              reason: '生图提议 $pid 确认后仍停留等待状态',
            );
          }
          await Future<void>.delayed(const Duration(milliseconds: 25));
          continue;
        }
        sameStateStuckTicks = 0;
        triggeredFollowUpAction = true;
        if (policy.confirmImageProposal) {
          _log('[eval][$scenarioId][confirm] image_proposal $pid -> confirm');
          confirmEvents.add(
            EvalConfirmEvent(
              timestamp: DateTime.now().toUtc(),
              kind: 'image_proposal',
              proposalId: pid,
              action: 'confirm',
              detail: pendingImage.prompt,
            ),
          );
          bridge.proposalActions.onConfirm?.call();
        } else {
          confirmEvents.add(
            EvalConfirmEvent(
              timestamp: DateTime.now().toUtc(),
              kind: 'image_proposal',
              proposalId: pid,
              action: 'skip',
              detail: pendingImage.prompt,
            ),
          );
          bridge.proposalActions.onSkip?.call();
        }
        await Future<void>.delayed(const Duration(milliseconds: 40));
        continue;
      }

      // 3. 仍在后台生成图片或运行模型循环，继续等待。
      // 若 sendFuture 已返回且未触发任何确认/采用续跑动作，说明 _driveLoop 已通过取消提前退出，
      // 避免在残余 running 态上空转到超时。
      final activeImage = controller.activeImageProposal;
      if (state == BuiltinAgentRunState.running &&
          !triggeredFollowUpAction &&
          activeImage?.status != ImageProposalStatus.inFlight) {
        bridge.stop();
        return (timedOut: false, stuckConfirmation: false, reason: null);
      }
      if (state == BuiltinAgentRunState.running ||
          activeImage?.status == ImageProposalStatus.inFlight) {
        final key =
            '${state.name}:${activeImage?.proposalId}:${activeImage?.status.name}';
        if (key == lastPendingKey) {
          sameStateStuckTicks++;
        } else {
          lastPendingKey = key;
          sameStateStuckTicks = 0;
        }
        await Future<void>.delayed(const Duration(milliseconds: 30));
        continue;
      }

      // 4. 处理生图完成/失败后的结果卡片（需在非 running 状态下自动采用或放弃）
      if (activeImage != null &&
          !handledActiveProposals.contains(activeImage.proposalId)) {
        final pid = activeImage.proposalId;
        if (activeImage.status == ImageProposalStatus.completed &&
            controller.lastGeneratedImages.isNotEmpty) {
          handledActiveProposals.add(pid);
          triggeredFollowUpAction = true;
          if (policy.adoptGeneratedImage) {
            _log('[eval][$scenarioId][confirm] image_result $pid -> adopt');
            confirmEvents.add(
              EvalConfirmEvent(
                timestamp: DateTime.now().toUtc(),
                kind: 'image_result',
                proposalId: pid,
                action: 'adopt',
                detail:
                    '采用第 0 张生成图（共 ${controller.lastGeneratedImages.length} 张）',
              ),
            );
            bridge.proposalActions.onApplyToBeat?.call(
              controller.lastGeneratedImages.first,
            );
          } else {
            confirmEvents.add(
              EvalConfirmEvent(
                timestamp: DateTime.now().toUtc(),
                kind: 'image_result',
                proposalId: pid,
                action: 'discard',
              ),
            );
            bridge.proposalActions.onDiscard?.call();
          }
          await Future<void>.delayed(const Duration(milliseconds: 40));
          continue;
        }
        if (const {
          ImageProposalStatus.failed,
          ImageProposalStatus.downloadFailed,
          ImageProposalStatus.cancelled,
          ImageProposalStatus.unknownBilling,
          ImageProposalStatus.expired,
          ImageProposalStatus.rejected,
        }.contains(activeImage.status)) {
          handledActiveProposals.add(pid);
          triggeredFollowUpAction = true;
          confirmEvents.add(
            EvalConfirmEvent(
              timestamp: DateTime.now().toUtc(),
              kind: 'image_result',
              proposalId: pid,
              action: 'abandon',
              detail:
                  'status=${activeImage.status.name} '
                  'error=${controller.lastImageGenResult?.failure?.sanitizedMessage ?? ''}',
            ),
          );
          bridge.proposalActions.onAbandon?.call();
          await Future<void>.delayed(const Duration(milliseconds: 40));
          continue;
        }
      }

      // 5. 若仍有未处理的 awaiting 状态，避免死循环
      if (state == BuiltinAgentRunState.awaitingAttachmentConfirmation ||
          state == BuiltinAgentRunState.awaitingImageConfirmation) {
        return (
          timedOut: false,
          stuckConfirmation: true,
          reason: '处于 $state 状态但无可用提议对象',
        );
      }

      // 6. 已完全落定（idle / completed / stopped / failed），结束等待
      return (timedOut: false, stuckConfirmation: false, reason: null);
    }
  }

  Future<void> _extractMessageFrames({
    required List<AgentChatMessage> messages,
    required int turnIndex,
    required Directory framesDir,
    required List<Map<String, Object?>> savedFrames,
    required Set<int> seenHashes,
  }) async {
    var localSeq = 0;
    for (final message in messages) {
      if (message.displayKind != AgentMessageDisplayKind.previewFeedback ||
          message.images.isEmpty) {
        continue;
      }
      for (final image in message.images) {
        if (image.bytes.isEmpty) continue;
        final sig = _bytesSignature(image.bytes);
        if (!seenHashes.add(sig)) continue;
        localSeq++;
        await framesDir.create(recursive: true);
        final ext = _extensionForBytes(image.bytes, image.mimeType);
        final fileName =
            'turn_${turnIndex.toString().padLeft(2, '0')}_frame_${localSeq.toString().padLeft(2, '0')}.$ext';
        final file = File(
          '${framesDir.path}${Platform.pathSeparator}$fileName',
        );
        await file.writeAsBytes(image.bytes, flush: true);
        savedFrames.add(<String, Object?>{
          'file': 'frames/$fileName',
          'source': 'previewFeedback',
          'turnIndex': turnIndex,
          'frameId': image.frameId,
          'label': image.label,
          'mimeType': image.mimeType,
          'sizeBytes': image.bytes.length,
        });
      }
    }
  }

  Future<void> _extractReportFrames({
    required PreviewReport report,
    required Directory framesDir,
    required List<Map<String, Object?>> savedFrames,
    required Set<int> seenHashes,
  }) async {
    var seq = 0;
    for (final frame in report.frames) {
      final bytes = frame.pngBytes;
      if (bytes == null || bytes.isEmpty) continue;
      final sig = _bytesSignature(bytes);
      if (!seenHashes.add(sig)) continue;
      seq++;
      await framesDir.create(recursive: true);
      final ext = _extensionForBytes(bytes, 'image/png');
      final fileName =
          'report_${frame.frameId}_${seq.toString().padLeft(2, '0')}.$ext';
      final file = File('${framesDir.path}${Platform.pathSeparator}$fileName');
      await file.writeAsBytes(bytes, flush: true);
      savedFrames.add(<String, Object?>{
        'file': 'frames/$fileName',
        'source': 'previewReport',
        'frameId': frame.frameId,
        'beatRef': frame.beatRef,
        'timecode': frame.timecode,
        'sizeBytes': bytes.length,
      });
    }
  }

  Future<void> _writeCaseArtifacts({
    required Directory caseDir,
    required EvalScenario scenario,
    required EvalCaseStatus status,
    required int turnsExecuted,
    required String? errorMessage,
    required EvalCaseMetrics metrics,
    required List<EvalModelRequestRecord> modelRequests,
    required List<AgentChatMessage> messages,
    required List<EvalConfirmEvent> confirmEvents,
    required List<EvalMockImageGenRecord> mockImageRecords,
    required List<Map<String, Object?>> savedFrames,
    required List<String> notices,
    required String finalStoryText,
    required EditorProject finalProject,
  }) async {
    final secrets = config.secrets;
    final sanitizedMessages = [
      for (final message in messages)
        <String, Object?>{
          'role': message.role.name,
          if (message.displayKind != null)
            'displayKind': message.displayKind!.name,
          if (message.turnId != null) 'turnId': message.turnId,
          if (message.toolCallId != null) 'toolCallId': message.toolCallId,
          if (message.toolName != null) 'toolName': message.toolName,
          'text': redactEvalSecrets(message.text, secrets),
          if (message.images.isNotEmpty)
            'images': [
              for (final image in message.images)
                <String, Object?>{
                  'mimeType': image.mimeType,
                  'sizeBytes': image.bytes.length,
                  if (image.label != null)
                    'label': redactEvalSecrets(image.label!, secrets),
                  if (image.frameId != null) 'frameId': image.frameId,
                },
            ],
          if (message.toolCalls.isNotEmpty)
            'toolCalls': [
              for (final call in message.toolCalls)
                <String, Object?>{
                  'id': call.id,
                  'name': call.name,
                  'arguments': redactEvalJsonValue(call.arguments, secrets),
                },
            ],
        },
    ];

    final trace = <String, Object?>{
      'scenario': <String, Object?>{
        'id': scenario.id,
        'title': scenario.title,
        'description': scenario.description,
        'requiresImageGen': scenario.requiresImageGen,
        'requiresVision': scenario.requiresVision,
        'turnCount': scenario.turns.length,
        'turnsExecuted': turnsExecuted,
      },
      'status': status.name,
      if (errorMessage != null)
        'errorMessage': redactEvalSecrets(errorMessage, secrets),
      'metrics': metrics.toJson(secrets),
      'confirmEvents': [
        for (final event in confirmEvents) event.toJson(secrets),
      ],
      'mockImageRequests': [
        for (final record in mockImageRecords) record.toJson(secrets),
      ],
      'frames': savedFrames,
      'notices': [
        for (final notice in notices) redactEvalSecrets(notice, secrets),
      ],
      'modelRequests': [for (final req in modelRequests) req.toJson(secrets)],
      'messages': sanitizedMessages,
    };

    final traceFile = File(
      '${caseDir.path}${Platform.pathSeparator}trace.json',
    );
    await traceFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(trace),
      flush: true,
    );

    final storyFile = File(
      '${caseDir.path}${Platform.pathSeparator}final_story.txt',
    );
    await storyFile.writeAsString(
      redactEvalSecrets(finalStoryText, secrets),
      flush: true,
    );

    // EditorProject 当前使用 export() 输出完整 UTF-8 JSON（包含 script 与素材，可直接导入 App）。
    final projectFile = File(
      '${caseDir.path}${Platform.pathSeparator}project.json',
    );
    try {
      final exportedBytes = finalProject.export();
      await projectFile.writeAsBytes(exportedBytes, flush: true);
    } catch (_) {
      final fallbackJson = redactEvalJsonValue(
        finalProject.toJson(inlineAssets: true),
        secrets,
      );
      await projectFile.writeAsString(
        const JsonEncoder.withIndent('  ').convert(fallbackJson),
        flush: true,
      );
    }
  }

  Future<void> _writeBatchSummary({
    required String runId,
    required Directory runDir,
    required List<EvalCaseResult> results,
    required String summaryJsonPath,
    required String summaryMdPath,
  }) async {
    final secrets = config.secrets;
    final payload = <String, Object?>{
      'runId': runId,
      'generatedAt': DateTime.now().toUtc().toIso8601String(),
      'config': config.toSafeSummaryJson(),
      'results': [for (final result in results) result.toJson(secrets)],
    };
    await File(summaryJsonPath).writeAsString(
      const JsonEncoder.withIndent('  ').convert(payload),
      flush: true,
    );

    final buf = StringBuffer()
      ..writeln('# Agent 无头全链路评估报告（$runId）')
      ..writeln()
      ..writeln('## 运行配置摘要')
      ..writeln()
      ..writeln('- 模型：`${config.chatModelId}`')
      ..writeln('- 视觉输入：`${config.supportsVision}`')
      ..writeln('- 生图模式：`${config.imageMode.name}`')
      ..writeln('- 接口地址：`${redactEvalSecrets(config.chatBaseUrl, secrets)}`')
      ..writeln(
        '- 请求预算：单轮 `${config.maxModelRequestsPerTurn}` / 单用例 `${config.maxModelRequestsPerCase}`',
      )
      ..writeln(
        '- 用例超时：`${config.caseTimeoutSeconds > 0 ? '${config.caseTimeoutSeconds}s' : '不限'}`',
      )
      ..writeln()
      ..writeln('## 用例总表')
      ..writeln()
      ..writeln(
        '| 用例 | 状态 | 轮次 | 请求数 | Token | 耗时 | 补丁数 | 工具报错 | 编译/试播 | 异常标记 |',
      )
      ..writeln(
        '| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |',
      );

    for (final result in results) {
      final m = result.metrics;
      final tokenText = m.tokensKnown ? '${m.totalTokens}' : '未知';
      final durationText = '${(m.durationMs / 1000).toStringAsFixed(1)}s';
      final verifyText =
          '${m.compileOk ? '编译✓' : '编译✗'} / ${m.deliveryVerdict ?? '无'}';
      final anomaliesText = m.anomalies.isEmpty ? '无' : m.anomalies.join(', ');
      buf.writeln(
        '| `${result.scenarioId}` | ${result.status.name} | ${result.turnsExecuted} '
        '| ${m.modelRequestCount} | $tokenText | $durationText | ${m.patchCount} '
        '| ${m.totalToolErrors} | $verifyText | $anomaliesText |',
      );
    }

    for (final result in results) {
      final m = result.metrics;
      buf
        ..writeln()
        ..writeln('## ${result.scenarioTitle}（`${result.scenarioId}`）')
        ..writeln()
        ..writeln('- 状态：`${result.status.name}`')
        ..writeln('- 产物目录：`${result.outputDir}`');
      if (result.skipReason != null) {
        buf.writeln('- 跳过原因：${redactEvalSecrets(result.skipReason!, secrets)}');
      }
      if (result.errorMessage != null) {
        buf.writeln(
          '- 错误信息：${redactEvalSecrets(result.errorMessage!, secrets)}',
        );
      }
      buf
        ..writeln(
          '- 剧本概况：${m.sceneCount} 幕 / ${m.beatCount} 镜 / ${m.commandCount} 条指令 / ${m.customAssetCount} 个自定义素材 / ${m.previewFrameCount} 帧试播图',
        )
        ..writeln(
          '- 交付结论：`verdict=${m.deliveryVerdict ?? '无'}`, `visualVerified=${m.deliveryVisualVerified}`',
        );
      if (m.toolCallCounts.isNotEmpty) {
        final dist = m.toolCallCounts.entries
            .map((e) {
              final err = m.toolErrorCounts[e.key] ?? 0;
              return err > 0
                  ? '`${e.key}`×${e.value}(错$err)'
                  : '`${e.key}`×${e.value}';
            })
            .join('、');
        buf.writeln('- 工具调用分布：$dist');
      }
      if (m.toolErrorSamples.isNotEmpty) {
        buf.writeln('- 工具报错摘要：');
        for (final sample in m.toolErrorSamples) {
          buf.writeln('  - ${redactEvalSecrets(sample, secrets)}');
        }
      }
      if (m.anomalies.isNotEmpty) {
        buf.writeln('- 异常清单：${m.anomalies.map((e) => '`$e`').join('、')}');
      }
      if (m.deliveryUnresolvedIssues.isNotEmpty) {
        buf.writeln('- 未解决问题：');
        for (final issue in m.deliveryUnresolvedIssues) {
          buf.writeln('  - ${redactEvalSecrets(issue, secrets)}');
        }
      }
    }

    await File(summaryMdPath)
        .writeAsString(redactEvalSecrets(buf.toString(), secrets), flush: true);
  }

  static EvalCaseStatus _classifyCaseStatus({
    required List<String> anomalies,
    required bool compileOk,
    required BuiltinAgentRunState runState,
  }) {
    const fatalAnomalies = <String>{
      'COMPILE_FAILED',
      'BUDGET_EXCEEDED',
      'TIMED_OUT',
      'STUCK_CONFIRMATION',
      'UNCAUGHT_ERROR',
      'UNPAIRED_TOOL_CALL_ID',
    };
    if (!compileOk ||
        runState == BuiltinAgentRunState.failed ||
        anomalies.any(fatalAnomalies.contains)) {
      return EvalCaseStatus.failed;
    }
    if (anomalies.isNotEmpty) {
      return EvalCaseStatus.warning;
    }
    return EvalCaseStatus.passed;
  }

  @visibleForTesting
  static bool isToolErrorMessage(String raw) {
    final trimmed = raw.trim();
    if (trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          // 显式成功响应不再落入文本匹配，避免嵌套 preview/校验字段被误判为工具报错。
          if (decoded['ok'] == true || decoded['success'] == true) {
            return false;
          }
          if (decoded['ok'] == false || decoded['success'] == false) {
            return true;
          }
          final error = decoded['error'];
          if (error != null && (error is! String || error.trim().isNotEmpty)) {
            return true;
          }
          return false;
        }
      } catch (_) {
        // 回退文本匹配。
      }
    }
    final compact = trimmed.replaceAll(' ', '');
    return compact.contains('"ok":false') ||
        compact.contains('"success":false') ||
        compact.startsWith('{"error"');
  }

  static bool _isDryRunPatch(String raw) {
    final trimmed = raw.trim();
    if (!trimmed.startsWith('{')) return false;
    try {
      final decoded = jsonDecode(trimmed);
      return decoded is Map && decoded['dryRun'] == true;
    } catch (_) {
      return false;
    }
  }

  static int _bytesSignature(Uint8List bytes) {
    var hash = bytes.length;
    final step = bytes.length > 512 ? bytes.length ~/ 256 : 1;
    for (var i = 0; i < bytes.length; i += step) {
      hash = 0x1fffffff & (hash * 31 + bytes[i]);
    }
    return hash;
  }

  static String _extensionForBytes(Uint8List bytes, String mimeType) {
    final detected = detectImageMimeType(bytes) ?? mimeType.toLowerCase();
    return switch (detected) {
      'image/jpeg' || 'image/jpg' => 'jpg',
      'image/webp' => 'webp',
      _ => 'png',
    };
  }
}

String _canonicalJson(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((k) => k.toString()).toList()..sort();
    final sorted = <String, Object?>{
      for (final key in keys) key: _normalizeJsonForCompare(value[key]),
    };
    return jsonEncode(sorted);
  }
  return jsonEncode(_normalizeJsonForCompare(value));
}

Object? _normalizeJsonForCompare(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((k) => k.toString()).toList()..sort();
    return <String, Object?>{
      for (final key in keys) key: _normalizeJsonForCompare(value[key]),
    };
  }
  if (value is List) {
    return [for (final item in value) _normalizeJsonForCompare(item)];
  }
  return value;
}

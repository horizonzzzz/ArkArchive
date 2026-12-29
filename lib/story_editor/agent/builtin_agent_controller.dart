import 'dart:async';
import 'dart:convert';

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as image;
import 'package:crypto/crypto.dart';

import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/builtin_story_editing_prompt.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/agent/editor_lore_provider.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/agent/sprite_matting_dialog.dart';
import 'package:arknights_story_player/story_editor/preview_runner/preview_runner.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/shared.dart';

Future<Uint8List?> _encodeRgbaAsPng(
  Uint8List rgba,
  int width,
  int height,
) async {
  if (width <= 0 || height <= 0 || rgba.length < width * height * 4) {
    return null;
  }
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    Uint8List.fromList(rgba),
    width,
    height,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  final image = await completer.future;
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) return null;
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    image.dispose();
  }
}

Uint8List? _encodePreviewJpeg(Uint8List png) {
  try {
    final decoded = image.decodePng(png);
    return decoded == null ? null : image.encodeJpg(decoded, quality: 80);
  } on Exception {
    return null;
  }
}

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

const int maxRetainedPreviewImageMessages = 2;

class _AssetPreviewVisualEntry {
  const _AssetPreviewVisualEntry({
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

class _PendingAssetPreviewVisual {
  const _PendingAssetPreviewVisual({
    required this.image,
    required this.gridMode,
    required this.entries,
  });

  final AgentImageAttachment image;
  final String gridMode;
  final List<_AssetPreviewVisualEntry> entries;
}

class _AssetPreviewQueueResult {
  const _AssetPreviewQueueResult({
    this.queued = 0,
    this.gridMode = '',
    this.grid = const [],
  });

  static const empty = _AssetPreviewQueueResult();

  final int queued;
  final String gridMode;
  final List<_AssetPreviewVisualEntry> grid;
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

/// 内置对话 Agent 外层循环的运行状态。
enum BuiltinAgentRunState {
  idle,
  running,
  awaitingImageConfirmation,
  awaitingAttachmentConfirmation,
  stopped,
  completed,
  failed,
}

/// 用户附件在本轮对话中的用途；用途隔离决定它能否被写入作品素材库。
enum UserAttachmentUsage { understand, imageReference, projectAsset }

/// 用户发往内置 Agent 的一条附件输入。
class UserMessageAttachmentInput {
  const UserMessageAttachmentInput({
    required this.id,
    required this.name,
    required this.bytes,
    required this.mimeType,
    this.usages = const {UserAttachmentUsage.understand},
    this.assetCategory,
    this.targetBeatHint,
  });

  final String id, name;
  final Uint8List bytes;
  final String mimeType;
  final Set<UserAttachmentUsage> usages;
  final String? assetCategory;
  final String? targetBeatHint;
}

/// 展示层可用的用户附件元数据，不包含内部提示拼接文本。
class AgentUserAttachmentSummary {
  const AgentUserAttachmentSummary({
    required this.id,
    required this.name,
    required this.mimeType,
    required this.sizeBytes,
    required this.usages,
    this.assetCategory,
    this.targetBeatHint,
    this.thumbnailBytes,
  });

  final String id;
  final String name;
  final String mimeType;
  final int sizeBytes;
  final Set<UserAttachmentUsage> usages;
  final String? assetCategory;
  final String? targetBeatHint;
  final Uint8List? thumbnailBytes;
}

enum AttachmentUsageProposalStatus { pending, accepted, rejected }

/// 将仅用于理解/参考的附件升级为作品素材前的用户确认提议。
class AttachmentUsageProposal {
  const AttachmentUsageProposal({
    required this.proposalId,
    required this.attachmentId,
    required this.fileName,
    required this.mimeType,
    required this.proposedUsages,
    this.targetBeatRef,
    this.assetCategory,
    this.reason = '',
    this.thumbnailBytes,
    this.status = AttachmentUsageProposalStatus.pending,
  });

  final String proposalId;
  final String attachmentId;
  final String fileName;
  final String mimeType;
  final Set<UserAttachmentUsage> proposedUsages;
  final String? targetBeatRef;
  final String? assetCategory;
  final String reason;
  final Uint8List? thumbnailBytes;
  final AttachmentUsageProposalStatus status;

  AttachmentUsageProposal copyWith({AttachmentUsageProposalStatus? status}) =>
      AttachmentUsageProposal(
        proposalId: proposalId,
        attachmentId: attachmentId,
        fileName: fileName,
        mimeType: mimeType,
        proposedUsages: proposedUsages,
        targetBeatRef: targetBeatRef,
        assetCategory: assetCategory,
        reason: reason,
        thumbnailBytes: thumbnailBytes,
        status: status ?? this.status,
      );
}

/// 一轮用户请求的写入结果汇总，只记录确实发生写入的轮次。
class BuiltinAgentTurnSummary {
  const BuiltinAgentTurnSummary({
    required this.turnId,
    required this.patchCount,
    required this.affectedBeatRefs,
    required this.summary,
    required this.verdict,
    this.visualVerified = false,
  });

  final String turnId;
  final int patchCount;
  final List<String> affectedBeatRefs;
  final String summary;
  final PreviewVerdict verdict;
  final bool visualVerified;
}

/// 单次运行的预算与安全上限；所有数值都计入同一轮用户请求的预算。
class BuiltinAgentBudget {
  const BuiltinAgentBudget({
    this.maxRevisionsPerIssue = 3,
    this.maxUnchangedVerdicts = 2,
    this.maxAttachmentsPerMessage = 6,
    this.maxEstimatedPayloadBytes = 8 * 1024 * 1024,
    this.maxRetriesOnTransientError = 2,
    this.progressReportIntervalTurns = 12,
  });

  final int maxRevisionsPerIssue;
  final int maxUnchangedVerdicts;
  final int maxAttachmentsPerMessage;
  final int maxEstimatedPayloadBytes;
  final int maxRetriesOnTransientError;

  /// 连续静默工具迭代达到该轮数后，在请求尾部临时提示模型先同步进度；`<= 0` 关闭。
  final int progressReportIntervalTurns;
}

/// 交付结论：只有通过终检的写入才允许标记为 [PreviewVerdict.passed]。
class BuiltinAgentDelivery {
  const BuiltinAgentDelivery({
    required this.verdict,
    required this.summary,
    this.unresolvedIssues = const [],
    this.visualVerified = false,
    this.visualPendingReview = true,
    this.reportId,
    this.revision = 0,
    this.sentFrameIds = const {},
    this.citedFrameIds = const {},
    this.earlyStopped = false,
  });

  final PreviewVerdict verdict;
  final String summary;
  final List<String> unresolvedIssues;
  final bool visualVerified;
  final bool visualPendingReview;
  final String? reportId;
  final int revision;
  final Set<String> sentFrameIds;
  final Set<String> citedFrameIds;
  final bool earlyStopped;

  bool get passed => verdict == PreviewVerdict.passed;
}

class _StopLoop implements Exception {
  const _StopLoop();
}

/// 内置对话 Agent 的外层循环控制器。
///
/// 控制器只负责编排：调用模型、执行受控工具、在写入后自动试播并回传证据，
/// 所有写权限与素材安全边界仍由 [EditorWorkspaceService] 与显式确认流程兜底。
class BuiltinAgentController extends ChangeNotifier {
  BuiltinAgentController({
    required this.workspace,
    required this.previewService,
    required this.imageGenService,
    required this.sessionStore,
    required this.modelAdapter,
    required this.settingsProvider,
    required this.chatApiKeyProvider,
    this.imageApiKeyProvider,
    this.activeContextProvider,
    this.assetThumbnailLoader,
    this.budget = const BuiltinAgentBudget(),
    this.retryDelay,
    this.previewChecksProvider,
    this.onPatchCommitted,
    this.onBeforeFirstWriteInSession,
    this.onBeforePatchApply,
    this.onTurnCompleted,
    this.loreProvider,
  });

  final EditorWorkspaceService workspace;
  final StoryPreviewService previewService;
  final ImageGenService imageGenService;
  final AgentSessionStore sessionStore;
  final ChatModelAdapter modelAdapter;
  final AiSettings Function() settingsProvider;
  final Future<String?> Function() chatApiKeyProvider;
  final Future<String?> Function()? imageApiKeyProvider;
  final EditorActiveContext? Function()? activeContextProvider;

  /// 为 `asset_preview` 加载官方背景、CG 或立绘主图字节，本地无图时调用。
  final Future<Uint8List?> Function(String assetKey)? assetThumbnailLoader;
  final BuiltinAgentBudget budget;
  final Duration Function(int attempt)? retryDelay;

  /// 自动试播的检查项提供者；生产默认空检查，测试可注入时间检查。
  final PreviewChecks Function(EditorWorkspaceService workspace)?
  previewChecksProvider;
  final void Function(PatchOutcome outcome, String turnId, String summary)?
  onPatchCommitted;
  final Future<void> Function()? onBeforeFirstWriteInSession;

  /// 补丁落盘前的提交钩子；用于先把未失焦编辑同步到工作区，使版本号冲突显式暴露。
  final FutureOr<void> Function()? onBeforePatchApply;
  final void Function(String turnId, BuiltinAgentTurnSummary summary)?
  onTurnCompleted;

  /// 剧情与人物档案的只读检索提供者；未注入时不暴露 lore 工具。
  final EditorLoreProvider? loreProvider;

  BuiltinAgentRunState _state = BuiltinAgentRunState.idle;
  EditorSession? _session;
  String? _boundLease;
  String? _lastError;
  String? _lastNotice;
  String? _lastPreviewError;
  EditorActiveContext? _lastActiveContext;

  List<AgentChatMessage> _messages = [];
  static const Duration _streamNotifyInterval = Duration(milliseconds: 60);
  String _streamingAssistantText = '';
  String? _activeToolName;
  Timer? _streamNotifyTimer;
  DateTime? _lastStreamNotifyAt;
  String? _contextSummary;
  int _compressedMessageCount = 0;
  String? _activeConversationId;
  AgentConversationSummary? _activeConversationSummary;
  bool _hasExternalProjectChange = false;
  bool _managingHistory = false;
  bool _disposed = false;

  bool get canManageConversations =>
      !_disposed && !_hasActiveRun && !_managingHistory;

  int _conversationSeq = 0;
  int? _lastPromptTokens;
  int _messagesCountAtLastUsage = 0;
  String? _lastContextModelId;
  int _lastCompressedCountAtUsage = -1;
  int _runGeneration = 0;
  bool _stopRequested = false;
  AiCancelToken? _cancelToken;
  PreviewCancellationToken? _activePreviewToken;

  int _modelRequestCount = 0;
  int _outerTurnCount = 0;
  int _silentToolTurns = 0;
  int _finalFeedbackCount = 0;
  bool _wroteThisRun = false;
  bool _earlyStopped = false;

  PreviewReport? _lastReport;
  final Map<String, PreviewReport> _previewByRoute = {};
  StoryValidateResult? _lastValidate;
  int? _lastValidateRevision;
  final Set<String> _scopeViolations = {};
  PreviewReport? _pendingPreviewFeedback;
  final List<_PendingAssetPreviewVisual> _pendingAssetPreviewVisuals =
      <_PendingAssetPreviewVisual>[];
  final Set<String> _previewedAssetKeysInTurn = <String>{};
  final Map<String, int> _loreCallCountsInTurn = <String, int>{};
  static const int _maxAssetPreviewThumbnails = 9;
  static const Duration _assetPreviewThumbnailTimeout = Duration(seconds: 10);

  int _previewRunCount = 0;
  String? _lastPreviewSignature;
  int _unchangedVerdicts = 0;
  Set<String> _activeIssueCodes = {};
  final Map<String, int> _issueRevisionCounts = {};

  final Map<String, UserMessageAttachmentInput> _attachmentsById = {};
  final Set<String> _sentFrameIds = {};
  final Set<String> _citedFrameIds = {};
  final Set<String> _rejectedProposalIds = {};
  AttachmentUsageProposal? _pendingAttachmentUsageProposal;
  String? _currentTurnId;
  int _runSeq = 0;
  int _turnPatchCount = 0;
  final Set<String> _turnAffectedBeatRefs = <String>{};
  final List<BuiltinAgentTurnSummary> _turnSummaries = [];
  BuiltinAgentTurnSummary? _lastTurnSummary;
  bool _turnSummaryRecorded = false;
  bool _firstWriteSnapshotDone = false;
  ImageProposal? _pendingProposal;
  final List<ImageProposal> _queuedImageProposals = <ImageProposal>[];
  ImageProposal? _activeImageProposal;
  ImageCancellationToken? _activeImageCancelToken;
  bool _activeImageRetryInFlight = false;
  ImageGenResult? _lastImageGenResult;
  final Map<String, List<GeneratedImage>> _generatedImages = {};
  List<GeneratedImage> _lastGeneratedImages = const [];
  final Map<String, EditorActiveContext?> _turnModelContexts = {};
  final Map<String, List<AgentUserAttachmentSummary>> _turnAttachmentSummaries =
      {};
  final Map<String, List<UserMessageAttachmentInput>> _turnAttachmentInputs =
      {};

  BuiltinAgentDelivery? _lastDelivery;

  // ---------------------------------------------------------------------------
  // 只读状态
  // ---------------------------------------------------------------------------

  BuiltinAgentRunState get state => _state;
  EditorSession? get session => _session;
  List<AgentChatMessage> get messages => List.unmodifiable(_messages);
  String? get activeConversationId => _activeConversationId;
  AgentConversationSummary? get activeConversationSummary =>
      _activeConversationSummary;
  List<AgentConversationSummary> get conversations => workspace.conversations;
  bool get hasExternalProjectChange => _hasExternalProjectChange;
  String? get contextSummary => _contextSummary;
  int get compressedMessageCount => _compressedMessageCount;

  /// 忽略「打开该历史对话后作品发生外部变更」提示条。
  void dismissExternalProjectChangeNotice() {
    if (!_hasExternalProjectChange) return;
    _hasExternalProjectChange = false;
    notifyListeners();
  }

  /// 当前流式生成中的临时助手正文，仅用于 UI 实时展示，不落盘也不进入模型上下文。
  String get streamingAssistantText => _streamingAssistantText;

  /// 当前正在执行的工具名，仅用于 UI 展示实时步骤阶段。
  String? get activeToolName => _activeToolName;
  String? get lastError => _lastError;
  String? get lastNotice => _lastNotice;
  String? get lastPreviewError => _lastPreviewError;
  int get modelRequestCount => _modelRequestCount;
  int get outerTurnCount => _outerTurnCount;
  int get silentToolTurns => _silentToolTurns;
  BuiltinAgentDelivery? get lastDelivery => _lastDelivery;
  PreviewReport? get lastReport => _lastReport;
  StoryValidateResult? get lastValidate => _lastValidate;
  ImageProposal? get pendingImageProposal => _pendingProposal;
  ImageProposal? get activeImageProposal => _activeImageProposal;
  List<AgentUserAttachmentSummary> attachmentsForTurn(String? turnId) {
    if (turnId == null) return const [];
    return List.unmodifiable(_turnAttachmentSummaries[turnId] ?? const []);
  }

  AttachmentUsageProposal? get pendingAttachmentUsageProposal =>
      _pendingAttachmentUsageProposal;
  String? get currentTurnId => _currentTurnId;
  BuiltinAgentTurnSummary? get lastTurnSummary => _lastTurnSummary;
  List<BuiltinAgentTurnSummary> get turnSummaries =>
      List.unmodifiable(_turnSummaries);
  ImageGenResult? get lastImageGenResult => _lastImageGenResult;
  List<GeneratedImage> get lastGeneratedImages => _lastGeneratedImages;
  Set<String> get sentFrameIds => Set.unmodifiable(_sentFrameIds);
  Set<String> get citedFrameIds => Set.unmodifiable(_citedFrameIds);
  Set<String> get rejectedProposalIds => Set.unmodifiable(_rejectedProposalIds);
  List<OriginalSentenceEntry> get originalSentences =>
      List.unmodifiable(workspace.originalSentences);
  Map<String, RequestRecord> get requestRecords =>
      Map.unmodifiable(workspace.requestRecords);
  List<UnknownBillingRecord> get unknownBilling =>
      List.unmodifiable(workspace.unknownBilling);
  List<PendingCandidate> get pendingCandidates =>
      List.unmodifiable(workspace.pendingCandidates);
  EditorActiveContext? get lastActiveContext => _lastActiveContext;

  // ---------------------------------------------------------------------------
  // 会话绑定与恢复
  // ---------------------------------------------------------------------------

  /// 绑定当前工作区会话（只读或可写）；绑定可写会话时记录其租约用于后续门控。
  void attachSession(EditorSession session) {
    if (_session?.id != session.id) _firstWriteSnapshotDone = false;
    _session = session;
    _boundLease = session.canWrite ? session.leaseToken : null;
    notifyListeners();
  }

  // 历史操作跨越文件和索引读写。期间拒绝新的发送与切换，不排队到另一条对话中执行。
  Future<T> _manageHistory<T>(T blocked, Future<T> Function() action) async {
    if (!canManageConversations) return blocked;
    _managingHistory = true;
    notifyListeners();
    try {
      return await action();
    } finally {
      _managingHistory = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// 从持久化存储恢复本作品的当前活跃对话、原句索引与约束等。
  ///
  /// 恢复只用于展示与续聊，绝不自动重放任何未确认的写操作或生图请求。
  Future<void> restoreFromStore() =>
      _manageHistory<void>(null, _restoreFromStore);

  Future<void> _restoreFromStore() async {
    _resetConversationMemoryState();
    _activeConversationId = null;
    _activeConversationSummary = null;
    _hasExternalProjectChange = false;
    final data = await sessionStore.read(workspace.projectId);
    if (_disposed) return;
    for (final item in data.originalSentences) {
      if (!workspace.originalSentences.any((entry) => entry.id == item.id)) {
        workspace.originalSentences.add(item);
      }
    }
    for (final item in data.pendingCandidates) {
      if (!workspace.pendingCandidates.any((entry) => entry.id == item.id)) {
        workspace.pendingCandidates.add(item);
      }
    }
    for (final item in data.unknownBilling) {
      if (!workspace.unknownBilling.any(
        (entry) => entry.requestId == item.requestId && entry.tool == item.tool,
      )) {
        workspace.unknownBilling.add(item);
      }
    }
    for (final entry in data.requestRecords.entries) {
      workspace.requestRecords.putIfAbsent(entry.key, () => entry.value);
    }
    final activeId =
        workspace.activeConversationId ?? data.activeConversationId;
    if (activeId != null && activeId.isNotEmpty) {
      final conversation = await sessionStore.readConversation(
        workspace.projectId,
        activeId,
      );
      if (_disposed) return;
      if (conversation != null) {
        _applyConversationData(conversation);
        _hasExternalProjectChange =
            workspace.revision > conversation.summary.lastProjectRevision;
      } else {
        _activeConversationId = null;
        _activeConversationSummary = null;
        _hasExternalProjectChange = false;
      }
    }
    _state = BuiltinAgentRunState.idle;
  }

  /// 无损新建空白草稿对话；旧对话保留在历史列表中，未发送首条消息前不落盘空条目。
  Future<void> startNewConversation() =>
      _manageHistory<void>(null, _startNewConversation);

  Future<void> _startNewConversation() async {
    final shouldSeal = _activeConversationId != null && _messages.isNotEmpty;
    _invalidatePreviousRun();
    if (shouldSeal) {
      await _persistActiveConversation(
        touchUpdatedAt: false,
        stripPreviewFrames: true,
      );
    }
    _resetConversationMemoryState();
    _activeConversationId = null;
    _activeConversationSummary = null;
    _hasExternalProjectChange = false;
    try {
      await workspace.setActiveConversationId(null);
    } catch (_) {
      // 索引落盘失败不应阻断切换为空白草稿态。
    }
  }

  /// 切换到指定历史对话；损坏或缺失时自动清理失效索引并提示用户。
  Future<bool> switchConversation(String conversationId) =>
      _manageHistory<bool>(false, () => _switchConversation(conversationId));

  Future<bool> _switchConversation(String conversationId) async {
    if (conversationId == _activeConversationId &&
        _activeConversationSummary != null) {
      return true;
    }
    final shouldSeal = _activeConversationId != null && _messages.isNotEmpty;
    _invalidatePreviousRun();
    if (shouldSeal) {
      await _persistActiveConversation(
        touchUpdatedAt: false,
        stripPreviewFrames: true,
      );
      if (_disposed) return false;
    }
    final data = await sessionStore.readConversation(
      workspace.projectId,
      conversationId,
    );
    if (_disposed) return false;
    if (data == null) {
      try {
        await workspace.removeConversationSummary(conversationId);
      } catch (_) {
        // 清理失效索引失败不掩盖缺失提示。
      }
      _rejectNotice('该历史对话文件已损坏或不存在，已从列表移除。');
      return false;
    }
    _resetConversationMemoryState();
    _applyConversationData(data);
    _hasExternalProjectChange =
        workspace.revision > data.summary.lastProjectRevision;
    try {
      await workspace.setActiveConversationId(conversationId);
    } catch (_) {
      // 激活指针落盘失败仍保留已切换的内存状态。
    }
    if (_disposed) return false;
    return true;
  }

  /// 重命名指定对话；保持原 `updatedAt` 不变，且后续消息不再覆盖自定义标题。
  Future<bool> renameConversation(String conversationId, String newTitle) =>
      _manageHistory(
        false,
        () => _renameConversation(conversationId, newTitle),
      );

  Future<bool> _renameConversation(
    String conversationId,
    String newTitle,
  ) async {
    final normalized = _truncateRunes(newTitle.trim(), 60);
    if (normalized.isEmpty) return false;
    AgentConversationSummary? target;
    for (final item in workspace.conversations) {
      if (item.id == conversationId) {
        target = item;
        break;
      }
    }
    if (target == null &&
        _activeConversationId == conversationId &&
        _activeConversationSummary != null) {
      target = _activeConversationSummary;
    }
    if (target == null) return false;
    final updated = target.copyWith(title: normalized, isCustomTitle: true);
    if (conversationId == _activeConversationId) {
      // 活跃对话先同步更新内存摘要再统一落盘，避免与进行中的消息写入产生标题回写竞态。
      _activeConversationSummary = updated;
      await _persistActiveConversation(touchUpdatedAt: false);
      return true;
    }
    try {
      final detail = await sessionStore.readConversation(
        workspace.projectId,
        conversationId,
      );
      if (detail != null) {
        await sessionStore.writeConversation(
          workspace.projectId,
          AgentConversationData(
            conversationId: detail.conversationId,
            schemaVersion: detail.schemaVersion,
            summary: updated,
            messages: detail.messages,
            contextSummary: detail.contextSummary,
            compressedMessageCount: detail.compressedMessageCount,
            turnAttachments: detail.turnAttachments,
          ),
        );
      }
      await workspace.upsertConversationSummary(updated, setActive: false);
    } catch (_) {
      return false;
    }
    return true;
  }

  /// 删除指定对话；若删除的是当前活跃对话，则自动切换到最新剩余对话或回到空白草稿。
  Future<void> deleteConversation(String conversationId) =>
      _manageHistory<void>(null, () => _deleteConversation(conversationId));

  Future<void> _deleteConversation(String conversationId) async {
    final isDeletingActive = conversationId == _activeConversationId;
    final candidates = <String>[];
    if (isDeletingActive) {
      _invalidatePreviousRun();
      _resetConversationMemoryState();
      _activeConversationId = null;
      _activeConversationSummary = null;
      _hasExternalProjectChange = false;
      for (final item in workspace.conversations) {
        if (item.id != conversationId) candidates.add(item.id);
      }
    }
    final initialNextId = candidates.isEmpty ? null : candidates.first;
    await sessionStore.deleteConversation(workspace.projectId, conversationId);
    await workspace.removeConversationSummary(
      conversationId,
      nextActiveConversationId: isDeletingActive ? initialNextId : null,
      updateActive: isDeletingActive,
    );
    if (isDeletingActive && candidates.isNotEmpty) {
      var restored = false;
      for (final candidateId in candidates) {
        if (_disposed) return;
        final nextData = await sessionStore.readConversation(
          workspace.projectId,
          candidateId,
        );
        if (_disposed) return;
        if (nextData != null) {
          _applyConversationData(nextData);
          _hasExternalProjectChange =
              workspace.revision > nextData.summary.lastProjectRevision;
          if (candidateId != initialNextId) {
            await workspace.setActiveConversationId(candidateId);
          }
          restored = true;
          break;
        }
        // 顺手移除已损坏的候选索引，继续尝试下一条可用历史对话。
        await workspace.removeConversationSummary(
          candidateId,
          nextActiveConversationId: null,
          updateActive: true,
        );
      }
      if (!restored) {
        await workspace.setActiveConversationId(null);
        _activeConversationId = null;
        _activeConversationSummary = null;
        _hasExternalProjectChange = false;
      }
    }
  }

  /// 清空本作品全部历史对话，不撤销作品已保存修改，也不清理作品级计费/请求记录。
  Future<void> clearAllConversations() =>
      _manageHistory<void>(null, _clearAllConversations);

  Future<void> _clearAllConversations() async {
    _invalidatePreviousRun();
    _resetConversationMemoryState();
    _activeConversationId = null;
    _activeConversationSummary = null;
    _hasExternalProjectChange = false;
    try {
      await sessionStore.deleteAllConversations(workspace.projectId);
      await workspace.clearConversationSummaries();
    } catch (_) {
      // 持久化失败不应阻断清空当前内存状态。
    }
  }

  // ---------------------------------------------------------------------------
  // 用户消息与附件
  // ---------------------------------------------------------------------------

  /// 发送用户消息并驱动外层循环。
  ///
  /// 前置拦截（附件数、请求体估算、模型不支持工具、未配置）均零模型调用。
  Future<void> sendUserMessage(
    String text, {
    List<UserMessageAttachmentInput> attachments =
        const <UserMessageAttachmentInput>[],
  }) async {
    if (_disposed || _managingHistory) return;
    if (_hasActiveRun) {
      _rejectNotice('当前已有运行中的任务，请先等待完成或停止。');
      return;
    }
    _lastError = null;
    _lastNotice = null;
    _lastDelivery = null;
    _lastImageGenResult = null;
    _activeImageCancelToken?.cancel();
    _activeImageCancelToken = null;
    _activeImageProposal = null;
    _queuedImageProposals.clear();
    _generatedImages.clear();
    _lastGeneratedImages = const [];
    _lastPreviewError = null;

    final settings = settingsProvider();
    if (attachments.length > budget.maxAttachmentsPerMessage) {
      _rejectNotice('单条消息最多 ${budget.maxAttachmentsPerMessage} 个文件，请分批发送。');
      return;
    }
    final context = activeContextProvider?.call() ?? workspace.activeContext;
    _lastActiveContext = context;
    final estimated = _estimatePayloadBytes(text, attachments);
    if (estimated > budget.maxEstimatedPayloadBytes) {
      _rejectNotice(
        '请求体估算大小约 $estimated 字节，超过上限 ${budget.maxEstimatedPayloadBytes} 字节，请减少或压缩附件后重试。',
      );
      return;
    }
    final capability = settings.chat.capabilityCache;
    if (capability != null && !capability.toolsOk) {
      _rejectNotice(
        '当前模型未通过工具调用能力检测（toolsOk=false），已拒绝进入自动编排循环，请切换支持工具调用的模型或重新检测。',
      );
      return;
    }
    if (!settings.chat.enabled ||
        settings.chat.baseUrl.trim().isEmpty ||
        settings.chat.modelId.trim().isEmpty) {
      _rejectNotice('对话模型未配置或未启用，请先在 AI 设置中完成配置。');
      return;
    }

    final turnId = 'turn-${DateTime.now().millisecondsSinceEpoch}-${_runSeq++}';
    _currentTurnId = turnId;
    _turnPatchCount = 0;
    _turnAffectedBeatRefs.clear();
    _turnSummaryRecorded = false;
    _lastDelivery = null;
    _lastTurnSummary = null;
    _hasExternalProjectChange = false;
    final userMessage = _buildUserMessage(text, attachments, context, settings);
    _resetRunBudget();
    _registerAttachments(attachments);
    _session ??= workspace.openSession(
      ownerKind: EditorSessionOwnerKind.builtinAgent,
    );
    _boundLease = _session!.canWrite ? _session!.leaseToken : null;

    _stripHistoricalPreviewFrames();
    _messages.add(userMessage);
    if (_activeConversationId == null) {
      final now = DateTime.now();
      final conversationId = _newConversationId();
      final title = _deriveConversationTitle(text, attachments);
      _activeConversationId = conversationId;
      _activeConversationSummary = AgentConversationSummary(
        id: conversationId,
        title: title,
        isCustomTitle: false,
        createdAt: now,
        updatedAt: now,
        messageCount: _messages.length,
        turnCount: _countUserTurns(),
        previewText: _derivePreviewText(),
        hasCompressedHistory: _hasCompressedHistory(),
        lastProjectRevision: workspace.revision,
      );
    }
    // 首条消息落盘期间也属于本轮，避免快速切换或重复发送抢占对话。
    _runGeneration++;
    _stopRequested = false;
    final gen = _runGeneration;
    _cancelToken = AiCancelToken();
    _state = BuiltinAgentRunState.running;
    notifyListeners();
    await _persistMessage(userMessage);
    if (!_isActive(gen)) return;
    await _driveLoop(gen);
  }

  void _stripHistoricalPreviewFrames() {
    // 试播摘要继续参与对话。用户附件与当前轮试播图不受影响。
    const note = '\n历史试播帧的图片已移除，保留帧号和文字摘要。';
    var removed = false;
    for (var i = 0; i < _messages.length; i++) {
      final message = _messages[i];
      if (message.displayKind == AgentMessageDisplayKind.previewFeedback &&
          message.images.isNotEmpty) {
        _messages[i] = AgentChatMessage.user(
          message.text + note,
          displayKind: message.displayKind,
          turnId: message.turnId,
        );
        removed = true;
      }
    }
    // 上一次请求的 token 统计包含已移除的图片，不能作为下一轮的估算基准。
    if (removed) _lastPromptTokens = null;
  }

  /// 恢复当前暂停/空闲对话的模型循环（不重置本次运行统计）。
  Future<void> _continueLoop() async {
    _silentToolTurns = 0;
    _runGeneration++;
    _stopRequested = false;
    final gen = _runGeneration;
    _cancelToken = AiCancelToken();
    _state = BuiltinAgentRunState.running;
    notifyListeners();
    await _driveLoop(gen);
  }

  void _resetRunBudget() {
    _modelRequestCount = 0;
    _outerTurnCount = 0;
    _silentToolTurns = 0;
    _finalFeedbackCount = 0;
    _wroteThisRun = false;
    _earlyStopped = false;
    _lastReport = null;
    _previewByRoute.clear();
    _lastValidate = null;
    _lastValidateRevision = null;
    _scopeViolations.clear();
    _pendingPreviewFeedback = null;
    _previewRunCount = 0;
    _lastPreviewSignature = null;
    _unchangedVerdicts = 0;
    _activeIssueCodes = {};
    _issueRevisionCounts.clear();
    _sentFrameIds.clear();
    _citedFrameIds.clear();
    _rejectedProposalIds.clear();
    _attachmentsById.clear();
    _pendingProposal = null;
    _queuedImageProposals.clear();
    _activeImageCancelToken?.cancel();
    _activeImageCancelToken = null;
    _pendingAttachmentUsageProposal = null;
    _pendingAssetPreviewVisuals.clear();
    _previewedAssetKeysInTurn.clear();
    _loreCallCountsInTurn.clear();
  }

  AgentChatMessage _buildUserMessage(
    String text,
    List<UserMessageAttachmentInput> attachments,
    EditorActiveContext? context,
    AiSettings settings,
  ) {
    final turnId = _currentTurnId;
    if (turnId != null) {
      _turnModelContexts[turnId] = context;
      _turnAttachmentSummaries[turnId] = [
        for (final item in attachments)
          AgentUserAttachmentSummary(
            id: item.id,
            name: item.name,
            mimeType: item.mimeType,
            sizeBytes: item.bytes.length,
            usages: Set.unmodifiable(item.usages),
            assetCategory: item.assetCategory,
            targetBeatHint: item.targetBeatHint,
            thumbnailBytes: item.mimeType.startsWith('image/')
                ? Uint8List.fromList(item.bytes)
                : null,
          ),
      ];
      _turnAttachmentInputs[turnId] = List.of(attachments);
    }
    final canVisual = _canSendImages(settings);
    final images = <AgentImageAttachment>[];
    if (canVisual) {
      for (final item in attachments) {
        final mime = item.mimeType.startsWith('image/')
            ? item.mimeType
            : detectImageMimeType(item.bytes);
        if (mime == null) continue;
        if (!item.usages.contains(UserAttachmentUsage.understand) &&
            !item.usages.contains(UserAttachmentUsage.imageReference)) {
          continue;
        }
        images.add(
          AgentImageAttachment(
            bytes: Uint8List.fromList(item.bytes),
            mimeType: mime,
            label: item.name,
          ),
        );
      }
    }
    return AgentChatMessage.user(
      text.trim(),
      images: images,
      displayKind: AgentMessageDisplayKind.userPrompt,
      turnId: turnId,
    );
  }

  String _composeUserPromptText(
    String pureText,
    List<UserMessageAttachmentInput> attachments,
    EditorActiveContext? context,
    AiSettings settings,
  ) {
    final buffer = StringBuffer();
    if (context != null) {
      buffer.writeln('[当前编辑器上下文]');
      if (context.sceneRef != null) {
        buffer.writeln('sceneRef: ${context.sceneRef}');
      }
      if (context.beatRef != null) {
        buffer.writeln('beatRef: ${context.beatRef}');
      }
      if (context.commandRefs.isNotEmpty) {
        buffer.writeln('commandRefs: ${context.commandRefs.join(', ')}');
      }
      if (context.playheadTimeMs != null) {
        buffer.writeln('playheadTimeMs: ${context.playheadTimeMs}');
      }
    }
    buffer.writeln(pureText.trim());
    if (attachments.isNotEmpty) {
      buffer.writeln('[用户附件]');
      for (final item in attachments) {
        final usages = item.usages.map((usage) => usage.name).join(',');
        buffer.writeln(
          '- id=${item.id} name=${item.name} type=${item.mimeType} '
          'size=${item.bytes.length} usages=$usages'
          '${item.assetCategory != null ? ' category=${item.assetCategory}' : ''}'
          '${item.targetBeatHint != null ? ' targetBeat=${item.targetBeatHint}' : ''}',
        );
      }
      buffer.writeln(
        '附件用途说明：usages 包含 projectAsset 的附件可直接调用 asset_import(attachmentRef=...) 导入作品素材库；'
        '仅含 understand 但用户要求放入作品时，必须先调用 attachment_usage_propose 请用户确认，不得直接导入。',
      );
    }
    if (!_canSendImages(settings) &&
        attachments.any((item) => item.mimeType.startsWith('image/'))) {
      buffer.writeln('当前模型不支持图片输入：未附带任何图片字节，画面待人工复核。');
    }
    return buffer.toString().trim();
  }

  int _estimatePayloadBytes(
    String text,
    List<UserMessageAttachmentInput> attachments,
  ) {
    var total = utf8.encode(text).length + 1024;
    for (final item in attachments) {
      total += utf8.encode(item.name).length + 128;
      total += (item.bytes.length * 4 + 2) ~/ 3;
    }
    return total;
  }

  void _registerAttachments(List<UserMessageAttachmentInput> attachments) {
    for (final item in attachments) {
      _attachmentsById[item.id] = item;
      // 仅作品素材附件登记到工作区；理解/参考附件绝不进入可导入清单。
      if (!item.usages.contains(UserAttachmentUsage.projectAsset)) continue;
      final purpose = item.usages.contains(UserAttachmentUsage.imageReference)
          ? 'imageGen'
          : 'adopt';
      try {
        workspace.attachments.add(
          EditorAttachment(
            ref: item.id,
            name: item.name,
            bytes: item.bytes,
            purpose: purpose,
            mediaType: item.mimeType,
            targetBeatRef: item.targetBeatHint,
          ),
        );
      } catch (_) {
        // 工作区附件列表可能是不可变默认值；控制器自身仍按用途隔离处理。
      }
    }
  }

  /// 按附件 id 或文件名查找本轮登记的附件。
  UserMessageAttachmentInput? _resolveAttachment(String ref) {
    final direct = _attachmentsById[ref];
    if (direct != null) return direct;
    for (final item in _attachmentsById.values) {
      if (item.name == ref) return item;
    }
    return null;
  }

  void _rejectNotice(String message) {
    _lastNotice = message;
    _lastError = message;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // 主循环
  // ---------------------------------------------------------------------------

  bool _isActive(int generation) =>
      generation == _runGeneration &&
      !_stopRequested &&
      _state != BuiltinAgentRunState.stopped;

  bool _isWriteLeaseValid() {
    final session = _session;
    if (session == null) return false;
    if (_stopRequested || _state == BuiltinAgentRunState.stopped) return false;
    if (!session.canWrite) return false;
    final lease = session.leaseToken;
    if (lease == null) return false;
    if (_boundLease != null && lease != _boundLease) return false;
    return true;
  }

  Future<void> _driveLoop(int generation) async {
    while (_isActive(generation)) {
      if (_earlyStopped) {
        await _deliverTerminal(
          generation,
          verdict: PreviewVerdict.partial,
          earlyStopped: true,
          summary: '连续试播判定未变化，已提前停止并交付可恢复草稿。',
        );
        return;
      }
      final settings = settingsProvider();
      await _maybeCompressHistory(settings);
      if (!_isActive(generation)) return;
      if (!settings.chat.enabled ||
          settings.chat.baseUrl.trim().isEmpty ||
          settings.chat.modelId.trim().isEmpty) {
        await _fail(generation, '对话模型未配置或未启用。');
        return;
      }
      final apiKey = await chatApiKeyProvider();
      if (!_isActive(generation)) return;
      if (apiKey == null || apiKey.trim().isEmpty) {
        await _fail(generation, '缺少对话模型 API Key，已停止（不会切换服务商）。');
        return;
      }

      final exposed = _exposedToolSpecs(_session, settings);
      final allowedNames = {for (final spec in exposed) spec.name};
      final request = ChatTurnRequest(
        config: settings.chat,
        apiKey: apiKey,
        modelIdOverride: settings.chat.modelId,
        messages: _buildRequestMessages(settings),
        tools: exposed,
        cancelToken: _cancelToken,
        onPartialText: (text) => _handlePartialText(generation, text),
      );

      ChatTurnResult result;
      try {
        result = await _sendTurnWithRetry(request, generation);
      } on _StopLoop {
        _clearTransientRunUi();
        return;
      } on ChatModelException catch (error) {
        if (!_isActive(generation)) return;
        _clearTransientRunUi();
        final hint = error.category == ChatModelErrorCategory.authFailed
            ? '鉴权失败，请检查 API Key 或服务地址；控制器不会重试或切换服务商。'
            : '模型调用失败（${error.category.name}）：${error.message}';
        await _fail(generation, hint);
        return;
      } catch (error) {
        if (!_isActive(generation)) return;
        _clearTransientRunUi();
        await _fail(generation, '模型调用异常：$error');
        return;
      }
      if (!_isActive(generation)) return;
      _cancelStreamNotifyTimer();
      _streamingAssistantText = '';
      _outerTurnCount++;
      if (result.text.trim().isNotEmpty) {
        _silentToolTurns = 0;
      } else if (result.toolCalls.isNotEmpty) {
        _silentToolTurns++;
      }

      final assistant = AgentChatMessage.assistant(
        result.text,
        toolCalls: result.toolCalls,
        displayKind: result.text.trim().isNotEmpty
            ? AgentMessageDisplayKind.assistantText
            : result.toolCalls.isNotEmpty
            ? AgentMessageDisplayKind.toolInternal
            : null,
        turnId: _currentTurnId,
        originProtocol:
            (result.originProtocol ?? settings.chat.activeProvider.protocol)
                .name,
        originModelId: result.originModelId ?? result.modelId,
        thinkingBlocks: result.thinkingBlocks,
        providerMetadata: result.providerMetadata,
      );
      _messages.add(assistant);
      await _persistMessage(assistant);
      if (result.usage.promptTokens != null && result.usage.promptTokens! > 0) {
        _lastPromptTokens = result.usage.promptTokens;
        _messagesCountAtLastUsage = _messages.length - 1;
        _lastContextModelId = settings.chat.modelId;
        _lastCompressedCountAtUsage = _compressedMessageCount;
      }
      if (!_isActive(generation)) return;
      _recordCitations(result.text);
      notifyListeners();

      if (result.toolCalls.isEmpty) {
        final delivery = await _finalCheckAndDeliver(generation);
        if (delivery == null) continue;
        return;
      }

      // 同一轮多个工具调用按序串行执行。
      for (var index = 0; index < result.toolCalls.length; index++) {
        if (!_isActive(generation)) return;
        final call = result.toolCalls[index];
        if (_pendingProposal != null && call.name != 'image_propose') {
          // 已有待确认生图提议时不再执行后续非生图工具，补齐协议响应后强暂停。
          for (final rest in result.toolCalls.skip(index)) {
            final paused = AgentChatMessage.tool(
              toolCallId: rest.id,
              toolName: rest.name,
              content: _toolError(
                'PAUSED_FOR_IMAGE_CONFIRMATION',
                '生图提议等待用户确认，本轮其余工具调用未执行。',
              ),
              displayKind: AgentMessageDisplayKind.toolInternal,
              turnId: _currentTurnId,
            );
            _messages.add(paused);
            await _persistMessage(paused);
          }
          _state = BuiltinAgentRunState.awaitingImageConfirmation;
          notifyListeners();
          return;
        }
        String content;
        if (!allowedNames.contains(call.name)) {
          content = _toolError(
            'NOT_AUTHORIZED',
            '工具 ${call.name} 未在本轮暴露清单中，已拒绝执行。',
          );
        } else {
          _activeToolName = call.name;
          notifyListeners();
          try {
            content = await _executeTool(call, generation, settings);
          } finally {
            if (_activeToolName == call.name) _activeToolName = null;
          }
        }
        if (!_isActive(generation)) return;
        final toolMessage = AgentChatMessage.tool(
          toolCallId: call.id,
          toolName: call.name,
          content: content,
          displayKind: AgentMessageDisplayKind.toolInternal,
          turnId: _currentTurnId,
        );
        _messages.add(toolMessage);
        await _persistMessage(toolMessage);
        if (!_isActive(generation)) return;
        notifyListeners();

        if (_pendingAttachmentUsageProposal != null) {
          for (final rest in result.toolCalls.skip(index + 1)) {
            final paused = AgentChatMessage.tool(
              toolCallId: rest.id,
              toolName: rest.name,
              content: _toolError(
                'PAUSED_FOR_ATTACHMENT_CONFIRMATION',
                '附件用途升级提议等待用户确认，本轮其余工具调用未执行。',
              ),
              displayKind: AgentMessageDisplayKind.toolInternal,
              turnId: _currentTurnId,
            );
            _messages.add(paused);
            await _persistMessage(paused);
          }
          _state = BuiltinAgentRunState.awaitingAttachmentConfirmation;
          notifyListeners();
          return;
        }
        if (_earlyStopped) {
          for (final rest in result.toolCalls.skip(index + 1)) {
            final paused = AgentChatMessage.tool(
              toolCallId: rest.id,
              toolName: rest.name,
              content: _toolError(
                'PAUSED_FOR_EARLY_STOP',
                '已触发早停，本轮其余工具调用未执行。',
              ),
              displayKind: AgentMessageDisplayKind.toolInternal,
              turnId: _currentTurnId,
            );
            _messages.add(paused);
            await _persistMessage(paused);
          }
          break;
        }
      }
      if (!_isActive(generation)) return;

      if (_pendingProposal != null) {
        _state = BuiltinAgentRunState.awaitingImageConfirmation;
        notifyListeners();
        return;
      }
      if (_pendingAttachmentUsageProposal != null) {
        _state = BuiltinAgentRunState.awaitingAttachmentConfirmation;
        notifyListeners();
        return;
      }
      if (_pendingAssetPreviewVisuals.isNotEmpty) {
        final pendingVisuals = List<_PendingAssetPreviewVisual>.of(
          _pendingAssetPreviewVisuals,
        );
        _pendingAssetPreviewVisuals.clear();
        if (_canSendImages(settings)) {
          final images = [for (final visual in pendingVisuals) visual.image];
          final entries = [
            for (final visual in pendingVisuals) ...visual.entries,
          ];
          String formatEntry(_AssetPreviewVisualEntry entry) {
            final label = entry.label.trim();
            final display = label.isEmpty || label == entry.key
                ? entry.key
                : '${entry.key}（$label）';
            return '[${entry.gridIndex}] $display';
          }

          final mapping = pendingVisuals.length == 1
              ? pendingVisuals.single.entries.map(formatEntry).join(' · ')
              : [
                  for (final (index, visual) in pendingVisuals.indexed)
                    '图${index + 1}：${visual.entries.map(formatEntry).join(' · ')}',
                ].join('；');
          // 放在全部 tool 响应之后，严格维持 assistant(toolCalls) -> tool... -> user(images) 协议顺序；
          // 标记为 previewFeedback 以便后续新试播或下一轮对话自动剥离旧缩略图。
          final previewMessage = AgentChatMessage.user(
            '素材视觉对比拼图（共 ${entries.length} 项，按左上角编号对应）：$mapping（仅作选图参考，请结合画面选定素材键；后续新试播或下一轮对话会自动剥离这些缩略图）。',
            images: images,
            displayKind: AgentMessageDisplayKind.previewFeedback,
            turnId: _currentTurnId,
          );
          _messages.add(previewMessage);
          await _persistMessage(previewMessage);
          if (!_isActive(generation)) return;
          notifyListeners();
        }
      }
      if (_pendingPreviewFeedback != null) {
        final report = _pendingPreviewFeedback!;
        _pendingPreviewFeedback = null;
        if (!report.stale && report.revision == workspace.revision) {
          // 同批工具可能最后读取的是缓存路线。帧引用应归到实际回传画面的报告。
          _setActiveReport(report);
          await _deliverPreviewFeedback(report, settings, generation);
          if (!_isActive(generation)) return;
        }
      }
      if (_earlyStopped) continue;
      // 继续下一轮模型调用，直到交付、暂停或用户停止。
    }
  }

  Future<ChatTurnResult> _sendTurnWithRetry(
    ChatTurnRequest request,
    int generation,
  ) async {
    var retries = 0;
    while (true) {
      if (!_isActive(generation)) throw const _StopLoop();
      _modelRequestCount++;
      try {
        final result = await modelAdapter.sendTurn(request);
        if (!_isActive(generation)) throw const _StopLoop();
        return result;
      } on ChatModelException catch (error) {
        if (!_isActive(generation)) throw const _StopLoop();
        if (error.category == ChatModelErrorCategory.cancelled ||
            _cancelToken?.isCancelled == true) {
          throw const _StopLoop();
        }
        final authFailure =
            error.category == ChatModelErrorCategory.authFailed ||
            error.statusCode == 401 ||
            error.statusCode == 403;
        if (authFailure) rethrow;
        final nonRetryable =
            error.category == ChatModelErrorCategory.invalidUrl ||
            error.category == ChatModelErrorCategory.modelIncompatible;
        final transient =
            error.retryable ||
            error.category == ChatModelErrorCategory.rateLimited ||
            error.category == ChatModelErrorCategory.networkUnreachable ||
            (error.statusCode != null && error.statusCode! >= 500);
        if (nonRetryable ||
            !transient ||
            retries >= budget.maxRetriesOnTransientError) {
          rethrow;
        }
        retries++;
        if (_streamingAssistantText.isNotEmpty) {
          _clearTransientRunUi();
          notifyListeners();
        }
        final delay =
            retryDelay?.call(retries) ?? Duration(milliseconds: 300 * retries);
        if (delay > Duration.zero) {
          await Future<void>.delayed(delay);
        }
        if (!_isActive(generation)) throw const _StopLoop();
      }
    }
  }

  Future<void> _fail(int generation, String message) async {
    if (!_isActive(generation)) return;
    _clearTransientRunUi();
    _lastError = message;
    _lastNotice = message;
    _state = BuiltinAgentRunState.failed;
    if (_wroteThisRun) {
      final report = _lastReport;
      _lastDelivery = BuiltinAgentDelivery(
        verdict: PreviewVerdict.partial,
        summary: '运行中断：$message',
        unresolvedIssues: _collectUnresolved(report),
        visualVerified: _visualVerified(),
        visualPendingReview: !_visualVerified(),
        reportId: report?.reportId,
        revision: workspace.revision,
        sentFrameIds: Set.unmodifiable(_sentFrameIds),
        citedFrameIds: Set.unmodifiable(_citedFrameIds),
      );
      _recordTurnSummary(PreviewVerdict.partial, '运行中断：$message');
    }
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // 动态工具裁剪与执行
  // ---------------------------------------------------------------------------

  List<AgentToolSpec> _exposedToolSpecs(
    EditorSession? session,
    AiSettings settings,
  ) {
    final specs = <AgentToolSpec>[
      _spec(
        'source_read',
        '读取文本附件或原稿正文。图片附件已直接随对话消息提供，无需对图片附件调用此工具（图片和音频仅返回元数据）。',
        properties: const {
          'attachmentRef': {'type': 'string', 'description': '附件引用 ID'},
          'ref': {'type': 'string', 'description': '同 attachmentRef'},
        },
      ),
      _spec(
        'story_read',
        '按视图读取当前作品结构、详情、源码或差异。view 可选：outline 看大纲；detail 配合 ref（如 s1 / b2 / c1）看详情；source 看编译源码与行号映射；diff 看版本差异（compareRevision 可省略，默认与版本 0 对比）。',
        properties: const {
          'view': {
            'type': 'string',
            'enum': ['outline', 'detail', 'source', 'diff'],
            'description': '读取视图，默认 outline',
          },
          'ref': {
            'type': 'string',
            'description': 'detail 目标引用（如 s1、b2、c1），其他视图可省略',
          },
          'cursor': {'type': 'integer', 'description': '分页游标'},
          'limit': {'type': 'integer', 'description': '返回条数上限'},
          'compareRevision': {
            'type': 'integer',
            'description': 'diff 对比版本号，省略时默认与版本 0 对比',
          },
        },
      ),
      _spec(
        'command_catalog',
        '查询受支持指令目录、参数键名与示例。常用指令：dialogue(args: name, text)、delay(args: time)、background(args: image)、charslot(args: slot, name, focus)。无过滤或按 category / keyword 检索时返回紧凑索引；传 commands（推荐批量）或 command 获取精确指令的完整参数语义与示例。',
        properties: const {
          'keyword': {'type': 'string', 'description': '关键词模糊检索'},
          'category': {'type': 'string', 'description': '分类过滤'},
          'command': {'type': 'string', 'description': '精确指令 tag 名'},
          'commands': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': '批量精确指令 tag 名列表，一次查齐多条指令完整定义',
          },
        },
      ),
      _spec(
        'asset_search',
        '搜索作品素材、可用于作品的附件和官方目录（默认包含官方目录，online 为应用可在线加载的素材键）；返回受控 category、summary、tags、scriptCount 与分类分布 categories',
        properties: const {
          'keyword': {'type': 'string', 'description': '关键词'},
          'type': {
            'type': 'string',
            'description': '类型过滤，支持 background / character / cg / music / sound / image / audio',
          },
          'category': {
            'type': 'string',
            'description': '受控分类筛选（如「室内·建筑」「人物特写」）；可先查看返回中的 categories 分布再筛选',
          },
          'includeMaterials': {
            'type': 'boolean',
            'description': '是否搜索官方素材目录，默认 true',
          },
          'limit': {'type': 'integer', 'description': '返回条数上限，默认 20，上限 50'},
          'cursor': {'type': 'integer', 'description': '分页起始位置'},
        },
      ),
      _spec(
        'asset_preview',
        '查看单个或最多 9 个素材详情；人物立绘同时返回可用形象、差分键与中文表情标签。视觉模式下会把候选背景、CG 或立绘拼成 1 张带 [1]..[N] 编号的 Contact Sheet 对照图（单图则返回轻量缩略图）；同一轮已预览过的素材默认跳过重复拉图',
        properties: const {
          'assetKey': {'type': 'string', 'description': '素材键'},
          'assetKeys': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': '批量素材键列表，去重后最多一次预览 9 个；多图自动拼为 1 张带 [1]..[N] 编号的对照拼图',
          },
          'force': {
            'type': 'boolean',
            'description': '默认 false；仅当确需重新拉取本轮已看过的素材图时传 true',
          },
          'keyword': {'type': 'string', 'description': '素材名称关键词'},
          'includeMaterials': {
            'type': 'boolean',
            'description': '是否搜索官方素材目录，默认 true',
          },
        },
      ),
      _spec('story_validate', '运行作品静态结构与资源引用校验'),
      _spec(
        'story_preview',
        '对当前作品运行离屏试播并返回轨迹、检查项与画面摘要；可用 route 指定分支选项补跑未覆盖分支',
        properties: const {
          'route': {
            'type': 'object',
            'additionalProperties': {'type': 'string'},
            'description':
                '可选分支路线，键为 decision 指令引用（如 c15），值为要选择的选项 value（如 "2"）',
          },
        },
      ),
      _spec(
        'evidence_read',
        '读取试播报告的时间区间、帧或指令证据',
        properties: const {
          'reportId': {'type': 'string', 'description': '试播报告 ID（可省略，默认最新）'},
          'fromMs': {'type': 'number', 'description': '起始毫秒'},
          'toMs': {'type': 'number', 'description': '结束毫秒'},
          'frameId': {'type': 'string', 'description': '帧 ID，如 f001'},
          'commandRef': {'type': 'string', 'description': '指令引用，如 c0'},
          'beatRef': {'type': 'string', 'description': '分镜稳定引用，如 b2'},
        },
      ),
    ];
    if (loreProvider != null) {
      specs.addAll([
        _spec(
          'lore_search',
          '检索明日方舟原作剧情、人物档案与台词（只读）。用于查证原作剧情、人物设定、台词口吻或官方演出参考；不读取当前作品（用 story_read），也不查素材键（用 asset_search）。query 与 chapter/groupType/speaker/personId 至少填一项。',
          properties: const {
            'scope': {
              'type': 'string',
              'enum': ['all', 'dialogue', 'story', 'character'],
              'description': '检索范围，默认 all',
            },
            'query': {'type': 'string', 'description': '关键词'},
            'chapter': {'type': 'string', 'description': '章节过滤'},
            'groupType': {'type': 'string', 'description': '剧情分组类型过滤'},
            'speaker': {'type': 'string', 'description': '说话人过滤'},
            'personId': {'type': 'string', 'description': '人物 ID 过滤'},
            'lineTypes': {
              'type': 'array',
              'items': {'type': 'string'},
              'description': '台词/行类型过滤列表',
            },
            'sort': {
              'type': 'string',
              'enum': ['relevance', 'storyOrder'],
              'description': '排序方式，默认 relevance',
            },
            'limit': {'type': 'integer', 'description': '返回条数上限，默认 8，上限 20'},
            'maxHitsPerStory': {
              'type': 'integer',
              'description': '每篇剧情最多命中数，默认 3，上限 5',
            },
          },
        ),
        _spec(
          'lore_read',
          '展开读取原作剧情文本/原始脚本或人物档案（只读）。target="story" 读取 storyPath 对应剧情：view="text" 查看正文与台词，view="raw" 查看官方的分镜、运镜、转场、音轨节奏或核对原始指令；target="character" 读取人物档案与出场片段。',
          required: const ['target'],
          properties: const {
            'target': {
              'type': 'string',
              'enum': ['story', 'character'],
              'description': '读取目标：story 或 character',
            },
            'storyPath': {'type': 'string', 'description': 'target=story 时的剧情路径'},
            'view': {
              'type': 'string',
              'enum': ['text', 'raw'],
              'description': '剧情读取视图，默认 text',
            },
            'anchorCommandIndex': {
              'type': 'integer',
              'description': 'raw 视图锚点指令序号',
            },
            'anchorLineIndex': {'type': 'integer', 'description': 'text 视图锚点行号'},
            'before': {'type': 'integer', 'description': 'raw 视图前文行数，默认 20，上限 60'},
            'after': {'type': 'integer', 'description': 'raw 视图后文行数，默认 40，上限 80'},
            'startIndex': {'type': 'integer', 'description': 'text 视图起始行，默认 0'},
            'startCommandIndex': {
              'type': 'integer',
              'description': 'raw 视图起始指令序号，默认 0',
            },
            'limit': {'type': 'integer', 'description': '返回上限：text 默认 40、上限 100；raw 默认 60、上限 120；character 默认 20、上限 50'},
            'personId': {'type': 'string', 'description': 'target=character 时的人物 ID'},
            'section': {
              'type': 'string',
              'enum': ['all', 'profile', 'appearances'],
              'description': '人物档案读取范围，默认 all',
            },
            'cursor': {'type': 'integer', 'description': '人物出场分页游标，默认 0'},
          },
        ),
      ]);
    }
    if (session?.canWrite == true) {
      specs.add(
        _spec(
          'asset_import',
          '把已授权且标注为作品素材的附件导入当前作品素材库',
          required: const ['attachmentRef'],
          properties: const {
            'attachmentRef': {'type': 'string', 'description': '已登记的附件 ID'},
          },
        ),
      );
      specs.add(
        _spec(
          'attachment_usage_propose',
          '当附件仅用于理解/参考但用户希望放入作品时，创建用途升级提议并暂停等待用户确认；确认前不得导入素材库',
          required: const ['attachmentRef'],
          properties: const {
            'attachmentRef': {'type': 'string', 'description': '已登记的附件 ID'},
            'targetBeatRef': {'type': 'string', 'description': '可选目标分镜引用'},
            'assetCategory': {'type': 'string', 'description': '可选素材分类'},
            'reason': {'type': 'string', 'description': '请求升级用途的原因'},
          },
        ),
      );
      specs.add(
        _spec(
          'story_patch',
          '提交结构化编辑批次，自动落盘、静态校验并触发离屏试播。'
              'operations 数组每项必须带 op 字段：'
              'set_metadata / insert_scene / insert_beat / insert_commands / update_args / '
              'replace_command / replace_raw / move / duplicate / remove / set_marker / '
              'import_script / insert_dialogues / attach_asset / replace_asset / rename_asset / rename。'
              'move、duplicate、remove、set_marker、rename 统一用 ref 指定目标；移动或复制可用 parent（幕或分镜父级）与 before/after/index 定位。'
              'rename 使用 ref（幕 s* 或分镜 b* 引用）与 title 重命名幕或分镜；update_args 仅用于指令引用 c*。'
              '同批次中 insert_beat 定义的 tempRef 可立即被后续 insert_commands 的 beatRef 引用。'
              'attach_asset 通过 assetRef 引用已导入/暂存素材键（或改用 base64 提供字节），name 缺少扩展名时会自动按真实格式补齐；不要使用 asset_import 导入 local_* 键。'
              'insert_commands 的 commands 推荐传 {tag, args} 结构化对象；字符串条目仅当能解析为已知可执行指令且无未知参数/空值时允许，否则直接报错拒绝；确需原样保存文本时必须显式传 {raw: "..."}。'
              'insert_commands 提供 after/before 指令锚点时可省略 beatRef。',
          required: const ['operations', 'baseRevision'],
          properties: {
            'baseRevision': {
              'type': 'integer',
              'description': '当前作品版本号（乐观锁，从 story_read 获取）',
            },
            'requestId': {'type': 'string', 'description': '幂等请求 ID'},
            'dryRun': {'type': 'boolean', 'description': '仅预演不落盘，默认 false'},
            'operations': {
              'type': 'array',
              'description': '结构化编辑操作列表',
              'items': {
                'type': 'object',
                'properties': {
                  'op': {
                    'type': 'string',
                    'enum': [
                      'set_metadata',
                      'insert_scene',
                      'insert_beat',
                      'insert_commands',
                      'update_args',
                      'replace_command',
                      'replace_raw',
                      'move',
                      'duplicate',
                      'remove',
                      'set_marker',
                      'import_script',
                      'insert_dialogues',
                      'attach_asset',
                      'replace_asset',
                      'rename_asset',
                      'rename',
                    ],
                  },
                  'ref': {
                    'type': 'string',
                    'description': '目标引用；move/duplicate/remove/set_marker/rename 必填，update_args/replace_command/replace_raw 可替代 commandRef',
                  },
                  'sceneRef': {'type': 'string'},
                  'beatRef': {'type': 'string'},
                  'commandRef': {'type': 'string'},
                  'parent': {
                    'type': 'string',
                    'description': 'move/duplicate 的父级引用（幕或分镜）',
                  },
                  'before': {'type': 'string', 'description': '插入/移动/复制到该引用之前'},
                  'after': {'type': 'string', 'description': '插入/移动/复制到该引用之后'},
                  'index': {
                    'type': 'integer',
                    'description': '插入/移动/复制的数字位置（从 0 开始）',
                  },
                  'tempRef': {'type': 'string'},
                  'tempRefs': {
                    'type': 'array',
                    'items': {'type': 'string'},
                  },
                  'refKey': {'type': 'string'},
                  'beatTempRef': {'type': 'string'},
                  'title': {
                    'type': 'string',
                    'description': '标题：用于 set_metadata（放在顶层字段，当前作品模型不支持 description）、insert_scene、insert_beat、rename',
                  },
                  'beatTitle': {
                    'type': 'string',
                    'description': '仅用于 insert_scene 指定初始分镜标题',
                  },
                  'name': {
                    'type': 'string',
                    'description': '指令名、素材名或 rename_asset 的新名称',
                  },
                  'tag': {'type': 'string'},
                  'commands': {
                    'type': 'array',
                    'description': 'insert_commands 指令列表；推荐传 {tag, args} 结构化对象；字符串条目仅当能解析为已知可执行指令且无未知参数/空值时允许，否则报错拒绝；确需原样保存文本时必须显式传 {raw: "..."}。',
                    'items': {
                      'anyOf': [
                        {'type': 'string'},
                        {
                          'type': 'object',
                          'properties': {
                            'tag': {'type': 'string'},
                            'name': {'type': 'string'},
                            'args': {'type': 'object'},
                            'raw': {'type': 'string'},
                          },
                          'additionalProperties': true,
                        },
                      ],
                    },
                  },
                  'args': {'type': 'object'},
                  'unset': {
                    'type': 'array',
                    'items': {'type': 'string'},
                  },
                  'raw': {'type': 'string'},
                  'marker': {
                    'type': 'object',
                    'properties': {
                      'color': {
                        'type': 'string',
                        'enum': ['amber', 'red', 'cyan', 'green', 'purple'],
                        'description': '仅支持这 5 个预设色名，不支持十六进制色值',
                      },
                      'note': {'type': 'string'},
                    },
                    'additionalProperties': true,
                  },
                  'color': {
                    'type': 'string',
                    'enum': ['amber', 'red', 'cyan', 'green', 'purple'],
                    'description': '仅支持这 5 个预设色名，不支持十六进制色值',
                  },
                  'note': {'type': 'string'},
                  'script': {'type': 'string'},
                  'splitMode': {
                    'type': 'string',
                    'enum': ['sentence', 'paragraph'],
                  },
                  'split': {
                    'type': 'string',
                    'enum': ['sentence', 'paragraph'],
                  },
                  'lines': {
                    'anyOf': [
                      {'type': 'string'},
                      {
                        'type': 'array',
                        'items': {
                          'anyOf': [
                            {'type': 'string'},
                            {
                              'type': 'object',
                              'properties': {
                                'speaker': {'type': 'string'},
                                'text': {'type': 'string'},
                              },
                              'required': ['text'],
                              'additionalProperties': true,
                            },
                          ],
                        },
                      },
                    ],
                  },
                  'text': {'type': 'string'},
                  'speaker': {'type': 'string'},
                  'mode': {
                    'type': 'string',
                    'enum': ['commands', 'beats'],
                  },
                  'key': {'type': 'string'},
                  'oldKey': {'type': 'string'},
                  'assetRef': {
                    'type': 'string',
                    'description': 'attach_asset 引用的已导入/暂存素材键（与 base64 二选一）；name 缺少扩展名时自动按真实格式补齐',
                  },
                  'newKey': {'type': 'string'},
                  'newAssetRef': {'type': 'string'},
                  'base64': {'type': 'string'},
                  'data': {'type': 'string'},
                  'type': {'type': 'string'},
                  'modifySource': {'type': 'boolean'},
                  'scopeRef': {'type': 'string'},
                },
                'required': ['op'],
                'additionalProperties': false,
                'allOf': _patchOperationRules(),
              },
            },
          },
        ),
      );
      if (settings.image.enabled &&
          settings.image.baseUrl.trim().isNotEmpty &&
          settings.image.modelId.trim().isNotEmpty) {
        specs.add(
          _spec(
            'image_propose',
            '创建本地生图提议并暂停等待用户二次确认，绝不自动发起生图请求',
            required: const ['targetBeatRef', 'prompt', 'usage'],
            properties: const {
              'targetBeatRef': {
                'type': 'string',
                'description': '目标分镜引用（如 b1），可从 story_read 获取；不可省略',
              },
              'prompt': {'type': 'string', 'description': '生图提示词'},
              'usage': {
                'type': 'string',
                'enum': ['background', 'character', 'cg', 'prop'],
                'description':
                    '素材用途：背景/立绘/CG/道具（兼容别名 portrait 会按 character 处理）',
              },
              'size': {'type': 'string', 'description': '尺寸，如 1024x1024'},
              'count': {
                'type': 'integer',
                'minimum': 1,
                'maximum': 4,
                'description': '生成张数，范围 1-4，默认 1',
              },
              'quality': {'type': 'string', 'description': '可选质量参数，由服务商定义'},
              'references': {
                'type': 'array',
                'description': '可选参考图列表。每项为受控引用字符串或 {ref, role} 对象，仅限已登记附件 ID、已导入素材键或官方素材键，禁止任意路径或 URL',
                'items': {
                  'anyOf': [
                    {'type': 'string'},
                    {
                      'type': 'object',
                      'properties': {
                        'ref': {'type': 'string'},
                        'role': {'type': 'string'},
                      },
                      'required': ['ref'],
                      'additionalProperties': true,
                    },
                  ],
                },
              },
            },
          ),
        );
      }
    }
    return specs;
  }

  AgentToolSpec _spec(
    String name,
    String description, {
    Map<String, Object?> properties = const {},
    List<String> required = const [],
  }) => AgentToolSpec(
    name: name,
    description: description,
    inputSchema: <String, Object?>{
      'type': 'object',
      if (properties.isNotEmpty) 'properties': properties,
      if (required.isNotEmpty) 'required': required,
      'additionalProperties': true,
    },
  );

  Future<String> _executeTool(
    AgentToolCall call,
    int generation,
    AiSettings settings,
  ) async {
    try {
      switch (call.name) {
        case 'source_read':
          return await _toolSourceRead(call.arguments);
        case 'story_read':
          return await _toolStoryRead(call.arguments);
        case 'command_catalog':
          final rawCommands = call.arguments['commands'];
          final commandNames = rawCommands is List
              ? [
                  for (final item in rawCommands)
                    if (item is String && item.trim().isNotEmpty) item.trim(),
                ]
              : null;
          final query = CommandCatalog.instance.query(
            keyword: _str(call.arguments['keyword']),
            category: _str(call.arguments['category']),
            commandName:
                _str(call.arguments['command']) ??
                _str(call.arguments['commandName']),
            commandNames: commandNames,
          );
          return jsonEncode(query.toJson());
        case 'asset_search':
          final result = await workspace.assetSearch(
            sessionId: _session?.id,
            keyword: _str(call.arguments['keyword']),
            type: _str(call.arguments['type']),
            category: _str(call.arguments['category']),
            includeMaterials: call.arguments['includeMaterials'] != false,
            limit: _int(call.arguments['limit']),
            cursor: _int(call.arguments['cursor']),
          );
          return jsonEncode({
            ...result.toJson(),
            'truncated': result.nextCursor != null,
            'nextCursor': result.nextCursor,
          });
        case 'asset_preview':
          return await _toolAssetPreview(call.arguments, generation, settings);
        case 'story_validate':
          final result = await workspace.storyValidate(sessionId: _session?.id);
          _lastValidate = result;
          _lastValidateRevision = workspace.revision;
          return jsonEncode(result.toJson());
        case 'story_preview':
          return await _toolStoryPreview(call.arguments, generation);
        case 'evidence_read':
          return _toolEvidenceRead(call.arguments);
        case 'lore_search':
          return await _toolLoreSearch(call.arguments, generation);
        case 'lore_read':
          return await _toolLoreRead(call.arguments, generation);
        case 'asset_import':
          return await _toolAssetImport(call.arguments, generation);
        case 'attachment_usage_propose':
          return await _toolAttachmentUsagePropose(call.arguments, generation);
        case 'story_patch':
          return await _toolStoryPatch(call.arguments, generation);
        case 'image_propose':
          return await _toolImagePropose(call.arguments, generation, settings);
        default:
          return _toolError('NOT_AUTHORIZED', '工具 ${call.name} 未授权。');
      }
    } on EditorToolError catch (error) {
      final index = error.failedOpIndex;
      final ops = call.arguments['operations'];
      final operation =
          index != null && ops is List && index >= 0 && index < ops.length
          ? ops[index]
          : null;
      final example =
          call.name == 'story_patch' &&
              error.code == EditorToolError.invalidOperation &&
              operation is Map
          ? _patchExample(operation['op'])
          : null;
      return jsonEncode({
        'ok': false,
        ...error.toJson(),
        'revision': workspace.revision,
        'exampleOperation': ?example,
      });
    } on LoreProviderException catch (error) {
      return _toolError(error.code, error.message);
    } on ImageGenException catch (error) {
      return _toolError(error.code, error.message);
    } catch (error) {
      return _toolError('TOOL_FAILED', '$error');
    }
  }

  static const int _loreResultBudget = 16000;

  Future<String> _toolLoreSearch(
    Map<String, Object?> args,
    int generation,
  ) async {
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
    if (query.isEmpty &&
        chapter == null &&
        groupType == null &&
        speaker == null &&
        personId == null) {
      return _toolError(
        'INVALID_OPERATION',
        'lore_search 至少需要 query、chapter、groupType、speaker 或 personId 之一。',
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
      lineTypes: lineTypes,
      sort: sort!,
      limit: limit,
      maxHitsPerStory: maxHitsPerStory,
    );
    final dedupeKey = _loreDedupeKey('lore_search', args);
    final duplicate = _duplicateLoreNotice('lore_search', dedupeKey);
    if (duplicate != null) return duplicate;
    return _executeLoreCall(generation, dedupeKey, (token) async {
      final result = await provider.search(request, cancelToken: token);
      return result.toJson();
    });
  }

  Future<String> _toolLoreRead(
    Map<String, Object?> args,
    int generation,
  ) async {
    final provider = loreProvider;
    if (provider == null) {
      return _toolError('NOT_AUTHORIZED', 'lore_read 未配置本地档案检索。');
    }
    final target = _str(args['target']);
    if (target != 'story' && target != 'character') {
      return _toolError('INVALID_OPERATION', 'target 必填，仅支持 story / character。');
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
      final duplicate = _duplicateLoreNotice('lore_read', dedupeKey);
      if (duplicate != null) return duplicate;
      return _executeLoreCall(generation, dedupeKey, (token) async {
        final result = await provider.readStory(request, cancelToken: token);
        return result.toJson();
      });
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
            _ => null,
          };
    if (section == null) {
      return _toolError(
        'INVALID_OPERATION',
        'section 仅支持 all / profile / appearances。',
      );
    }
    final cursor = math.max(0, _int(args['cursor']) ?? 0);
    final limit = math.min(50, math.max(1, _int(args['limit']) ?? 20));
    final request = LoreCharacterReadRequest(
      personId: personId,
      section: section,
      cursor: cursor,
      limit: limit,
    );
    final dedupeKey = _loreDedupeKey('lore_read', args);
    final duplicate = _duplicateLoreNotice('lore_read', dedupeKey);
    if (duplicate != null) return duplicate;
    return _executeLoreCall(generation, dedupeKey, (token) async {
      final result = await provider.readCharacter(request, cancelToken: token);
      return result.toJson();
    });
  }

  String _loreDedupeKey(String toolName, Map<String, Object?> args) =>
      '$toolName|${_canonicalLoreValue(args)}';

  String? _duplicateLoreNotice(String toolName, String key) {
    final count = _loreCallCountsInTurn[key] ?? 0;
    if (count < 1) return null;
    _loreCallCountsInTurn[key] = count + 1;
    return jsonEncode({
      'ok': true,
      'duplicate': true,
      'notice':
          '本轮已执行过完全相同的 $toolName 调用，请复用已有结果；如需更多内容请调整检索条件或分页参数。',
    });
  }

  String _canonicalLoreValue(Object? value) {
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

  Future<String> _executeLoreCall(
    int generation,
    String dedupeKey,
    Future<Map<String, Object?>> Function(LoreCancelToken token) invoke,
  ) async {
    final token = LoreCancelToken();
    void onCancel() => token.cancel();
    final parentToken = _cancelToken;
    parentToken?.addListener(onCancel);
    try {
      if (token.isCancelled || generation != _runGeneration) {
        return _toolError('CANCELLED', '运行已停止，已取消档案读取。');
      }
      final payload = await invoke(token);
      if (token.isCancelled || generation != _runGeneration) {
        return _toolError('CANCELLED', '运行已停止，已取消档案读取。');
      }
      final encoded = _encodeLoreBounded(payload);
      // 仅在调用成功返回后记入本轮去重计数，避免失败或取消后阻塞同参重试。
      _loreCallCountsInTurn[dedupeKey] =
          (_loreCallCountsInTurn[dedupeKey] ?? 0) + 1;
      return encoded;
    } finally {
      parentToken?.removeListener(onCancel);
    }
  }

  /// 把结果序列化为 JSON，超出预算时按列表尾部批量裁剪，始终保证 JSON 合法。
  String _encodeLoreBounded(Map<String, Object?> payload) {
    var encoded = jsonEncode(payload);
    if (encoded.length <= _loreResultBudget) return encoded;
    final decoded = jsonDecode(encoded) as Map;
    final mutable = <String, Object?>{
      for (final entry in decoded.entries) entry.key.toString(): entry.value,
    };
    mutable['truncated'] = true;
    final notices = <String>[
      for (final item in (mutable['notices'] as List?) ?? const [])
        '$item',
    ];
    const notice = '返回内容超出 16000 字符预算，已按条目安全裁剪；请收窄范围或使用分页参数继续读取。';
    if (!notices.contains(notice)) notices.add(notice);
    mutable['notices'] = notices;
    encoded = jsonEncode(mutable);
    while (encoded.length > _loreResultBudget) {
      if (!_trimLargestLoreList(mutable, encoded.length)) {
        return _toolError(
          'RESULT_TOO_LARGE',
          '结果过大且无法安全裁剪，请收窄检索条件或分页读取。',
        );
      }
      encoded = jsonEncode(mutable);
    }
    return encoded;
  }

  bool _trimLargestLoreList(Map<String, Object?> root, int currentLength) {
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

  Future<String> _toolSourceRead(Map<String, Object?> args) async {
    final ref = _str(args['attachmentRef']) ?? _str(args['ref']);
    if (ref == null || ref.trim().isEmpty) {
      return _toolError(
        'INVALID_OPERATION',
        'source_read 需要 attachmentRef 或 ref。',
      );
    }
    final attachment = _resolveAttachment(ref);
    if (attachment != null) {
      final isImage = attachment.mimeType.startsWith('image/');
      final text = attachment.mimeType.startsWith('text/')
          ? utf8.decode(attachment.bytes, allowMalformed: true)
          : null;
      return jsonEncode({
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
      });
    }
    final result = await workspace.sourceRead(
      sessionId: _session?.id,
      attachmentRef: ref,
    );
    return jsonEncode({
      'ref': result.ref,
      'name': result.name,
      'mediaType': result.mediaType,
      'purpose': result.purpose,
      'sizeBytes': result.sizeBytes,
      'text': result.text,
      'note': result.note,
    });
  }

  Future<String> _toolStoryRead(Map<String, Object?> args) async {
    final result = await workspace.storyRead(
      sessionId: _session?.id,
      view: _str(args['view']) ?? 'outline',
      ref: _str(args['ref']),
      scope: _session?.scope,
      cursor: _int(args['cursor']),
      limit: _int(args['limit']),
      compareRevision: _int(args['compareRevision']),
    );
    return jsonEncode({
      'view': result.view,
      'revision': result.revision,
      'items': result.items,
      if (result.source != null) 'source': result.source,
      'nextCursor': result.nextCursor,
      'truncated': result.nextCursor != null,
      if (result.lineMap.isNotEmpty) 'lineMap': result.lineMap,
      'note': result.note,
    });
  }

  static bool _isImageAssetKind(Object? kind) {
    final normalized = kind is String ? kind.trim().toLowerCase() : '';
    return normalized == 'image' ||
        normalized == 'background' ||
        normalized == 'cg' ||
        normalized == 'character';
  }

  Future<_AssetPreviewQueueResult> _queueAssetPreviewThumbnails(
    List<({String key, String label})> candidates,
    int generation,
  ) async {
    if (candidates.isEmpty || !_isActive(generation)) {
      return _AssetPreviewQueueResult.empty;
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
    if (unique.isEmpty) return _AssetPreviewQueueResult.empty;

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
            rawBytes = await assetThumbnailLoader!(candidate.key)
                .timeout(remaining);
          }
          if (rawBytes == null || rawBytes.isEmpty) return null;
          final jpeg = await compute(_encodeAssetThumbnailJpeg, rawBytes);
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
    if (!_isActive(generation)) return _AssetPreviewQueueResult.empty;
    final thumbs = <_LoadedAssetPreviewThumb>[for (final item in loaded) ?item];
    if (thumbs.isEmpty) return _AssetPreviewQueueResult.empty;

    AgentImageAttachment image;
    String gridMode;
    if (thumbs.length == 1) {
      final single = thumbs.single;
      gridMode = 'single';
      image = AgentImageAttachment(
        bytes: single.bytes,
        mimeType: 'image/jpeg',
        label: single.key,
      );
    } else {
      final sheetBytes = await compute(_buildAssetContactSheetJpeg, [
        for (final thumb in thumbs) thumb.bytes,
      ]);
      if (!_isActive(generation)) return _AssetPreviewQueueResult.empty;
      if (sheetBytes == null || sheetBytes.isEmpty) {
        return _AssetPreviewQueueResult.empty;
      }
      gridMode = 'contact_sheet';
      image = AgentImageAttachment(
        bytes: sheetBytes,
        mimeType: 'image/jpeg',
        label: 'contact_sheet',
      );
    }
    final grid = <_AssetPreviewVisualEntry>[
      for (final (index, thumb) in thumbs.indexed)
        _AssetPreviewVisualEntry(
          gridIndex: index + 1,
          key: thumb.key,
          label: thumb.label,
        ),
    ];
    _pendingAssetPreviewVisuals.add(
      _PendingAssetPreviewVisual(
        image: image,
        gridMode: gridMode,
        entries: grid,
      ),
    );
    for (final thumb in thumbs) {
      _previewedAssetKeysInTurn.add(thumb.key.toLowerCase());
    }
    return _AssetPreviewQueueResult(
      queued: thumbs.length,
      gridMode: gridMode,
      grid: grid,
    );
  }

  Future<String> _toolAssetPreview(
    Map<String, Object?> args,
    int generation,
    AiSettings settings,
  ) async {
    final includeMaterials = args['includeMaterials'] != false;
    final force = args['force'] == true;
    final canVisual = _canSendImages(settings);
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
          sessionId: _session?.id,
          assetKey: key,
          includeMaterials: includeMaterials,
        );
        final item = <String, Object?>{'requestedKey': key, ...preview};
        items.add(item);
        if (!canVisual ||
            !preview.containsKey('key') ||
            !_isImageAssetKind(preview['kind'])) {
          continue;
        }
        final normalizedKey = key.toLowerCase();
        if (!force && _previewedAssetKeysInTurn.contains(normalizedKey)) {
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
      final queue = canVisual && imageCandidates.isNotEmpty
          ? await _queueAssetPreviewThumbnails([
              for (final candidate in imageCandidates)
                (key: candidate.key, label: candidate.label),
            ], generation)
          : _AssetPreviewQueueResult.empty;
      if (queue.grid.isNotEmpty) {
        final gridIndexByKey = {
          for (final entry in queue.grid)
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
          canVisual && imageCandidates.isEmpty && alreadyPreviewedCount > 0;
      final notes = <String>[
        if (truncated) '每次最多预览 9 个素材键，超出部分已忽略。',
        if (allImageKeysAlreadyPreviewed)
          '本轮已预览过这些素材，无需重复拉图；确需重看可传 force=true。',
      ];
      return jsonEncode({
        'ok': true,
        'items': items,
        'visualThumbnailsQueued': queue.queued,
        if (queue.queued > 0) 'gridMode': queue.gridMode,
        if (queue.queued > 0)
          'visualGrid': [for (final entry in queue.grid) entry.toJson()],
        if (allImageKeysAlreadyPreviewed) 'alreadyPreviewedInTurn': true,
        if (notes.isNotEmpty) 'note': notes.join(' '),
      });
    }

    final key = _str(args['assetKey']) ?? _str(args['ref']);
    final keyword = _str(args['keyword']);
    final result = await workspace.assetPreview(
      sessionId: _session?.id,
      assetKey: key,
      keyword: keyword,
      includeMaterials: includeMaterials,
    );
    var queued = 0;
    var gridMode = '';
    var grid = const <_AssetPreviewVisualEntry>[];
    var alreadyPreviewed = false;
    if (canVisual) {
      final candidates = <({String key, String label})>[];
      if (result.containsKey('key') && _isImageAssetKind(result['kind'])) {
        final resolvedKey = key ?? '${result['key']}';
        if (!force &&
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
        final queue = await _queueAssetPreviewThumbnails(
          candidates,
          generation,
        );
        queued = queue.queued;
        gridMode = queue.gridMode;
        grid = queue.grid;
      }
    }
    if (queued > 0) {
      return jsonEncode({
        ...result,
        'visualThumbnailsQueued': queued,
        'gridMode': gridMode,
        'visualGrid': [for (final entry in grid) entry.toJson()],
      });
    }
    if (alreadyPreviewed) {
      final existingNote = _str(result['note']);
      const hint = '本轮已预览过该素材，无需重复拉图；确需重看可传 force=true。';
      return jsonEncode({
        ...result,
        'visualThumbnailsQueued': 0,
        'alreadyPreviewedInTurn': true,
        'note': existingNote == null ? hint : '$existingNote $hint',
      });
    }
    return jsonEncode({...result, 'visualThumbnailsQueued': 0});
  }

  Future<String> _toolStoryPreview(
    Map<String, Object?> args,
    int generation,
  ) async {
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
    final cached = _currentPreviewForRoute(_routeKey(route));
    final report = await _runPreview(
      generation: generation,
      route: route.isEmpty ? null : route,
    );
    if (report == null) {
      return _toolError('PREVIEW_FAILED', _lastPreviewError ?? '试播失败');
    }
    final reused = identical(cached, report);
    if (!reused) _pendingPreviewFeedback = report;
    return jsonEncode({
      'ok': true,
      'preview': _previewSummary(report),
      if (reused) 'note': '已复用当前版本和路线的试播证据。可调用 evidence_read 核对细节。',
    });
  }

  String _toolEvidenceRead(Map<String, Object?> args) {
    final reportId = _str(args['reportId']) ?? _lastReport?.reportId;
    if (reportId == null || reportId.isEmpty) {
      return _toolError('INVALID_OPERATION', '缺少 reportId。');
    }
    final slice = previewService.evidenceRead(
      reportId,
      fromMs: _num(args['fromMs']),
      toMs: _num(args['toMs']),
      frameId: _str(args['frameId']),
      commandIndex: _int(args['commandIndex']),
      commandRef: _str(args['commandRef']),
      beatRef: _str(args['beatRef']),
      includePng: false,
    );
    return jsonEncode(slice.toJson());
  }

  Future<String> _toolAssetImport(
    Map<String, Object?> args,
    int generation,
  ) async {
    if (!_isWriteLeaseValid()) {
      return _toolError('NOT_AUTHORIZED', '当前会话无写入许可、已停止或写租约已被接管。');
    }
    if (_str(args['directoryPath']) != null) {
      return _toolError('NOT_AUTHORIZED', '内置 Agent 不允许导入任意磁盘路径。');
    }
    final ref = _str(args['attachmentRef']) ?? _str(args['ref']);
    if (ref == null || ref.trim().isEmpty) {
      return _toolError('INVALID_OPERATION', 'asset_import 需要 attachmentRef。');
    }
    final attachment = _resolveAttachment(ref);
    if (attachment == null) {
      return _toolError('NOT_AUTHORIZED', '附件未在本轮登记，禁止导入素材库。');
    }
    if (!attachment.usages.contains(UserAttachmentUsage.projectAsset)) {
      // 用途隔离：仅理解或仅参考的附件绝不能经 asset_import 写入作品素材库。
      return _toolError(
        'NOT_AUTHORIZED',
        '附件 ${attachment.id} 仅用于理解/参考，未标注为作品素材，禁止写入素材库。',
      );
    }
    final session = _session!;
    final result = await workspace.assetImport(
      sessionId: session.id,
      leaseToken: session.leaseToken!,
      bytes: attachment.bytes,
      name: attachment.name,
    );
    if (!_isActive(generation)) {
      return _toolError('SESSION_REVOKED', '运行已终止，导入结果未生效。');
    }
    return jsonEncode({
      'ok': true,
      'assetKey': result.assetKey,
      'name': result.name,
      'sizeBytes': result.sizeBytes,
      'reused': result.reused,
    });
  }

  Future<String> _toolAttachmentUsagePropose(
    Map<String, Object?> args,
    int generation,
  ) async {
    if (!_isActive(generation) || !_isWriteLeaseValid()) {
      return _toolError('NOT_AUTHORIZED', '当前会话无写入许可或写租约已失效。');
    }
    final ref = _str(args['attachmentRef']) ?? _str(args['ref']);
    if (ref == null) {
      return _toolError(
        'INVALID_OPERATION',
        'attachment_usage_propose 需要 attachmentRef。',
      );
    }
    final attachment = _attachmentsById[ref];
    if (attachment == null) {
      return _toolError('NOT_AUTHORIZED', '附件未在本轮登记，无法请求升级用途。');
    }
    if (attachment.usages.contains(UserAttachmentUsage.projectAsset)) {
      return _toolError(
        'INVALID_OPERATION',
        '附件 ${attachment.id} 已具备作品素材用途，可直接调用 asset_import。',
      );
    }
    final proposal = AttachmentUsageProposal(
      proposalId:
          'attach-${attachment.id}-${DateTime.now().microsecondsSinceEpoch}',
      attachmentId: attachment.id,
      fileName: attachment.name,
      mimeType: attachment.mimeType,
      proposedUsages: {...attachment.usages, UserAttachmentUsage.projectAsset},
      targetBeatRef: _str(args['targetBeatRef']) ?? attachment.targetBeatHint,
      assetCategory: _str(args['assetCategory']) ?? attachment.assetCategory,
      reason: _str(args['reason']) ?? '',
      thumbnailBytes: attachment.mimeType.startsWith('image/')
          ? Uint8List.fromList(attachment.bytes)
          : null,
    );
    _pendingAttachmentUsageProposal = proposal;
    return jsonEncode({
      'ok': true,
      'proposalId': proposal.proposalId,
      'status': 'awaiting_user_confirmation',
      'note': '已创建附件用途升级提议，等待用户确认；确认前不会导入作品素材库。',
    });
  }

  Future<String> _toolStoryPatch(
    Map<String, Object?> args,
    int generation,
  ) async {
    // 写前再次核对代际、写入许可与有效租约；即使版本号未变，被接管也拒绝。
    if (!_isActive(generation) || !_isWriteLeaseValid()) {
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
      // 不回退当前版本号：漏传时拿最新版本提交旧计划会绕过冲突检测，静默覆盖用户手改。
      return _toolError(
        'INVALID_OPERATION',
        'story_patch 必须携带 baseRevision（从 story_read 获取的当前作品版本号）。',
      );
    }
    final requestId = _str(args['requestId']);

    // 先把编辑器未失焦的手改提交到工作区，再按已记录的 baseRevision 落盘，
    // 这样提交导致版本号递增时会返回 REVISION_CONFLICT 而不是静默覆盖用户输入。
    if (!dryRun) {
      await onBeforePatchApply?.call();
      if (!_isActive(generation) || !_isWriteLeaseValid()) {
        return _toolError('NOT_AUTHORIZED', '当前会话无写入许可、已停止或写租约已被接管，拒绝写入。');
      }
    }

    if (!dryRun &&
        _activeIssueCodes.isNotEmpty &&
        _activeIssueCodes.any(
          (code) =>
              (_issueRevisionCounts[code] ?? 0) >= budget.maxRevisionsPerIssue,
        )) {
      _earlyStopped = true;
      return _toolError(
        'REVISION_LIMIT',
        '同一问题码的修订次数已达到上限 ${budget.maxRevisionsPerIssue}，停止重复修复并交付当前版本。',
      );
    }

    if (!dryRun && !_firstWriteSnapshotDone) {
      await onBeforeFirstWriteInSession?.call();
      if (!_isActive(generation) || !_isWriteLeaseValid()) {
        return _toolError('NOT_AUTHORIZED', '当前会话无写入许可、已停止或写租约已被接管，拒绝写入。');
      }
      _firstWriteSnapshotDone = true;
    }
    final session = _session!;
    final outcome = await workspace.applyPatch(
      sessionId: session.id,
      leaseToken: session.leaseToken!,
      baseRevision: baseRevision,
      operations: operations,
      requestId: requestId,
      dryRun: dryRun,
    );
    if (!_isActive(generation)) {
      return _toolError('SESSION_REVOKED', '运行已终止，迟到写入结果被丢弃。');
    }

    Map<String, Object?>? validationJson;
    Map<String, Object?>? previewJson;
    if (outcome.applied && !outcome.dryRun) {
      _wroteThisRun = true;
      _turnPatchCount++;
      _turnAffectedBeatRefs.addAll(outcome.affectedRefs);
      _turnAffectedBeatRefs.addAll(outcome.affectedScenes);
      final patchedRefs = <String>{
        ...outcome.affectedRefs,
        ...outcome.affectedScenes,
      };
      final changedCount = outcome.changes.isNotEmpty
          ? outcome.changes.length
          : operations.length;
      final refSuffix = patchedRefs.isEmpty
          ? ''
          : '（${patchedRefs.take(4).join('、')}）';
      onPatchCommitted?.call(
        outcome,
        _currentTurnId ?? '',
        '修改 $changedCount 处指令$refSuffix',
      );
      for (final ref in outcome.affectedRefs) {
        if (!session.scope.allows(workspace.refs, ref)) {
          _scopeViolations.add(ref);
        }
      }
      for (final code in _activeIssueCodes) {
        _issueRevisionCounts[code] = (_issueRevisionCounts[code] ?? 0) + 1;
      }
      for (final report in _previewByRoute.values) {
        previewService.markReportStale(report.reportId);
      }
      _previewByRoute.clear();

      // 写后自动校验与试播：先把旧报告标记过期，再跑新一轮证据。
      final validation = await workspace.storyValidate(sessionId: session.id);
      if (!_isActive(generation)) {
        return _toolError('SESSION_REVOKED', '运行已终止，迟到验证结果被丢弃。');
      }
      _lastValidate = validation;
      _lastValidateRevision = workspace.revision;
      validationJson = {
        'ok': validation.ok,
        'revision': validation.revision,
        'issues': validation.issues,
        'missingAssets': validation.missingAssets,
      };
      final report = await _runPreview(generation: generation);
      if (report != null) {
        _pendingPreviewFeedback = report;
        previewJson = _previewSummary(report);
      } else {
        previewJson = {'error': _lastPreviewError ?? '试播未完成', 'stale': true};
      }
    }

    return jsonEncode({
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
    });
  }

  Future<String> _toolImagePropose(
    Map<String, Object?> args,
    int generation,
    AiSettings settings,
  ) async {
    if (!_isActive(generation) || !_isWriteLeaseValid()) {
      return _toolError('NOT_AUTHORIZED', '当前会话无写入许可或写租约已失效。');
    }
    if (!settings.image.enabled ||
        settings.image.baseUrl.trim().isEmpty ||
        settings.image.modelId.trim().isEmpty) {
      return _toolError('NOT_AUTHORIZED', '生图服务未配置或未启用。');
    }
    final targetBeatRef = _str(args['targetBeatRef']);
    if (targetBeatRef == null) {
      return _toolError('INVALID_OPERATION', 'image_propose 需要 targetBeatRef。');
    }
    if (workspace.refs.beatLocation(targetBeatRef) == null) {
      final available = <String>[
        for (final sceneRef in workspace.refs.sceneRefs)
          ...workspace.refs.beatRefsOf(sceneRef),
      ];
      return _toolError(
        'INVALID_OPERATION',
        'targetBeatRef $targetBeatRef 不是有效分镜引用。'
            '可用分镜引用：${available.isEmpty ? '无' : available.join('、')}',
      );
    }
    final prompt = _str(args['prompt']) ?? '';
    if (prompt.trim().isEmpty) {
      return _toolError('INVALID_OPERATION', 'image_propose 需要 prompt。');
    }
    final usageRaw = (_str(args['usage']) ?? 'background').toLowerCase();
    final usage = switch (usageRaw) {
      'cg' => ImageUsageKind.cg,
      'character' || 'portrait' => ImageUsageKind.character,
      'prop' => ImageUsageKind.prop,
      _ => ImageUsageKind.background,
    };
    final references = <ImageReferenceInput>[];
    final rawRefs = args['references'] ?? args['referenceAttachmentIds'];
    if (rawRefs is List) {
      for (final raw in rawRefs) {
        final ref = raw is Map
            ? _str(raw['ref']) ?? _str(raw['refId'])
            : raw?.toString();
        if (ref == null || ref.trim().isEmpty) {
          return _toolError('INVALID_OPERATION', '参考图缺少受控引用。');
        }
        final resolved = _resolveImageReference(ref.trim(), raw);
        if (resolved == null) {
          return _toolError(
            'NOT_AUTHORIZED',
            '参考图 $ref 不是已登记附件、已导入素材或受控官方素材键，拒绝任意路径或 URL。',
          );
        }
        references.add(resolved);
      }
    }

    final rawCount = args['count'];
    if (rawCount != null &&
        (rawCount is! int || rawCount < 1 || rawCount > 4)) {
      return _toolError(
        'INVALID_OPERATION',
        'image_propose 的 count 必须是 1 到 4 之间的整数。',
      );
    }
    final count = rawCount is int ? rawCount : 1;
    try {
      final proposal = await imageGenService.createProposal(
        sessionId: _session!.id,
        projectRevision: workspace.revision,
        configVersion: settings.configVersion,
        targetBeatRef: targetBeatRef,
        usage: usage,
        prompt: prompt,
        size: _str(args['size']) ?? '1024x1024',
        count: count,
        quality: _str(args['quality']),
        references: references,
        imageConfig: settings.image,
      );
      final queued = _pendingProposal != null;
      if (queued) {
        _queuedImageProposals.add(proposal);
      } else {
        _pendingProposal = proposal;
        _activeImageProposal = proposal;
      }
      try {
        await workspace.addPendingCandidate(
          PendingCandidate(
            id: proposal.proposalId,
            kind: 'image_proposal',
            summary: '待用户确认的生图提议：$prompt',
            payload: {
              'proposalId': proposal.proposalId,
              'confirmationFingerprint': proposal.confirmationFingerprint,
              'targetBeatRef': targetBeatRef,
              'usage': usage.name,
            },
            createdAt: DateTime.now(),
          ),
        );
      } catch (_) {
        // 候选记录持久化失败不阻断提议展示；提议本身仍未发送任何网络请求。
      }
      if (queued) {
        return jsonEncode({
          'ok': true,
          'proposalId': proposal.proposalId,
          'confirmationFingerprint': proposal.confirmationFingerprint,
          'status': 'queued_for_user_confirmation',
          'queuePosition': _queuedImageProposals.length,
          'note': '已创建本地提议并排队，未发起任何生图请求；等待用户逐个确认。',
        });
      }
      return jsonEncode({
        'ok': true,
        'proposalId': proposal.proposalId,
        'confirmationFingerprint': proposal.confirmationFingerprint,
        'status': 'awaiting_user_confirmation',
        'note': '已创建本地提议，未发起任何生图请求；等待用户二次确认。',
      });
    } on ImageGenException catch (error) {
      return _toolError(error.code, error.message);
    }
  }

  ImageReferenceInput? _resolveImageReference(String ref, Object? raw) {
    // 任意路径、URL 或协议前缀一律拒绝，只接受受控标识。
    if (ref.contains('://') ||
        ref.startsWith('/') ||
        ref.startsWith(r'\') ||
        ref.startsWith('file:') ||
        ref.contains('..') ||
        ref.contains('\\')) {
      return null;
    }
    final role = raw is Map ? (_str(raw['role']) ?? 'reference') : 'reference';
    final attachment = _resolveAttachment(ref);
    if (attachment != null) {
      if (!attachment.usages.contains(UserAttachmentUsage.imageReference)) {
        return null;
      }
      final mime = detectImageMimeType(attachment.bytes);
      if (mime == null) return null;
      return ImageReferenceInput(
        sourceType: ImageReferenceSource.userAttachment,
        refId: attachment.id,
        label: attachment.name,
        role: role,
        mimeType: mime,
        bytes: attachment.bytes,
      );
    }
    final asset = workspace.project.assets[ref];
    if (asset != null) {
      final mime = detectImageMimeType(asset.bytes);
      if (mime == null) return null;
      return ImageReferenceInput(
        sourceType: ImageReferenceSource.importedAsset,
        refId: ref,
        label: asset.name,
        role: role,
        width: asset.width,
        height: asset.height,
        mimeType: mime,
        bytes: asset.bytes,
      );
    }
    // 仅允许不含路径/协议特征的官方素材键，由生图服务解析器校验存在性。
    if (RegExp(r'^[A-Za-z0-9_.:-]+$').hasMatch(ref)) {
      return ImageReferenceInput(
        sourceType: ImageReferenceSource.officialAsset,
        refId: ref,
        label: ref,
        role: role,
      );
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // 试播、视觉反馈与终检
  // ---------------------------------------------------------------------------

  bool _canSendImages(AiSettings settings) =>
      settings.chat.effectiveSupportsVision;

  Future<PreviewReport?> _runPreview({
    required int generation,
    Map<String, String>? route,
  }) async {
    if (!_isActive(generation)) return null;
    final routeKey = _routeKey(route);
    final cached = _currentPreviewForRoute(routeKey);
    if (cached != null) {
      _setActiveReport(cached);
      return cached;
    }
    _activePreviewToken?.cancel();
    final token = PreviewCancellationToken();
    _activePreviewToken = token;
    try {
      final request = _buildPreviewRequest(route: route);
      final report = await previewService.run(request, cancelToken: token);
      if (!_isActive(generation)) return null;
      _previewByRoute[routeKey] = report;
      _setActiveReport(report);
      _recordPreviewOutcome(report);
      return report;
    } catch (error) {
      if (!_isActive(generation)) return null;
      _lastPreviewError = '试播失败：$error';
      return null;
    } finally {
      if (identical(_activePreviewToken, token)) {
        _activePreviewToken = null;
      }
    }
  }

  PreviewReport? _currentPreviewForRoute(String routeKey) {
    final report = _previewByRoute[routeKey];
    return report != null &&
            !report.stale &&
            report.revision == workspace.revision
        ? report
        : null;
  }

  String _routeKey(Map<String, String>? route) {
    final entries = (route?.entries.toList() ?? <MapEntry<String, String>>[])
      ..sort((a, b) => a.key.compareTo(b.key));
    return jsonEncode(Map<String, String>.fromEntries(entries));
  }

  void _setActiveReport(PreviewReport report) {
    if (identical(_lastReport, report)) return;
    _lastReport = report;
    _sentFrameIds.clear();
    _citedFrameIds.clear();
    for (final message in _messages.reversed) {
      if (message.displayKind != AgentMessageDisplayKind.previewFeedback ||
          message.turnId != _currentTurnId ||
          !message.text.startsWith('自动试播结果（reportId=${report.reportId}，')) {
        continue;
      }
      _sentFrameIds.addAll(
        message.images.map((image) => image.frameId).whereType<String>(),
      );
      _citedFrameIds.addAll(
        report.reviewedFrameIds.intersection(_sentFrameIds),
      );
      break;
    }
  }

  PreviewRequest _buildPreviewRequest({Map<String, String>? route}) {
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

  bool _isTexturelessFramesOnly(PreviewReport report) =>
      report.verdict == PreviewVerdict.partial &&
      report.status == PreviewStatus.completed &&
      report.blockingIssues.isEmpty &&
      report.conditions.every((condition) => condition.passed) &&
      !report.framesRenderedWithAssets &&
      !report.partialVerification &&
      report.issues.any(
        (issue) => issue.code == PreviewIssueCodes.framesPendingReview,
      );

  void _recordPreviewOutcome(PreviewReport report) {
    final hasBlockingIssues = report.blockingIssues.isNotEmpty;
    final failedConditions = report.conditions
        .where((condition) => !condition.passed)
        .map((condition) => '${condition.kind}:${condition.commandRef ?? ''}')
        .join(',');
    final signature =
        '${report.status.name}|${report.verdict.name}|'
        '${report.blockingIssues.map((issue) => '${issue.code}:${issue.commandRef ?? ''}:${issue.beatRef ?? ''}').join(',')}'
        '|$failedConditions';
    if (!hasBlockingIssues) {
      _unchangedVerdicts = 0;
    } else if (_previewRunCount > 0 && signature == _lastPreviewSignature) {
      _unchangedVerdicts++;
    } else {
      _unchangedVerdicts = 1;
    }
    _lastPreviewSignature = signature;
    _previewRunCount++;
    _activeIssueCodes = {for (final issue in report.blockingIssues) issue.code};
    if (hasBlockingIssues &&
        report.verdict != PreviewVerdict.passed &&
        _unchangedVerdicts >= budget.maxUnchangedVerdicts) {
      _earlyStopped = true;
    }
  }

  /// 静态校验未通过时生成醒目警告，避免被 preview.verdict=passed 掩盖。
  String? _staticValidationWarning() {
    final validation = _lastValidate;
    if (validation == null ||
        _lastValidateRevision != workspace.revision ||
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

  Map<String, Object?> _previewSummary(PreviewReport report) {
    final validationWarning = _staticValidationWarning();
    final (beats, omittedBeats) = _selectedBeatSummaries(report);
    final issues = _visiblePreviewIssues(report);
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

  List<PreviewIssue> _visiblePreviewIssues(PreviewReport report) {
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

  (List<PreviewBeatSummary>, int) _selectedBeatSummaries(PreviewReport report) {
    final beats = report.beatSummaries;
    if (beats.length <= 8) return (beats, 0);
    final selected = <int>{0, beats.length - 1};
    final edited = <String>{};
    for (final ref in _turnAffectedBeatRefs) {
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

  Future<void> _deliverPreviewFeedback(
    PreviewReport report,
    AiSettings settings,
    int generation,
  ) async {
    final canVisual = _canSendImages(settings);
    final frames = report.frames
        .where((frame) => frame.pngBytes != null && !frame.imageOmitted)
        .toList(growable: false);
    final images = <AgentImageAttachment>[];
    final sentThisRound = <String>{};
    final buffer = StringBuffer(
      '自动试播结果（reportId=${report.reportId}，revision=${report.revision}，'
      '判定=${report.verdict.name}，状态=${report.status.name}）：',
    );
    final validationWarning = _staticValidationWarning();
    if (validationWarning != null) {
      buffer
        ..writeln()
        ..writeln(validationWarning);
    }
    if (report.blockingIssues.isEmpty) {
      buffer.writeln('未发现阻断问题。');
    }
    if (report.issues.any((issue) => !issue.isBlocking)) {
      buffer.writeln('演出提示可结合创作意图判断。有意安排可保留，验证缺口需说明。');
    }
    final issues = _visiblePreviewIssues(report);
    for (final issue in issues) {
      buffer.writeln(
        '- [${issue.severity.name}] ${issue.code} ${issue.message}'
        '${issue.commandRef != null ? ' @${issue.commandRef}' : ''}'
        '${issue.occurrences > 1 ? ' 至 ${issue.lastCommandRef}，共 ${issue.occurrences} 次' : ''}',
      );
    }
    if (issues.length < report.issues.length) {
      buffer.writeln('另有 ${report.issues.length - issues.length} 条提示未展开。');
    }
    final (beats, omittedBeats) = _selectedBeatSummaries(report);
    if (beats.isNotEmpty) {
      buffer.writeln(
        '本路线分镜摘要 ${jsonEncode(beats.map((beat) => beat.toJson()).toList())}',
      );
      if (omittedBeats > 0) {
        buffer.writeln(
          '另有 $omittedBeats 段未展开，可用 evidence_read(beatRef=...) 查询。',
        );
      }
    }
    if (report.coveredDecisions.isNotEmpty) {
      final route = report.coveredDecisions
          .take(12)
          .map(
            (decision) =>
                '${decision.commandRef}=${decision.chosenValue ?? '未选择'}',
          );
      buffer.writeln('实际路线 ${route.join('、')}。');
    }
    if (report.musicAtEnd.isNotEmpty) {
      buffer.writeln('试播终点音轨事件 ${jsonEncode(report.musicAtEnd)}。听感未验证。');
    }
    if (report.uncoveredDecisions.isNotEmpty) {
      final list = report.uncoveredDecisions
          .take(6)
          .map(
            (decision) =>
                '${decision.commandRef}@${decision.beatRef}'
                '[${decision.uncoveredValues.join('/')}]'
                '${decision.reached ? '' : '(未到达)'}',
          )
          .join('；');
      final suffix = report.uncoveredDecisions.length > 6
          ? ' 等 ${report.uncoveredDecisions.length} 项'
          : '';
      buffer.writeln(
        '未覆盖分支：$list$suffix。可用 story_preview(route={"<commandRef>":"<value>"}) 补跑指定分支。',
      );
    }
    final failed = report.conditions.where((condition) => !condition.passed);
    for (final condition in failed) {
      buffer.writeln('- 检查未通过 ${condition.kind}: ${condition.detail}');
    }
    if (report.uncheckedConditions.isNotEmpty) {
      buffer.writeln('本次未执行的检查 ${report.uncheckedConditions.keys.join('、')}。');
    }
    final trace = report.trace;
    if (trace.isNotEmpty) {
      String fmt(PreviewCommandTrace entry) {
        final end = entry.endMs == null ? '' : '-${entry.endMs!.round()}ms';
        return '${entry.commandRef}(${entry.tag}@${entry.startMs.round()}$end)';
      }

      if (trace.length <= 12) {
        buffer.writeln('时间线摘要：${trace.map(fmt).join(', ')}');
      } else {
        const headCount = 7;
        const tailCount = 5;
        final headText = trace.take(headCount).map(fmt).join(', ');
        final tailText = trace
            .skip(trace.length - tailCount)
            .map(fmt)
            .join(', ');
        final omittedStart = trace[headCount];
        final omittedEnd = trace[trace.length - tailCount - 1];
        final omittedCount = trace.length - headCount - tailCount;
        final fromMs = omittedStart.startMs.round();
        final toMs = (omittedEnd.endMs ?? omittedEnd.startMs).round();
        buffer.writeln(
          '时间线摘要（共 ${trace.length} 条，保留首 $headCount 与末 $tailCount 条）：'
          '$headText, ...[已省略中间 $omittedCount 条：'
          '${omittedStart.commandRef}..${omittedEnd.commandRef} @$fromMs-${toMs}ms，'
          '如需核对请调用 evidence_read(reportId=${report.reportId}, fromMs=$fromMs, toMs=$toMs) 或传入 commandRef]..., '
          '$tailText',
        );
      }
    }
    buffer.writeln(
      '自动扫过耗时 ${report.totalDurationMs.round()}ms'
      '（其中固定停留 ${report.fixedDelayMs.round()}ms）；'
      '全作品预计阅读时长约 ${report.estimatedReadingSeconds.round()}s，未验证成片时长。',
    );
    final selected = frames.length <= 3
        ? frames
        : [...frames.take(2), frames.last];
    for (final frame in selected) {
      buffer.writeln(
        '帧 ${frame.frameId} 时间码 ${frame.timecode} '
        '分镜 ${frame.beatRef} 指令 ${frame.commandRef ?? '-'} '
        '标签 ${frame.label.isEmpty ? '-' : frame.label}',
      );
      if (canVisual) {
        final png = frame.pngBytes!;
        final jpeg =
            png.length >= 8 &&
                png[0] == 0x89 &&
                png[1] == 0x50 &&
                png[2] == 0x4e &&
                png[3] == 0x47
            ? await compute(_encodePreviewJpeg, png)
            : null;
        if (!_isActive(generation)) return;
        images.add(
          AgentImageAttachment(
            bytes: jpeg ?? png,
            mimeType: jpeg == null ? 'image/png' : 'image/jpeg',
            label: '${frame.frameId}@${frame.timecode}',
            frameId: frame.frameId,
          ),
        );
        sentThisRound.add(frame.frameId);
      }
    }
    if (canVisual) {
      if (sentThisRound.isNotEmpty) {
        _sentFrameIds.addAll(sentThisRound);
        buffer.writeln('已回传上述试播帧，请在回复中引用帧号（如 ${sentThisRound.first}）。');
      } else if (!report.framesRenderedWithAssets) {
        buffer.writeln('离屏试播未加载可见纹理，已跳过截图渲染（并非黑图故障），画面待人工复核。');
      } else {
        buffer.writeln('本次试播未产出可外发帧，画面待人工复核。');
      }
    } else {
      buffer.writeln('当前模型不支持图片输入：未发送任何图片字节，画面待人工复核。');
    }
    final message = AgentChatMessage.user(
      buffer.toString().trim(),
      images: images,
      displayKind: AgentMessageDisplayKind.previewFeedback,
      turnId: _currentTurnId,
    );
    _messages.add(message);
    await _persistMessage(message);
    notifyListeners();
  }

  void _recordCitations(String text) {
    if (text.isEmpty || _sentFrameIds.isEmpty) return;
    final matches = RegExp(
      r'(?:frame[_-]?|f)(\d+)',
      caseSensitive: false,
    ).allMatches(text);
    final newlyCited = <String>{};
    for (final match in matches) {
      final digits = match.group(1)!;
      final normalized = int.tryParse(digits)?.toString() ?? digits;
      for (final frameId in _sentFrameIds) {
        final frameDigits = RegExp(r'(\d+)$').firstMatch(frameId)?.group(1);
        final frameNormalized = frameDigits == null
            ? frameId.toLowerCase()
            : (int.tryParse(frameDigits)?.toString() ?? frameDigits);
        if (frameNormalized == normalized) {
          if (_citedFrameIds.add(frameId)) newlyCited.add(frameId);
        }
      }
    }
    if (newlyCited.isNotEmpty) {
      _lastReport?.markFramesReviewed(newlyCited);
    }
  }

  bool _visualVerified() =>
      _sentFrameIds.isNotEmpty &&
      _citedFrameIds.isNotEmpty &&
      _lastReport?.stale == false &&
      _lastReport?.revision == workspace.revision;

  List<String> _collectUnresolved(PreviewReport? report) {
    final unresolved = <String>[];
    final validation = _lastValidate;
    if (validation != null &&
        _lastValidateRevision == workspace.revision &&
        !validation.ok) {
      for (final issue in validation.issues) {
        unresolved.add('校验错误：${issue['message']}');
      }
      for (final issue in validation.missingAssets) {
        unresolved.add('缺失素材：${issue['message']}');
      }
    }
    if (_scopeViolations.isNotEmpty) {
      unresolved.add('改动超出授权范围：${_scopeViolations.join(', ')}');
    }
    if (report == null) {
      unresolved.add('尚无可用试播报告');
    } else {
      if (report.stale || report.revision != workspace.revision) {
        unresolved.add('试播报告已过期或与当前版本不一致');
      }
      if (report.status == PreviewStatus.truncated) {
        unresolved.add('试播因截断限制未完成全片复核');
      }
      if (report.status == PreviewStatus.failed ||
          report.status == PreviewStatus.cancelled) {
        unresolved.add('试播状态异常：${report.status.name}');
      }
      for (final issue in report.blockingIssues) {
        unresolved.add('试播阻断问题 ${issue.code}：${issue.message}');
      }
      for (final condition in report.conditions) {
        if (!condition.passed) {
          unresolved.add('试播检查未通过 ${condition.kind}：${condition.detail}');
        }
      }
      if (report.uncheckedConditions.isNotEmpty) {
        unresolved.add('未执行检查：${report.uncheckedConditions.keys.join('、')}');
      }
      if (report.verdict == PreviewVerdict.failed) {
        unresolved.add('试播判定失败');
      } else if (report.verdict == PreviewVerdict.partial) {
        unresolved.add('试播仅部分通过');
      }
      if (report.request.range.isWholeStory == false) {
        unresolved.add('尚未完成全片路线复核');
      }
    }
    return unresolved;
  }

  String _compactUnresolved(List<String> unresolved) {
    if (unresolved.isEmpty) return '';
    final head = unresolved.take(2).join('；');
    return unresolved.length > 2 ? '$head 等 ${unresolved.length} 项' : head;
  }

  String _singleLineSummary(String text) =>
      text.replaceAll(RegExp(r'\s+'), ' ').trim();

  String _passedDeliverySummary() {
    if (_turnPatchCount <= 0) return '本轮未修改作品';
    final visual = _visualVerified() ? '' : '，画面待人工复核';
    return '已完成 $_turnPatchCount 批次修改（当前 v${workspace.revision}）$visual';
  }

  String _failedDeliverySummary(
    PreviewVerdict verdict,
    List<String> unresolved, {
    bool texturelessFramesOnly = false,
  }) {
    if (texturelessFramesOnly) {
      return '结构与时序已通过（无纹理跳过截图）';
    }
    final specific = unresolved
        .where((item) => item != '试播仅部分通过' && item != '试播判定失败')
        .toList(growable: false);
    final detail = _compactUnresolved(specific);
    if (verdict == PreviewVerdict.partial) {
      return detail.isEmpty ? '试播部分通过' : '试播部分通过：$detail';
    }
    return detail.isEmpty ? '终检未通过' : '终检未通过：$detail';
  }

  String _terminalSummary(String summary, List<String> unresolved) {
    final base = _singleLineSummary(summary);
    final detail = _compactUnresolved(unresolved);
    return detail.isEmpty ? base : '$base 未决问题：$detail';
  }

  Future<BuiltinAgentDelivery?> _finalCheckAndDeliver(int generation) async {
    if (!_wroteThisRun) {
      final delivery = BuiltinAgentDelivery(
        verdict: PreviewVerdict.passed,
        summary: _passedDeliverySummary(),
        visualVerified: _visualVerified(),
        visualPendingReview: !_visualVerified(),
        reportId: _lastReport?.reportId,
        revision: workspace.revision,
        sentFrameIds: Set.unmodifiable(_sentFrameIds),
        citedFrameIds: Set.unmodifiable(_citedFrameIds),
      );
      await _completeWith(delivery);
      return delivery;
    }

    var report = _lastReport;
    if (report != null &&
        (report.stale || report.revision != workspace.revision)) {
      previewService.markReportStale(report.reportId);
    }
    final needsFullPreview =
        report == null ||
        report.stale ||
        report.revision != workspace.revision ||
        !report.request.range.isWholeStory;
    if (needsFullPreview && _isActive(generation)) {
      // 未完成全片复核：自动补跑一次全片路线试播。
      report = await _runPreview(generation: generation);
      if (!_isActive(generation)) return null;
    }
    if (_lastValidate == null || _lastValidateRevision != workspace.revision) {
      _lastValidate = await workspace.storyValidate(sessionId: _session?.id);
      _lastValidateRevision = workspace.revision;
      if (!_isActive(generation)) return null;
    }
    final unresolved = _collectUnresolved(report);
    final onlyPartialPlaceholder = unresolved.every(
      (item) => item == '试播仅部分通过',
    );
    final texturelessOnly =
        report != null &&
        _isTexturelessFramesOnly(report) &&
        onlyPartialPlaceholder;
    final repairNeeded =
        _scopeViolations.isNotEmpty ||
        (_lastValidateRevision == workspace.revision &&
            _lastValidate?.ok == false) ||
        (report != null &&
            !report.stale &&
            (report.blockingIssues.isNotEmpty ||
                report.conditions.any((condition) => !condition.passed)));
    final passed =
        unresolved.isEmpty &&
        report != null &&
        report.verdict == PreviewVerdict.passed &&
        !report.stale &&
        report.revision == workspace.revision &&
        report.request.range.isWholeStory;

    if (!passed) {
      if (repairNeeded &&
          !_earlyStopped &&
          _finalFeedbackCount == 0 &&
          _isActive(generation)) {
        _finalFeedbackCount++;
        final feedback = AgentChatMessage.user(
          '交付前终检未通过，严禁宣称已完成。未决问题：\n'
          '${unresolved.map((item) => '- $item').join('\n')}\n'
          '请在本轮范围内修订。已有问题若超出范围，说明其位置和影响并保留原样。'
          '若无法继续，请明确说明剩余问题与当前可恢复版本。',
          displayKind: AgentMessageDisplayKind.systemNotice,
          turnId: _currentTurnId,
        );
        _messages.add(feedback);
        await _persistMessage(feedback);
        notifyListeners();
        return null;
      }
      final failedHard =
          report?.verdict == PreviewVerdict.failed ||
          (_lastValidate != null &&
              _lastValidateRevision == workspace.revision &&
              !_lastValidate!.ok) ||
          _scopeViolations.isNotEmpty;
      final verdict = failedHard
          ? PreviewVerdict.failed
          : PreviewVerdict.partial;
      final delivery = BuiltinAgentDelivery(
        verdict: verdict,
        summary: _failedDeliverySummary(
          verdict,
          unresolved,
          texturelessFramesOnly: texturelessOnly,
        ),
        unresolvedIssues: texturelessOnly ? const [] : unresolved,
        visualVerified: _visualVerified(),
        visualPendingReview: !_visualVerified(),
        reportId: report?.reportId,
        revision: workspace.revision,
        sentFrameIds: Set.unmodifiable(_sentFrameIds),
        citedFrameIds: Set.unmodifiable(_citedFrameIds),
        earlyStopped: _earlyStopped,
      );
      await _completeWith(delivery);
      return delivery;
    }

    final delivery = BuiltinAgentDelivery(
      verdict: PreviewVerdict.passed,
      summary: _passedDeliverySummary(),
      visualVerified: _visualVerified(),
      visualPendingReview: !_visualVerified(),
      reportId: report.reportId,
      revision: workspace.revision,
      sentFrameIds: Set.unmodifiable(_sentFrameIds),
      citedFrameIds: Set.unmodifiable(_citedFrameIds),
    );
    await _completeWith(delivery);
    return delivery;
  }

  Future<void> _deliverTerminal(
    int generation, {
    required PreviewVerdict verdict,
    required String summary,
    bool earlyStopped = false,
  }) async {
    if (!_isActive(generation)) return;
    _clearTransientRunUi();
    final unresolved = _collectUnresolved(_lastReport);
    final delivery = BuiltinAgentDelivery(
      verdict: verdict,
      summary: _terminalSummary(summary, unresolved),
      unresolvedIssues: unresolved,
      visualVerified: _visualVerified(),
      visualPendingReview: !_visualVerified(),
      reportId: _lastReport?.reportId,
      revision: workspace.revision,
      sentFrameIds: Set.unmodifiable(_sentFrameIds),
      citedFrameIds: Set.unmodifiable(_citedFrameIds),
      earlyStopped: earlyStopped,
    );
    if (earlyStopped || verdict != PreviewVerdict.passed) {
      final reason = _singleLineSummary(delivery.summary);
      final label = earlyStopped
          ? '已提前停止'
          : verdict == PreviewVerdict.partial
          ? '部分通过'
          : '交付未通过';
      final notice = AgentChatMessage.assistant(
        '$label：$reason（当前可恢复版本 v${workspace.revision}）',
        displayKind: AgentMessageDisplayKind.assistantText,
        turnId: _currentTurnId,
      );
      _messages.add(notice);
      await _persistMessage(notice);
      notifyListeners();
    }
    await _completeWith(delivery);
  }

  Future<void> _completeWith(BuiltinAgentDelivery delivery) async {
    _clearTransientRunUi();
    _lastDelivery = delivery;
    _recordTurnSummary(delivery.verdict, delivery.summary);
    _state = BuiltinAgentRunState.completed;
    notifyListeners();
  }

  /// 只汇总确实发生写入的轮次，保证 UI 能按轮展示改动与判定。
  void _recordTurnSummary(PreviewVerdict verdict, String summary) {
    if (_turnSummaryRecorded || _turnPatchCount <= 0) return;
    final turnId = _currentTurnId;
    if (turnId == null || turnId.isEmpty) return;
    _turnSummaryRecorded = true;
    final text = _singleLineSummary(summary);
    final entry = BuiltinAgentTurnSummary(
      turnId: turnId,
      patchCount: _turnPatchCount,
      affectedBeatRefs: List.unmodifiable(_turnAffectedBeatRefs),
      summary: text.isEmpty ? '已完成写入' : text,
      verdict: verdict,
      visualVerified: _visualVerified(),
    );
    _lastTurnSummary = entry;
    _turnSummaries.add(entry);
    onTurnCompleted?.call(turnId, entry);
  }

  // ---------------------------------------------------------------------------
  // 生图强暂停与用户确认流
  // ---------------------------------------------------------------------------

  /// 用户处理完当前提议后切换到队列中的下一个；排队提议仍需逐个确认，不自动发起请求。
  bool _activateNextQueuedProposal() {
    if (_queuedImageProposals.isEmpty) return false;
    final next = _queuedImageProposals.removeAt(0);
    _pendingProposal = next;
    _activeImageProposal = next;
    _state = BuiltinAgentRunState.awaitingImageConfirmation;
    _lastNotice = '已切换到排队中的生图提议 ${next.proposalId}，等待用户确认。';
    notifyListeners();
    return true;
  }

  /// 用户显式确认待处理提议后才真正发起生图请求。
  Future<ImageGenResult> confirmPendingProposal({
    required String confirmationFingerprint,
    String? requestId,
    bool continueRun = false,
  }) async {
    final proposal = _pendingProposal;
    if (proposal == null ||
        _state != BuiltinAgentRunState.awaitingImageConfirmation) {
      return _imageFailure('NO_PENDING_PROPOSAL', '没有正在等待确认的生图提议。');
    }
    final settings = settingsProvider();
    final session = _session;
    if (session == null) {
      return _imageFailure('NO_SESSION', '缺少有效编辑会话。');
    }
    final key = await imageApiKeyProvider?.call();
    if (key == null || key.trim().isEmpty) {
      final failedResult = _imageFailure(
        'MISSING_API_KEY',
        '缺少生图 API Key。',
        proposal,
      );
      _lastError = '缺少生图 API Key，无法确认生图。';
      _lastImageGenResult = failedResult;
      notifyListeners();
      return failedResult;
    }
    final rid =
        requestId ??
        'req_${proposal.proposalId}_${DateTime.now().microsecondsSinceEpoch}';
    final token = ImageCancellationToken();
    _activeImageCancelToken = token;
    _pendingProposal = null;
    _activeImageProposal = _withProposalStatus(
      proposal,
      ImageProposalStatus.inFlight,
    );
    notifyListeners();
    ImageGenResult result;
    try {
      result = await imageGenService.confirmAndGenerate(
        proposalId: proposal.proposalId,
        confirmationFingerprint: confirmationFingerprint,
        requestId: rid,
        currentSessionId: session.id,
        currentProjectRevision: workspace.revision,
        currentConfigVersion: settings.configVersion,
        imageConfig: settings.image,
        imageApiKey: key,
        cancellationToken: token,
      );
    } finally {
      if (identical(_activeImageCancelToken, token)) {
        _activeImageCancelToken = null;
      }
    }
    final activeStillCurrent =
        _activeImageProposal?.proposalId == proposal.proposalId;
    if (!activeStillCurrent) {
      return result;
    }
    _lastImageGenResult = result;
    if (result.success) {
      await _removePendingCandidateSafely(proposal.proposalId);
      _pendingProposal = null;
      _activeImageProposal =
          result.proposal ??
          _withProposalStatus(proposal, ImageProposalStatus.completed);
      _generatedImages[proposal.proposalId] = result.images;
      _lastGeneratedImages = result.images;
      final message = AgentChatMessage.user(
        '用户已确认生图提议 ${proposal.proposalId}，已生成 ${result.images.length} 张图片'
        '（索引 0..${result.images.length - 1}）。是否采用由用户决定，请勿自动写入作品。',
        displayKind: AgentMessageDisplayKind.systemNotice,
        turnId: _currentTurnId,
      );
      _messages.add(message);
      await _persistMessage(message);
      _state = BuiltinAgentRunState.idle;
      notifyListeners();
      // 若已产出候选图，保持 idle 等待用户点击「采用」或「放弃」，避免提前唤醒模型空转；
      // 若同轮仍有排队提议，同样不提前恢复循环。
      if (continueRun &&
          result.images.isEmpty &&
          _queuedImageProposals.isEmpty) {
        await _continueLoop();
      }
      return result;
    }
    final failure = result.failure;
    final isUnknownBilling =
        failure?.errorCode == 'UNKNOWN_BILLING' ||
        result.proposal?.status == ImageProposalStatus.unknownBilling;
    _activeImageProposal =
        result.proposal ??
        (isUnknownBilling
            ? _withProposalStatus(proposal, ImageProposalStatus.unknownBilling)
            : failure?.category == ImageGenFailureCategory.cancelled
            ? _withProposalStatus(proposal, ImageProposalStatus.cancelled)
            : _withProposalStatus(proposal, ImageProposalStatus.failed));
    if (isUnknownBilling) {
      await _removePendingCandidateSafely(proposal.proposalId);
      // 超时/连接中断可能已计费：必须记录未知计费并阻止静默重复提交。
      await workspace.recordUnknownBilling(
        UnknownBillingRecord(
          requestId: rid,
          tool: 'image_generate',
          startedAt: DateTime.now(),
          note: failure?.sanitizedMessage ?? '生图请求结果未知，可能已计费，请勿重复提交。',
          resolved: false,
        ),
      );
      _lastNotice = '生图请求结果未知，可能已计费，已登记未知计费记录。';
      _state = BuiltinAgentRunState.idle;
      if (!_activateNextQueuedProposal()) {
        notifyListeners();
      }
      return result;
    }
    if (failure?.category == ImageGenFailureCategory.cancelled) {
      _lastNotice = failure?.sanitizedMessage ?? '已取消生图请求。';
      _state = BuiltinAgentRunState.idle;
      if (!_activateNextQueuedProposal()) {
        notifyListeners();
      }
      return result;
    }
    if (failure?.category == ImageGenFailureCategory.auth) {
      _lastError = failure?.sanitizedMessage ?? '生图服务认证失败。';
      _state = BuiltinAgentRunState.idle;
      if (!_activateNextQueuedProposal()) {
        notifyListeners();
      }
      return result;
    }
    _lastError = failure?.sanitizedMessage ?? '生图请求被拒绝。';
    final notice = AgentChatMessage.user(
      _imageFailureNotice(proposal.proposalId, failure),
      displayKind: AgentMessageDisplayKind.systemNotice,
      turnId: _currentTurnId,
    );
    _messages.add(notice);
    await _persistMessage(notice);
    _state = BuiltinAgentRunState.idle;
    notifyListeners();
    if (continueRun && _queuedImageProposals.isEmpty) {
      final latest = settingsProvider();
      if (latest.chat.enabled &&
          latest.chat.baseUrl.trim().isNotEmpty &&
          latest.chat.modelId.trim().isNotEmpty) {
        await _continueLoop();
      }
    }
    return result;
  }

  /// 用户跳过/拒绝提议：零生图请求，并把拒绝上下文写入对话后继续编排。
  Future<void> rejectPendingProposal({String? reason}) async {
    final proposal = _pendingProposal;
    if (proposal == null ||
        _state != BuiltinAgentRunState.awaitingImageConfirmation) {
      _lastNotice = '没有待确认的生图提议。';
      notifyListeners();
      return;
    }
    imageGenService.rejectProposal(proposal.proposalId);
    _rejectedProposalIds.add(proposal.proposalId);
    await _removePendingCandidateSafely(proposal.proposalId);
    _pendingProposal = null;
    if (_activeImageProposal?.proposalId == proposal.proposalId) {
      _activeImageProposal = null;
    }
    final trimmed = reason?.trim() ?? '';
    final message = AgentChatMessage.user(
      '用户已跳过/拒绝生图提议 ${proposal.proposalId}'
      '${trimmed.isEmpty ? '' : '（原因：$trimmed）'}。'
      '请勿重复催问同一提议，请继续完成其他编排。',
      displayKind: AgentMessageDisplayKind.systemNotice,
      turnId: _currentTurnId,
    );
    _messages.add(message);
    await _persistMessage(message);
    if (_activateNextQueuedProposal()) return;
    _state = BuiltinAgentRunState.idle;
    notifyListeners();
    final settings = settingsProvider();
    if (settings.chat.enabled &&
        settings.chat.baseUrl.trim().isNotEmpty &&
        settings.chat.modelId.trim().isNotEmpty) {
      await _continueLoop();
    }
  }

  String _usageNameForProposal(String proposalId) {
    final active = _activeImageProposal;
    if (active?.proposalId == proposalId) return active!.usage.name;
    final last = _lastImageGenResult?.proposal;
    if (last?.proposalId == proposalId) return last!.usage.name;
    final pending = _pendingProposal;
    if (pending?.proposalId == proposalId) return pending!.usage.name;
    return 'background';
  }

  /// 将用户选用的生成图导入暂存素材，并在全作品写许可下自动挂载进作品素材库。
  Future<AssetImportResult?> adoptGeneratedImage({
    required String proposalId,
    required int imageIndex,
    String? assetName,
    bool continueRun = false,
  }) async {
    if (!_isWriteLeaseValid()) {
      _lastError = '当前会话无写入许可或写租约已失效，无法采用生成图。';
      notifyListeners();
      return null;
    }
    final images = _generatedImages[proposalId];
    if (images == null || imageIndex < 0 || imageIndex >= images.length) {
      _lastError = '未找到可采用的生成图（proposalId=$proposalId, index=$imageIndex）。';
      notifyListeners();
      return null;
    }
    final image = images[imageIndex];
    final extension = switch (image.mimeType) {
      'image/jpeg' => 'jpg',
      'image/webp' => 'webp',
      _ => 'png',
    };
    var name = assetName?.trim();
    if (name == null || name.isEmpty) {
      name = 'generated_${proposalId}_$imageIndex.$extension';
    } else if (!name.toLowerCase().endsWith('.$extension')) {
      name = '$name.$extension';
    }
    final session = _session!;
    final result = await workspace.assetImport(
      sessionId: session.id,
      leaseToken: session.leaseToken!,
      bytes: image.bytes,
      name: name,
    );
    final usageName = _usageNameForProposal(proposalId);
    var attachedToProject = false;
    String? attachFailure;
    if (session.scope.wholeProject) {
      try {
        final outcome = await workspace.applyPatch(
          sessionId: session.id,
          leaseToken: session.leaseToken!,
          baseRevision: workspace.revision,
          requestId: 'adopt-$proposalId-$imageIndex',
          operations: [
            {
              'op': 'attach_asset',
              'assetRef': result.assetKey,
              'name': result.name,
              'type': usageName,
            },
          ],
          dryRun: false,
        );
        if (outcome.applied) {
          attachedToProject = true;
          _wroteThisRun = true;
          _turnPatchCount++;
          onPatchCommitted?.call(
            outcome,
            _currentTurnId ?? '',
            '采用生成图 ${result.name}',
          );
        } else {
          attachFailure = '编辑批次未生效';
        }
      } on EditorToolError catch (error) {
        attachFailure = error.message;
      } catch (error) {
        attachFailure = '$error';
      }
    } else {
      attachFailure = '当前会话范围不包含整个作品';
    }
    if (_activeImageProposal?.proposalId == proposalId) {
      _activeImageProposal = null;
      _lastGeneratedImages = const [];
    }
    await _removePendingCandidateSafely(proposalId);
    _lastNotice = attachedToProject
        ? '已采用并导入作品素材 ${result.assetKey}。'
        : '已导入生成图暂存素材 ${result.assetKey}，但未写入作品素材库。';
    notifyListeners();
    if (continueRun) {
      final failureNote = attachFailure == null ? '' : '（$attachFailure）';
      final message = AgentChatMessage.user(
        attachedToProject
            ? '用户已采用生成图并已写入作品素材库，素材键 ${result.assetKey}（${result.name}）。'
                  '可直接用 story_patch 的 update_args 引用该键写入目标分镜，无需再调用 asset_import 或 attach_asset。'
            : '用户已采用生成图并导入暂存素材 ${result.assetKey}（${result.name}），'
                  '但未能自动写入作品素材库$failureNote。'
                  '请勿调用 asset_import；如需使用该素材，请通过 story_patch 的 attach_asset 引用该暂存键。',
        displayKind: AgentMessageDisplayKind.systemNotice,
        turnId: _currentTurnId,
      );
      _messages.add(message);
      await _persistMessage(message);
      if (_activateNextQueuedProposal()) return result;
      await _continueLoop();
    } else {
      _activateNextQueuedProposal();
    }
    return result;
  }

  Future<void> acceptAttachmentUsageProposal({bool continueRun = true}) async {
    final proposal = _pendingAttachmentUsageProposal;
    if (proposal == null ||
        _state != BuiltinAgentRunState.awaitingAttachmentConfirmation) {
      _lastNotice = '没有等待确认的附件用途提议。';
      notifyListeners();
      return;
    }
    final attachment = _attachmentsById[proposal.attachmentId];
    if (attachment != null) {
      _attachmentsById[attachment.id] = UserMessageAttachmentInput(
        id: attachment.id,
        name: attachment.name,
        bytes: attachment.bytes,
        mimeType: attachment.mimeType,
        usages: {...attachment.usages, UserAttachmentUsage.projectAsset},
        assetCategory: proposal.assetCategory ?? attachment.assetCategory,
        targetBeatHint: proposal.targetBeatRef ?? attachment.targetBeatHint,
      );
    }
    final accepted = proposal.copyWith(
      status: AttachmentUsageProposalStatus.accepted,
    );
    _pendingAttachmentUsageProposal = null;
    final message = AgentChatMessage.user(
      '用户已确认将附件 ${accepted.fileName}（${accepted.attachmentId}）作为作品素材使用，'
      '可直接调用 asset_import(attachmentRef=${accepted.attachmentId}) 导入。',
      displayKind: AgentMessageDisplayKind.systemNotice,
      turnId: _currentTurnId,
    );
    _messages.add(message);
    await _persistMessage(message);
    _state = BuiltinAgentRunState.idle;
    notifyListeners();
    if (continueRun) await _continueLoop();
  }

  Future<void> rejectAttachmentUsageProposal({
    bool continueRun = false,
    String reason = '用户拒绝将附件加入作品',
  }) async {
    final proposal = _pendingAttachmentUsageProposal;
    if (proposal == null ||
        _state != BuiltinAgentRunState.awaitingAttachmentConfirmation) {
      _lastNotice = '没有等待确认的附件用途提议。';
      notifyListeners();
      return;
    }
    final rejected = proposal.copyWith(
      status: AttachmentUsageProposalStatus.rejected,
    );
    _pendingAttachmentUsageProposal = null;
    final trimmed = reason.trim();
    final message = AgentChatMessage.user(
      '用户拒绝将附件 ${rejected.fileName}（${rejected.attachmentId}）加入作品'
      '${trimmed.isEmpty ? '' : '（原因：$trimmed）'}。'
      '请保持该附件仅用于理解/参考，不要导入作品素材库。',
      displayKind: AgentMessageDisplayKind.systemNotice,
      turnId: _currentTurnId,
    );
    _messages.add(message);
    await _persistMessage(message);
    _state = BuiltinAgentRunState.idle;
    notifyListeners();
    if (continueRun) await _continueLoop();
  }

  ImageProposal _withProposalStatus(
    ImageProposal proposal,
    ImageProposalStatus status,
  ) => ImageProposal(
    proposalId: proposal.proposalId,
    sessionId: proposal.sessionId,
    projectRevision: proposal.projectRevision,
    configVersion: proposal.configVersion,
    targetBeatRef: proposal.targetBeatRef,
    usage: proposal.usage,
    prompt: proposal.prompt,
    size: proposal.size,
    count: proposal.count,
    quality: proposal.quality,
    transparentRequested: proposal.transparentRequested,
    transparentFallbackNote: proposal.transparentFallbackNote,
    mode: proposal.mode,
    references: proposal.references,
    serviceBaseUrl: proposal.serviceBaseUrl,
    serviceDomain: proposal.serviceDomain,
    modelId: proposal.modelId,
    estimatedCostNote: proposal.estimatedCostNote,
    confirmationFingerprint: proposal.confirmationFingerprint,
    createdAt: proposal.createdAt,
    expiresAt: proposal.expiresAt,
    status: status,
  );

  String _imageFailureNotice(String proposalId, ImageGenFailure? failure) {
    if (failure == null) {
      return '[生图失败] 提议 $proposalId 生图未成功，未返回失败详情。'
          '请向用户解释失败原因，不要自动重试生图。';
    }
    final status = failure.statusCode == null
        ? ''
        : 'HTTP ${failure.statusCode}，';
    return '[生图失败] 提议 $proposalId 生图未成功：$status'
        '错误码=${failure.errorCode}，分类=${failure.category.name}，'
        '信息=${failure.sanitizedMessage}。'
        '建议：${_imageFailureSuggestion(failure.category)} '
        '请向用户解释失败原因，不要自动重试生图。';
  }

  String _imageFailureSuggestion(ImageGenFailureCategory category) =>
      switch (category) {
        ImageGenFailureCategory.unsupportedParam =>
          '调整提示词、尺寸、质量或参考图参数后再决定是否重试。',
        ImageGenFailureCategory.contentPolicy => '调整提示词或参考图以规避内容策略限制，不要原样重试。',
        ImageGenFailureCategory.auth => '检查生图 API Key 或服务权限。',
        ImageGenFailureCategory.rateLimit => '服务商限流，稍后再试。',
        ImageGenFailureCategory.serverError => '服务商暂时不可用，稍后再试。',
        ImageGenFailureCategory.network => '检查网络连接后再决定是否重试。',
        ImageGenFailureCategory.timeout => '请求超时，结果可能已计费，请先确认再决定是否重试。',
        ImageGenFailureCategory.validation => '检查生图配置与提议状态后再决定是否重试。',
        ImageGenFailureCategory.cancelled => '用户已取消本次请求。',
      };

  /// 更新待确认提议；若当前是失败或已完成的生成结果，则按最新参数重建待确认提议。
  Future<ImageProposal?> updateActiveImageProposal({
    String? prompt,
    String? size,
    int? count,
    String? quality,
    List<ImageReferenceInput>? references,
  }) async {
    final settings = settingsProvider();
    final pending = _pendingProposal;
    try {
      if (pending != null) {
        final updated = await imageGenService.updateProposal(
          pending.proposalId,
          prompt: prompt,
          size: size,
          count: count,
          quality: quality,
          references: references,
          imageConfig: settings.image,
          configVersion: settings.configVersion,
        );
        if (_pendingProposal?.proposalId == updated.proposalId) {
          _pendingProposal = updated;
          _activeImageProposal = updated;
          _lastImageGenResult = null;
        }
        notifyListeners();
        return updated;
      }
      final active = _activeImageProposal;
      if (active == null ||
          (active.status != ImageProposalStatus.failed &&
              active.status != ImageProposalStatus.completed)) {
        return null;
      }
      final session = _session;
      if (session == null) return null;
      final created = await imageGenService.createProposal(
        sessionId: session.id,
        projectRevision: workspace.revision,
        configVersion: settings.configVersion,
        targetBeatRef: active.targetBeatRef,
        usage: active.usage,
        prompt: prompt ?? active.prompt,
        size: size ?? active.size,
        count: count ?? active.count,
        quality: quality ?? active.quality,
        references: references ?? active.references,
        imageConfig: settings.image,
        estimatedCostNote: active.estimatedCostNote,
      );
      _pendingProposal = created;
      _activeImageProposal = created;
      _lastImageGenResult = null;
      _state = BuiltinAgentRunState.awaitingImageConfirmation;
      notifyListeners();
      return created;
    } on ImageGenException catch (error) {
      _lastError = error.message;
      notifyListeners();
      return null;
    }
  }

  /// 仅对下载失败的生成结果重试下载，绝不重新发起计费的生图请求。
  Future<ImageGenResult> retryActiveImageDownload({
    bool continueRun = false,
  }) async {
    if (_activeImageRetryInFlight) {
      return _imageFailure(
        'RETRY_IN_FLIGHT',
        '正在重试下载，请稍候。',
        _activeImageProposal,
      );
    }
    final active = _activeImageProposal;
    if (active == null || active.status != ImageProposalStatus.downloadFailed) {
      final result = _imageFailure(
        'NO_RETRYABLE_DOWNLOAD',
        '当前没有可重试下载的生成图。',
        active,
      );
      _lastError = result.failure?.sanitizedMessage;
      notifyListeners();
      return result;
    }
    _activeImageRetryInFlight = true;
    notifyListeners();
    try {
      final settings = settingsProvider();
      final key = await imageApiKeyProvider?.call();
      if (key == null || key.trim().isEmpty) {
        final failedResult = _imageFailure(
          'MISSING_API_KEY',
          '缺少生图 API Key。',
          active,
        );
        _lastError = '缺少生图 API Key，无法重试下载。';
        _lastImageGenResult = failedResult;
        notifyListeners();
        return failedResult;
      }
      final token = ImageCancellationToken();
      _activeImageCancelToken = token;
      notifyListeners();
      ImageGenResult result;
      try {
        result = await imageGenService.retryDownload(
          active.proposalId,
          imageConfig: settings.image,
          imageApiKey: key,
          cancellationToken: token,
        );
      } on ImageGenException catch (error) {
        result = _imageFailure(error.code, error.message, active);
      } finally {
        if (identical(_activeImageCancelToken, token)) {
          _activeImageCancelToken = null;
        }
      }
      if (_activeImageProposal?.proposalId != active.proposalId) {
        return result;
      }
      _lastImageGenResult = result;
      _activeImageProposal = result.proposal ?? _activeImageProposal;
      if (result.success) {
        final id = result.proposal?.proposalId ?? active.proposalId;
        _generatedImages[id] = result.images;
        _lastGeneratedImages = result.images;
        final message = AgentChatMessage.user(
          '用户重试下载生图提议 $id 成功，共 ${result.images.length} 张图片'
          '（索引 0..${result.images.length - 1}）。是否采用由用户决定，请勿自动写入作品。',
          displayKind: AgentMessageDisplayKind.systemNotice,
          turnId: _currentTurnId,
        );
        _messages.add(message);
        await _persistMessage(message);
        _state = BuiltinAgentRunState.idle;
        notifyListeners();
        if (continueRun) await _continueLoop();
        return result;
      }
      _lastError = result.failure?.sanitizedMessage ?? '重试下载失败。';
      _state = BuiltinAgentRunState.idle;
      notifyListeners();
      return result;
    } finally {
      _activeImageRetryInFlight = false;
      notifyListeners();
    }
  }

  /// 将去底结果替换进当前生成结果列表，后续采用时落入作品的是去底后的透明图。
  Future<GeneratedImage?> applyMattingToActiveImage(
    GeneratedImage image,
    SpriteMattingResult result,
  ) async {
    final active = _activeImageProposal;
    final matting = result.matting;
    if (active == null || result.original || matting == null) return null;
    final images = _generatedImages[active.proposalId];
    if (images == null) return null;
    final index = images.indexWhere((item) => item.sha256 == image.sha256);
    if (index < 0) return null;
    final encoded = await _encodeRgbaAsPng(
      matting.rgba,
      matting.width,
      matting.height,
    );
    if (encoded == null) return null;
    final updated = GeneratedImage(
      bytes: encoded,
      sha256: sha256.convert(encoded).toString(),
      mimeType: 'image/png',
    );
    final nextImages = List<GeneratedImage>.from(images);
    nextImages[index] = updated;
    _generatedImages[active.proposalId] = List.unmodifiable(nextImages);
    _lastGeneratedImages = List.unmodifiable(nextImages);
    notifyListeners();
    return updated;
  }

  /// 放弃当前生图提议或已生成结果，并通知模型继续其他编排。
  Future<void> discardActiveImageProposal({
    String? reason,
    bool continueRun = true,
  }) async {
    final trimmed = reason?.trim() ?? '';
    if (_state == BuiltinAgentRunState.awaitingImageConfirmation &&
        _pendingProposal != null) {
      await rejectPendingProposal(reason: reason);
      return;
    }
    final active = _activeImageProposal;
    if (active == null) {
      _lastNotice = '没有可放弃的生图结果。';
      notifyListeners();
      return;
    }
    _activeImageCancelToken?.cancel();
    _activeImageCancelToken = null;
    _activeImageProposal = null;
    _lastGeneratedImages = const [];
    _lastImageGenResult = null;
    _generatedImages.remove(active.proposalId);
    await _removePendingCandidateSafely(active.proposalId);
    final alreadyClosed =
        active.status == ImageProposalStatus.cancelled ||
        active.status == ImageProposalStatus.rejected ||
        active.status == ImageProposalStatus.expired;
    if (alreadyClosed) {
      if (!_activateNextQueuedProposal()) {
        _state = BuiltinAgentRunState.idle;
        notifyListeners();
      }
      return;
    }
    final message = AgentChatMessage.user(
      '用户已放弃/跳过本次生图结果（proposalId=${active.proposalId}）'
      '${trimmed.isEmpty ? '' : '（原因：$trimmed）'}。'
      '请勿继续催问该生图结果，请继续完成其他编排。',
      displayKind: AgentMessageDisplayKind.systemNotice,
      turnId: _currentTurnId,
    );
    _messages.add(message);
    await _persistMessage(message);
    if (_activateNextQueuedProposal()) return;
    _state = BuiltinAgentRunState.idle;
    notifyListeners();
    if (continueRun) {
      final settings = settingsProvider();
      if (settings.chat.enabled &&
          settings.chat.baseUrl.trim().isNotEmpty &&
          settings.chat.modelId.trim().isNotEmpty) {
        await _continueLoop();
      }
    }
  }

  Future<void> _removePendingCandidateSafely(String proposalId) async {
    try {
      await workspace.removePendingCandidate(proposalId);
    } catch (_) {
      // 候选清理失败不阻断用户当前确认、采用或放弃操作。
    }
  }

  /// 仅取消正在进行的生图/下载请求，不撤销会话写租约。
  void cancelActiveImageRequest() {
    _activeImageCancelToken?.cancel();
  }

  ImageGenResult _imageFailure(
    String code,
    String message, [
    ImageProposal? proposal,
  ]) => ImageGenResult(
    success: false,
    proposal: proposal,
    failure: ImageGenFailure(
      errorCode: code,
      sanitizedMessage: message,
      category: ImageGenFailureCategory.validation,
    ),
  );
  // ---------------------------------------------------------------------------
  // 停止、消息上下文与历史压缩
  // ---------------------------------------------------------------------------

  /// 立即停止当前运行：递增代际号并取消令牌，迟到响应与旧租约写入全部作废。
  void stop() {
    _runGeneration++;
    _stopRequested = true;
    _clearTransientRunUi();
    _cancelToken?.cancel();
    _activePreviewToken?.cancel();
    previewService.cancelActive();
    final current = _session;
    if (current != null && current.canWrite) {
      try {
        workspace.revokeSession(current.id);
      } catch (_) {
        // 会话已被外部撤销时忽略。
      }
    }
    _boundLease = null;
    _pendingProposal = null;
    _activeImageProposal = null;
    _queuedImageProposals.clear();
    _activeImageCancelToken?.cancel();
    _activeImageCancelToken = null;
    _lastImageGenResult = null;
    _lastGeneratedImages = const [];
    _generatedImages.clear();
    _pendingAssetPreviewVisuals.clear();
    _previewedAssetKeysInTurn.clear();
    _state = BuiltinAgentRunState.stopped;
    _pendingAttachmentUsageProposal = null;
    final stopSummary = _lastNotice ?? '已停止当前运行。';
    _lastNotice = stopSummary;
    _recordTurnSummary(PreviewVerdict.partial, stopSummary);
    notifyListeners();
  }

  /// 清空并删除当前这一条对话后进入空白草稿态，保留其余历史对话。
  Future<void> clearConversation() =>
      _manageHistory<void>(null, _clearConversation);

  Future<void> _clearConversation() async {
    _invalidatePreviousRun();
    final activeId = _activeConversationId;
    _resetConversationMemoryState();
    _activeConversationId = null;
    _activeConversationSummary = null;
    _hasExternalProjectChange = false;
    try {
      if (activeId != null) {
        await sessionStore.deleteConversation(workspace.projectId, activeId);
        await workspace.removeConversationSummary(
          activeId,
          nextActiveConversationId: null,
          updateActive: true,
        );
      } else {
        await workspace.setActiveConversationId(null);
      }
    } catch (_) {
      // 持久化失败不应阻断清空当前内存状态。
    }
  }

  bool get _hasActiveRun =>
      _state == BuiltinAgentRunState.running ||
      _state == BuiltinAgentRunState.awaitingImageConfirmation ||
      _state == BuiltinAgentRunState.awaitingAttachmentConfirmation;

  void _invalidatePreviousRun() {
    _runGeneration++;
    _stopRequested = true;
    _cancelToken?.cancel();
    _activePreviewToken?.cancel();
    _activeImageCancelToken?.cancel();
  }

  void _resetConversationMemoryState() {
    _clearTransientRunUi();
    _messages = [];
    _contextSummary = null;
    _silentToolTurns = 0;
    _compressedMessageCount = 0;
    _lastPromptTokens = null;
    _messagesCountAtLastUsage = 0;
    _lastContextModelId = null;
    _lastCompressedCountAtUsage = -1;
    _lastError = null;
    _lastNotice = null;
    _lastPreviewError = null;
    _pendingProposal = null;
    _activeImageProposal = null;
    _queuedImageProposals.clear();
    _activeImageCancelToken?.cancel();
    _activeImageCancelToken = null;
    _lastImageGenResult = null;
    _lastGeneratedImages = const [];
    _generatedImages.clear();
    _attachmentsById.clear();
    _pendingAssetPreviewVisuals.clear();
    _previewedAssetKeysInTurn.clear();
    _loreCallCountsInTurn.clear();
    _turnModelContexts.clear();
    _turnAttachmentSummaries.clear();
    _turnAttachmentInputs.clear();
    _pendingAttachmentUsageProposal = null;
    _pendingPreviewFeedback = null;
    _turnSummaries.clear();
    _lastTurnSummary = null;
    _currentTurnId = null;
    _turnPatchCount = 0;
    _turnAffectedBeatRefs.clear();
    _turnSummaryRecorded = false;
    _firstWriteSnapshotDone = false;
    _lastDelivery = null;
    _lastReport = null;
    _previewByRoute.clear();
    _lastValidate = null;
    _lastValidateRevision = null;
    _scopeViolations.clear();
    _sentFrameIds.clear();
    _citedFrameIds.clear();
    _rejectedProposalIds.clear();
    _state = BuiltinAgentRunState.idle;
  }

  void _applyConversationData(AgentConversationData data) {
    _messages = [
      for (final raw in data.messages) AgentChatMessage.fromJson(raw),
    ];
    _contextSummary = data.contextSummary;
    _compressedMessageCount = data.compressedMessageCount.clamp(
      0,
      _messages.length,
    );
    _activeConversationId = data.conversationId;
    _activeConversationSummary = data.summary;
    final hydrated = _hydrateTurnAttachments(data.turnAttachments, _messages);
    _turnAttachmentSummaries
      ..clear()
      ..addAll(hydrated);
  }

  List<AgentChatMessage> _buildRequestMessages(AiSettings settings) {
    final canVisual = _canSendImages(settings);
    final safeCompressedCount = _compressedMessageCount.clamp(
      0,
      _messages.length,
    );
    final source = <AgentChatMessage>[];
    if (safeCompressedCount > 0 &&
        _contextSummary != null &&
        _contextSummary!.isNotEmpty) {
      source.add(AgentChatMessage.system(_contextSummary!));
      final activeUserIndex = _activeTurnUserIndex(_messages);
      if (activeUserIndex >= 0 && activeUserIndex < safeCompressedCount) {
        // 活跃轮次的真实用户发言被划入压缩区时，仍原样放在摘要之后发送。
        source.add(_messages[activeUserIndex]);
      }
    }
    if (safeCompressedCount < _messages.length) {
      source.addAll(_messages.sublist(safeCompressedCount));
    }
    // 同轮多次自动试播只向模型发送最新一次 previewFeedback 的图片，避免历史帧叠加放大请求体积。
    // 保留最近几条带图 previewFeedback 以支持多批视觉对比，更早的图片省略但保留帧号与文字摘要。
    const omittedPreviewImageNote = '\n（更早版本的试播帧图片已省略，保留帧号与文字摘要，最新画面见后续试播反馈。）';
    final retainedPreviewImageIndices = <int>{};
    if (canVisual) {
      for (
        var i = source.length - 1;
        i >= 0 &&
            retainedPreviewImageIndices.length <
                maxRetainedPreviewImageMessages;
        i--
      ) {
        final candidate = source[i];
        if (candidate.displayKind == AgentMessageDisplayKind.previewFeedback &&
            candidate.images.isNotEmpty) {
          retainedPreviewImageIndices.add(i);
        }
      }
    }
    final sanitized = <AgentChatMessage>[];
    for (var i = 0; i < source.length; i++) {
      final message = source[i];
      var outgoing = message;
      final turnId = message.turnId;
      if (message.role == AgentMessageRole.user &&
          message.displayKind == AgentMessageDisplayKind.userPrompt &&
          turnId != null &&
          _turnModelContexts.containsKey(turnId)) {
        final enriched = _composeUserPromptText(
          message.text,
          _turnAttachmentInputs[turnId] ?? const [],
          _turnModelContexts[turnId],
          settings,
        );
        if (enriched != message.text) {
          outgoing = AgentChatMessage.user(
            enriched,
            images: message.images,
            displayKind: message.displayKind,
            turnId: turnId,
          );
        }
      }
      if (outgoing.images.isEmpty) {
        sanitized.add(outgoing);
        continue;
      }
      if (!canVisual) {
        // 当前模型不支持图片输入时，历史里任何图片字节都不得再次发出。
        sanitized.add(_stripImages(outgoing));
        continue;
      }
      if (outgoing.displayKind == AgentMessageDisplayKind.previewFeedback &&
          !retainedPreviewImageIndices.contains(i)) {
        final nextText = outgoing.text.contains(omittedPreviewImageNote)
            ? outgoing.text
            : '${outgoing.text}$omittedPreviewImageNote';
        sanitized.add(
          AgentChatMessage.user(
            nextText,
            displayKind: outgoing.displayKind,
            turnId: outgoing.turnId,
          ),
        );
        continue;
      }
      sanitized.add(outgoing);
    }
    final interval = budget.progressReportIntervalTurns;
    if (interval > 0 && _silentToolTurns >= interval) {
      final reminderText =
          '[进度同步提示] 你已连续执行了 $_silentToolTurns 轮内部工具操作且尚未向用户反馈。'
          '请在本次回复的正文中先用 2~4 句简短中文告知用户目前完成了什么、当前进展或遇到的情况以及接下来要做什么，'
          '然后在同一次回复中继续调用下一步所需工具（若全部工作已完成或确需用户先做决定，再停止调用工具）。'
          '请自然表达，不要提及本提示本身。';
      final last = sanitized.isEmpty ? null : sanitized.last;
      // 合并到已有非用户 prompt 的 user 消息，避免出现两条相邻 user 消息破坏角色交替。
      if (last != null &&
          last.role == AgentMessageRole.user &&
          last.displayKind != AgentMessageDisplayKind.userPrompt) {
        sanitized[sanitized.length - 1] = AgentChatMessage.user(
          last.text.isEmpty ? reminderText : '${last.text}\n\n$reminderText',
          images: last.images,
          displayKind: last.displayKind,
          turnId: last.turnId,
        );
      } else {
        sanitized.add(
          AgentChatMessage.user(
            reminderText,
            displayKind: AgentMessageDisplayKind.systemNotice,
            turnId: _currentTurnId,
          ),
        );
      }
    }
    return [_systemMessage(settings), ...sanitized];
  }

  AgentChatMessage _stripImages(AgentChatMessage message) {
    switch (message.role) {
      case AgentMessageRole.system:
        return AgentChatMessage.system(
          message.text,
          displayKind: message.displayKind,
          turnId: message.turnId,
        );
      case AgentMessageRole.user:
        return AgentChatMessage.user(
          message.text,
          displayKind: message.displayKind,
          turnId: message.turnId,
        );
      case AgentMessageRole.assistant:
        return message.copyWith(images: const <AgentImageAttachment>[]);
      case AgentMessageRole.tool:
        return AgentChatMessage.tool(
          toolCallId: message.toolCallId ?? '',
          toolName: message.toolName ?? '',
          content: message.text,
          displayKind: message.displayKind,
          turnId: message.turnId,
        );
    }
  }

  AgentChatMessage _systemMessage(AiSettings settings) {
    final session = _session;
    final sentences = [
      for (final entry in workspace.originalSentences)
        '${entry.id}: ${entry.text}',
    ];
    final buffer = StringBuffer(builtinStoryEditingPrompt)
      ..writeln('当前作品版本：${workspace.revision}')
      ..writeln('当前会话：${session?.id ?? '未绑定'}，可写：${session?.canWrite == true}')
      ..writeln('视觉能力：${settings.chat.effectiveSupportsVision ? '可用' : '不可用'}');
    if (sentences.isNotEmpty) {
      buffer.writeln('[原句索引（压缩历史时必须保留）]');
      for (final item in sentences) {
        buffer.writeln('- $item');
      }
    }
    return AgentChatMessage.system(buffer.toString().trim());
  }

  Future<void> _persistMessage(AgentChatMessage message) async {
    await _persistActiveConversation();
  }

  String _newConversationId() =>
      'conv_${DateTime.now().microsecondsSinceEpoch}_${_conversationSeq++}';

  String _flattenWhitespace(String input) =>
      input.replaceAll(RegExp(r'\s+'), ' ').trim();

  String _truncateRunes(String input, int maxRunes) {
    final runes = input.runes;
    if (runes.length <= maxRunes) return input;
    return String.fromCharCodes(runes.take(maxRunes));
  }

  String _deriveConversationTitle(
    String text,
    List<UserMessageAttachmentInput> attachments,
  ) {
    final normalized = _flattenWhitespace(text);
    if (normalized.isNotEmpty) return _truncateRunes(normalized, 24);
    if (attachments.isNotEmpty) {
      final firstName = _flattenWhitespace(attachments.first.name);
      if (firstName.isNotEmpty) {
        return _truncateRunes('附件：$firstName', 24);
      }
    }
    return '新对话';
  }

  String _derivePreviewText() {
    for (var i = _messages.length - 1; i >= 0; i--) {
      final message = _messages[i];
      final visibleUser =
          message.role == AgentMessageRole.user &&
          (message.displayKind == AgentMessageDisplayKind.userPrompt ||
              _isRealUserPrompt(message));
      final visibleAssistant =
          message.role == AgentMessageRole.assistant &&
          (message.displayKind == AgentMessageDisplayKind.assistantText ||
              message.displayKind == null);
      if (!visibleUser && !visibleAssistant) continue;
      final normalized = _flattenWhitespace(message.text);
      if (normalized.isNotEmpty) return _truncateRunes(normalized, 80);
    }
    return '';
  }

  int _countUserTurns() {
    var count = 0;
    for (final message in _messages) {
      if (message.role == AgentMessageRole.user &&
          (message.displayKind == AgentMessageDisplayKind.userPrompt ||
              _isRealUserPrompt(message))) {
        count++;
      }
    }
    return count;
  }

  bool _hasCompressedHistory() =>
      _compressedMessageCount > 0 && (_contextSummary?.isNotEmpty ?? false);

  Map<String, List<AgentPersistedTurnAttachment>> _serializeTurnAttachments() {
    final result = <String, List<AgentPersistedTurnAttachment>>{};
    for (final entry in _turnAttachmentSummaries.entries) {
      if (entry.value.isEmpty) continue;
      result[entry.key] = [
        for (final item in entry.value)
          AgentPersistedTurnAttachment(
            id: item.id,
            name: item.name,
            mimeType: item.mimeType,
            sizeBytes: item.sizeBytes,
            usages: [for (final usage in item.usages) usage.name],
            assetCategory: item.assetCategory,
            targetBeatHint: item.targetBeatHint,
          ),
      ];
    }
    return result;
  }

  Map<String, List<AgentUserAttachmentSummary>> _hydrateTurnAttachments(
    Map<String, List<AgentPersistedTurnAttachment>> persisted,
    List<AgentChatMessage> messages,
  ) {
    final imagesByTurn = <String, List<AgentImageAttachment>>{};
    for (final message in messages) {
      final turnId = message.turnId;
      if (turnId == null ||
          message.role != AgentMessageRole.user ||
          message.displayKind != AgentMessageDisplayKind.userPrompt ||
          message.images.isEmpty) {
        continue;
      }
      (imagesByTurn[turnId] ??= []).addAll(message.images);
    }
    final result = <String, List<AgentUserAttachmentSummary>>{};
    for (final entry in persisted.entries) {
      final images = imagesByTurn[entry.key] ?? const <AgentImageAttachment>[];
      final restored = <AgentUserAttachmentSummary>[];
      for (final item in entry.value) {
        Uint8List? thumbnail;
        if (item.mimeType.startsWith('image/')) {
          for (final image in images) {
            if (image.label == item.name) {
              thumbnail = image.bytes;
              break;
            }
          }
        }
        final usages = <UserAttachmentUsage>{};
        for (final name in item.usages) {
          for (final value in UserAttachmentUsage.values) {
            if (value.name == name) {
              usages.add(value);
              break;
            }
          }
        }
        restored.add(
          AgentUserAttachmentSummary(
            id: item.id,
            name: item.name,
            mimeType: item.mimeType,
            sizeBytes: item.sizeBytes,
            usages: Set.unmodifiable(usages),
            assetCategory: item.assetCategory,
            targetBeatHint: item.targetBeatHint,
            thumbnailBytes: thumbnail,
          ),
        );
      }
      if (restored.isNotEmpty) result[entry.key] = restored;
    }
    return result;
  }

  Future<void> _persistActiveConversation({
    bool touchUpdatedAt = true,
    bool stripPreviewFrames = false,
  }) async {
    final conversationId = _activeConversationId;
    if (conversationId == null) return;
    const strippedNote = '\n历史试播帧的图片已移除，保留帧号和文字摘要。';
    final serializedMessages = <Map<String, Object?>>[];
    for (final message in _messages) {
      if (stripPreviewFrames &&
          message.displayKind == AgentMessageDisplayKind.previewFeedback &&
          message.images.isNotEmpty) {
        final nextText = message.text.contains(strippedNote)
            ? message.text
            : '${message.text}$strippedNote';
        serializedMessages.add(
          AgentChatMessage.user(
            nextText,
            displayKind: message.displayKind,
            turnId: message.turnId,
          ).toJson(),
        );
      } else {
        serializedMessages.add(message.toJson());
      }
    }
    final now = DateTime.now();
    final existing = _activeConversationSummary;
    final createdAt = existing?.createdAt ?? now;
    final updatedAt = touchUpdatedAt ? now : (existing?.updatedAt ?? now);
    final isCustomTitle = existing?.isCustomTitle ?? false;
    final title = (existing != null && existing.title.isNotEmpty)
        ? existing.title
        : '新对话';
    // 仅在产生真实新消息/压缩时推进 lastProjectRevision；封存或重命名保留原版本，
    // 避免用户仅查看旧对话后切走就把跨版本续聊提示静默消掉。
    final lastProjectRevision = touchUpdatedAt
        ? workspace.revision
        : (existing?.lastProjectRevision ?? workspace.revision);
    final summary = AgentConversationSummary(
      id: conversationId,
      title: title,
      isCustomTitle: isCustomTitle,
      createdAt: createdAt,
      updatedAt: updatedAt,
      messageCount: _messages.length,
      turnCount: _countUserTurns(),
      previewText: _derivePreviewText(),
      hasCompressedHistory: _hasCompressedHistory(),
      lastProjectRevision: lastProjectRevision,
    );
    _activeConversationSummary = summary;
    final data = AgentConversationData(
      conversationId: conversationId,
      summary: summary,
      messages: serializedMessages,
      contextSummary: _contextSummary,
      compressedMessageCount: _compressedMessageCount,
      turnAttachments: _serializeTurnAttachments(),
    );
    try {
      await sessionStore.writeConversation(workspace.projectId, data);
      if (conversationId != _activeConversationId ||
          !identical(summary, _activeConversationSummary)) {
        return;
      }
      await workspace.upsertConversationSummary(summary, setActive: true);
    } catch (_) {
      // 持久化失败不应中断当前对话，但不会伪造成功状态。
    }
  }

  int _activeTurnUserIndex(List<AgentChatMessage> messages) {
    final activeTurnId = _currentTurnId;
    if (activeTurnId == null) return -1;
    for (var index = messages.length - 1; index >= 0; index--) {
      final message = messages[index];
      if (message.turnId == activeTurnId && _isRealUserPrompt(message)) {
        return index;
      }
    }
    return -1;
  }

  /// 真实的用户发言才进入压缩摘要；排除系统提示、试播回传与旧持久化残留。
  bool _isRealUserPrompt(AgentChatMessage message) {
    if (message.role != AgentMessageRole.user) return false;
    if (message.text.trim().isEmpty) return false;
    if (message.displayKind == AgentMessageDisplayKind.userPrompt) return true;
    if (message.displayKind != null) return false;
    // 兼容旧持久化消息未记录 displayKind 的情况，自动试播回传不算用户发言。
    return !message.text.trim().startsWith('自动试播结果（reportId=');
  }

  int _estimateTextTokens(String text) {
    if (text.isEmpty) return 0;
    var ascii = 0;
    var nonAscii = 0;
    for (final rune in text.runes) {
      if (rune < 0x80) {
        ascii++;
      } else {
        nonAscii++;
      }
    }
    return (ascii * 0.3 + nonAscii).ceil();
  }

  int _estimateMessagesTokens(List<AgentChatMessage> messages) {
    var total = 0;
    for (final message in messages) {
      var tokens = 8 + message.images.length * 1000;
      tokens += _estimateTextTokens(message.text);
      for (final call in message.toolCalls) {
        tokens += _estimateTextTokens(jsonEncode(call.arguments));
      }
      total += tokens;
    }
    return total;
  }

  int _estimateContextTokens(
    AiSettings settings,
    List<AgentChatMessage> requestMessages,
  ) {
    final lastPrompt = _lastPromptTokens;
    if (lastPrompt != null &&
        _lastContextModelId == settings.chat.modelId &&
        _lastCompressedCountAtUsage == _compressedMessageCount &&
        _messagesCountAtLastUsage <= _messages.length) {
      return lastPrompt +
          _estimateMessagesTokens(_messages.sublist(_messagesCountAtLastUsage));
    }
    return _estimateMessagesTokens(requestMessages);
  }

  Future<void> _maybeCompressHistory(AiSettings settings) async {
    final requestMessages = _buildRequestMessages(settings);
    if (_estimateContextTokens(settings, requestMessages) >=
        settings.chat.compressTriggerTokens) {
      await compressHistory(keepRecent: 10);
    }
  }

  /// 生成仅用于模型请求的增量摘要；`_messages` 与持久化原文日志始终保持完整。
  Future<void> compressHistory({int keepRecent = 8}) async {
    var cut = _messages.length - keepRecent;
    // 切点必须前移到完整工具调用组的 assistant 之前，避免模型请求以孤立 tool 开头。
    while (cut > 0 &&
        cut < _messages.length &&
        _messages[cut].role == AgentMessageRole.tool) {
      cut--;
    }
    if (cut <= _compressedMessageCount || cut <= 0) return;
    final activeUserIndex = _activeTurnUserIndex(_messages);
    final older = <AgentChatMessage>[
      for (var i = _compressedMessageCount; i < cut; i++)
        if (i != activeUserIndex) _messages[i],
    ];
    final userTexts = <String>[];
    final assistantTexts = <String>[];
    final toolNames = <String>{};
    for (final message in older) {
      if (_isRealUserPrompt(message)) {
        userTexts.add(
          message.text.length > 120
              ? '${message.text.substring(0, 120)}…'
              : message.text,
        );
      } else if (message.role == AgentMessageRole.assistant &&
          message.text.trim().isNotEmpty) {
        final text = message.text.trim();
        assistantTexts.add(
          text.length > 160 ? '${text.substring(0, 160)}…' : text,
        );
      } else if (message.role == AgentMessageRole.tool) {
        if (message.toolName != null) toolNames.add(message.toolName!);
      }
    }
    final sentences = [
      for (final entry in workspace.originalSentences)
        '${entry.id}: ${entry.text}',
    ];
    final buffer = StringBuffer()..writeln('【历史压缩摘要】已压缩 $cut 条早期消息。');
    final previous = _contextSummary?.trim();
    if (previous != null && previous.isNotEmpty) {
      final body = previous
          .replaceFirst(RegExp(r'^【历史压缩摘要】[^\n]*\n?'), '')
          .trim();
      if (body.isNotEmpty) {
        buffer.writeln(
          '此前摘要：${body.length > 600 ? '${body.substring(0, 600)}…' : body}',
        );
      }
    }
    if (userTexts.isNotEmpty) {
      buffer.writeln('用户发言：${userTexts.join(' | ')}');
    }
    if (assistantTexts.isNotEmpty) {
      buffer.writeln('助手结论：${assistantTexts.join(' | ')}');
    }
    if (toolNames.isNotEmpty) {
      buffer.writeln('涉及工具：${toolNames.join(', ')}');
    }
    if (sentences.isNotEmpty) {
      buffer.writeln('[保留原句索引] ${sentences.join(' ; ')}');
    }
    _contextSummary = buffer.toString().trim();
    _compressedMessageCount = cut;
    _lastPromptTokens = null;
    await _persistActiveConversation();
    notifyListeners();
  }

  void _handlePartialText(int generation, String text) {
    if (!_isActive(generation) || text == _streamingAssistantText) return;
    _streamingAssistantText = text;
    final now = DateTime.now();
    final last = _lastStreamNotifyAt;
    if (last == null || now.difference(last) >= _streamNotifyInterval) {
      _streamNotifyTimer?.cancel();
      _streamNotifyTimer = null;
      _lastStreamNotifyAt = now;
      notifyListeners();
      return;
    }
    _streamNotifyTimer ??= Timer(_streamNotifyInterval, () {
      _streamNotifyTimer = null;
      if (!_isActive(generation)) return;
      _lastStreamNotifyAt = DateTime.now();
      notifyListeners();
    });
  }

  void _cancelStreamNotifyTimer() {
    _streamNotifyTimer?.cancel();
    _streamNotifyTimer = null;
    _lastStreamNotifyAt = null;
  }

  void _clearTransientRunUi() {
    _cancelStreamNotifyTimer();
    _streamingAssistantText = '';
    _activeToolName = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelStreamNotifyTimer();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // 小工具
  // ---------------------------------------------------------------------------

  String? _str(Object? value) =>
      value is String && value.trim().isNotEmpty ? value.trim() : null;

  double? _num(Object? value) =>
      value is num ? value.toDouble() : double.tryParse('${value ?? ''}');

  int? _int(Object? value) =>
      value is num && value.isFinite && value == value.truncate()
      ? value.toInt()
      : null;

  static List<Map<String, Object?>> _patchOperationRules() {
    const position = ['before', 'after', 'index'];
    const temp = ['tempRef', 'refKey'];
    const target = ['ref', 'commandRef'];
    return [
      _patchRule(
        'set_metadata',
        ['title', 'args'],
        oneOfFields: ['title', 'args'],
      ),
      _patchRule('insert_scene', [
        'title',
        'beatTitle',
        'beatTempRef',
        ...position,
        ...temp,
      ]),
      _patchRule(
        'insert_beat',
        ['sceneRef', 'title', 'beatTitle', ...position, ...temp],
        required: ['sceneRef'],
      ),
      _patchRule(
        'insert_commands',
        ['beatRef', 'commands', 'tempRef', 'tempRefs', ...position],
        required: ['commands'],
        oneOfFields: ['beatRef', 'before', 'after'],
      ),
      _patchRule('update_args', [
        ...target,
        'args',
        'unset',
      ], oneOfFields: target),
      _patchRule(
        'replace_command',
        [...target, 'name', 'tag', 'args'],
        oneOfFields: target,
        anotherGroup: ['name', 'tag'],
      ),
      _patchRule(
        'replace_raw',
        [...target, 'raw'],
        required: ['raw'],
        oneOfFields: target,
      ),
      for (final op in ['move', 'duplicate'])
        _patchRule(
          op,
          ['ref', 'parent', 'sceneRef', 'beatRef', ...position, ...temp],
          required: ['ref'],
        ),
      _patchRule('remove', ['ref'], required: ['ref']),
      _patchRule(
        'set_marker',
        ['ref', 'marker', 'color', 'note'],
        required: ['ref'],
      ),
      _patchRule(
        'import_script',
        ['script', 'title', 'splitMode', 'split', 'tempRef', 'tempRefs'],
        required: ['script'],
      ),
      _patchRule(
        'insert_dialogues',
        ['beatRef', 'lines', 'text', 'speaker', 'mode', ...position],
        required: ['beatRef'],
        oneOfFields: ['lines', 'text'],
      ),
      _patchRule(
        'attach_asset',
        ['name', 'key', 'assetRef', 'base64', 'data'],
        required: ['name'],
        oneOfFields: ['key', 'assetRef', 'base64', 'data'],
      ),
      _patchRule(
        'replace_asset',
        [
          'key',
          'oldKey',
          'newKey',
          'newAssetRef',
          'assetRef',
          'base64',
          'data',
          'name',
          'type',
          'modifySource',
          'scopeRef',
          'sceneRef',
          'beatRef',
        ],
        oneOfFields: ['key', 'oldKey'],
        anotherGroup: ['newKey', 'newAssetRef', 'assetRef', 'base64', 'data'],
      ),
      _patchRule('rename_asset', ['key', 'name'], required: ['key', 'name']),
      _patchRule(
        'rename',
        ['ref', 'sceneRef', 'beatRef', 'title'],
        required: ['title'],
        oneOfFields: ['ref', 'sceneRef', 'beatRef'],
      ),
    ];
  }

  static Map<String, Object?> _patchRule(
    String op,
    List<String> fields, {
    List<String> required = const [],
    List<String> oneOfFields = const [],
    List<String> anotherGroup = const [],
  }) => {
    'if': {
      'properties': {
        'op': {'const': op},
      },
    },
    'then': {
      'properties': {'op': true, for (final field in fields) field: true},
      'additionalProperties': false,
      if (required.isNotEmpty) 'required': required,
      if (oneOfFields.isNotEmpty || anotherGroup.isNotEmpty)
        'allOf': [
          for (final alternatives in [oneOfFields, anotherGroup])
            if (alternatives.isNotEmpty)
              {
                'anyOf': [
                  for (final field in alternatives)
                    {
                      'required': [field],
                    },
                ],
              },
        ],
    },
  };

  Map<String, Object?>? _patchExample(Object? op) => switch (op) {
    'set_metadata' => {'op': op, 'title': '作品名'},
    'insert_commands' => {
      'op': op,
      'beatRef': 'b2',
      'commands': [
        {
          'tag': 'dialogue',
          'args': {'text': '台词'},
        },
      ],
    },
    'insert_beat' => {'op': op, 'sceneRef': 's1', 'title': '分镜名'},
    'insert_scene' => {'op': op, 'title': '幕名'},
    'update_args' => {
      'op': op,
      'commandRef': 'c3',
      'args': {'text': '新台词'},
    },
    'replace_command' => {
      'op': op,
      'commandRef': 'c3',
      'tag': 'dialogue',
      'args': {'text': '新台词'},
    },
    'replace_raw' => {'op': op, 'commandRef': 'c3', 'raw': '[Dialog]'},
    'move' || 'duplicate' => {'op': op, 'ref': 'c3', 'after': 'c4'},
    'remove' => {'op': op, 'ref': 'c3'},
    'set_marker' => {'op': op, 'ref': 'b2', 'color': 'cyan'},
    'import_script' => {'op': op, 'script': '[name="旁白"] 远处亮起了灯。'},
    'insert_dialogues' => {
      'op': op,
      'beatRef': 'b2',
      'lines': ['一行台词'],
    },
    'attach_asset' => {'op': op, 'name': '背景.png', 'assetRef': 'local_素材键'},
    'replace_asset' => {
      'op': op,
      'oldKey': 'local_原素材键',
      'newAssetRef': 'local_新素材键',
    },
    'rename_asset' => {'op': op, 'key': 'local_素材键', 'name': '新的素材名.png'},
    'rename' => {'op': op, 'ref': 'b2', 'title': '分镜名'},
    _ => null,
  };

  String _toolError(String code, String message) =>
      jsonEncode({'ok': false, 'code': code, 'message': message});
}

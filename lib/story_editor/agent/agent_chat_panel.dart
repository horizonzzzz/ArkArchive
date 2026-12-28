import 'dart:async';

import 'package:arknights_story_player/app/theme/ak_control_theme.dart';
import 'package:arknights_story_player/app/theme/components/components.dart';
import 'package:arknights_story_player/app/theme/tokens/tokens.dart';
import 'package:arknights_story_player/story_editor/agent/agent_markdown.dart';
import 'package:arknights_story_player/story_editor/agent/attachment_usage_proposal_card.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/agent/image_proposal_card.dart';
import 'package:arknights_story_player/story_editor/agent/sprite_matting_dialog.dart';
import 'package:arknights_story_player/story_editor/shared/editor_refs.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// 用户附件在一条消息中可授予的用途。
enum AttachmentUsage {
  understandingReference,
  imageReference,
  addToProject;

  String get label => switch (this) {
    understandingReference => '理解参考',
    imageReference => '生图参考',
    addToProject => '加入作品',
  };
}

/// 附件拟归类到的作品素材类别。
enum AgentAssetCategory {
  scene,
  character,
  prop,
  other;

  String get label => switch (this) {
    scene => '场景',
    character => '人物',
    prop => '道具',
    other => '其他',
  };
}

/// 用户附件草案（尚未发送）。
class AgentAttachmentDraft {
  const AgentAttachmentDraft({
    required this.id,
    required this.fileName,
    required this.sizeBytes,
    this.usages = const {AttachmentUsage.understandingReference},
    this.assetCategory,
    this.targetBeatHint,
    this.mimeType,
    this.bytes,
    this.thumbnailBytes,
  });

  final String id;
  final String fileName;
  final int sizeBytes;
  final Set<AttachmentUsage> usages;
  final AgentAssetCategory? assetCategory;
  final String? targetBeatHint;
  final String? mimeType;
  final Uint8List? bytes;
  final Uint8List? thumbnailBytes;

  AgentAttachmentDraft copyWith({
    Set<AttachmentUsage>? usages,
    AgentAssetCategory? assetCategory,
    String? targetBeatHint,
    String? mimeType,
    Uint8List? bytes,
    Uint8List? thumbnailBytes,
  }) => AgentAttachmentDraft(
    id: id,
    fileName: fileName,
    sizeBytes: sizeBytes,
    usages: usages ?? this.usages,
    assetCategory: assetCategory ?? this.assetCategory,
    targetBeatHint: targetBeatHint ?? this.targetBeatHint,
    mimeType: mimeType ?? this.mimeType,
    bytes: bytes ?? this.bytes,
    thumbnailBytes: thumbnailBytes ?? this.thumbnailBytes,
  );
}

/// 折叠式执行活动条中单个步骤的状态。
enum AgentActivityStepStatus { running, done, warning, failed }

/// 执行活动步骤（面向用户的中文标签，可附带脱敏 JSON 与帧截图）。
class AgentActivityStep {
  const AgentActivityStep({
    required this.id,
    required this.label,
    this.status = AgentActivityStepStatus.done,
    this.detailJson,
    this.durationMs,
    this.frameBytes,
    this.frameTimecode,
  });

  final String id;
  final String label;
  final AgentActivityStepStatus status;
  final String? detailJson;
  final int? durationMs;
  final Uint8List? frameBytes;
  final String? frameTimecode;
}

/// 一轮执行活动分组：默认折叠为单行摘要，展开后显示中文步骤列表。
class AgentActivityGroup {
  const AgentActivityGroup({
    required this.id,
    required this.summary,
    required this.steps,
    this.isRunning = false,
    this.hasWarning = false,
    this.durationMs,
    this.previewFrames = const [],
  });

  final String id;
  final String summary;
  final List<AgentActivityStep> steps;
  final bool isRunning;
  final bool hasWarning;
  final int? durationMs;
  final List<({String frameId, String timecode, Uint8List bytes})>
  previewFrames;
}

/// 附件用途升级确认卡的展示数据（避免面板直接依赖控制器类型）。
class AgentAttachmentUsageProposalView {
  const AgentAttachmentUsageProposalView({
    required this.proposalId,
    required this.fileName,
    required this.mimeType,
    this.thumbnailBytes,
    this.targetBeatRef,
    this.assetCategory,
    this.reason,
    this.statusLabel,
    this.isPending = true,
  });

  final String proposalId;
  final String fileName;
  final String mimeType;
  final Uint8List? thumbnailBytes;
  final String? targetBeatRef;
  final String? assetCategory;
  final String? reason;
  final String? statusLabel;
  final bool isPending;
}

/// 附件用途升级确认卡的动作容器。
class AgentAttachmentUsageActions {
  const AgentAttachmentUsageActions({this.onAccept, this.onReject});

  final VoidCallback? onAccept;
  final VoidCallback? onReject;
}

/// 约束清单条目类型。
enum AgentShotChecklistKind {
  hardRequirement,
  preference,
  inference;

  String get label => switch (this) {
    hardRequirement => '硬要求',
    preference => '偏好',
    inference => '推断',
  };
}

/// 分镜与约束清单条目。
class AgentShotChecklistItem {
  const AgentShotChecklistItem({
    required this.id,
    required this.label,
    required this.kind,
    this.completed = false,
  });

  final String id;
  final String label;
  final AgentShotChecklistKind kind;
  final bool completed;
}

/// 对话消息展示模型。
enum AgentChatRole {
  user,
  assistant,
  system;

  String get label => switch (this) {
    user => '用户',
    assistant => '助手',
    system => '系统',
  };
}

class AgentChatMessageView {
  const AgentChatMessageView({
    required this.id,
    required this.role,
    required this.body,
    this.attachments = const [],
    this.toolSummary,
    this.previewTimecode,
    this.previewFrameNote,
    this.previewFrameBytes,
    this.proposal,
    this.proposalImages = const [],
    this.proposalFailure,
    this.proposalDownloadHost,
    this.activityGroup,
    this.attachmentUsageProposal,
  });

  final String id;
  final AgentChatRole role;
  final String body;
  final List<AgentAttachmentDraft> attachments;
  final String? toolSummary;
  final String? previewTimecode;
  final String? previewFrameNote;
  final Uint8List? previewFrameBytes;
  final ImageProposal? proposal;
  final List<GeneratedImage> proposalImages;
  final ImageGenFailure? proposalFailure;
  final String? proposalDownloadHost;
  final AgentActivityGroup? activityGroup;
  final AgentAttachmentUsageProposalView? attachmentUsageProposal;
}

/// 旧版交付摘要展示模型（轻量摘要条仍兼容展示）。
class AgentDeliverySummary {
  const AgentDeliverySummary({
    required this.versionLabel,
    required this.statusLabel,
    this.warnings = const [],
    this.visuallyVerified = false,
    this.manualReviewNote,
  });

  final String versionLabel;
  final String statusLabel;
  final List<String> warnings;
  final bool visuallyVerified;
  final String? manualReviewNote;
}

/// 轻量「本轮变更摘要」条数据模型。
class AgentTurnChangeSummary {
  const AgentTurnChangeSummary({
    required this.turnId,
    required this.patchCount,
    required this.summary,
    this.statusLabel,
    this.warnings = const [],
    this.visuallyVerified = false,
    this.manualReviewNote,
  });

  final String turnId;
  final int patchCount;
  final String summary;
  final String? statusLabel;
  final List<String> warnings;
  final bool visuallyVerified;
  final String? manualReviewNote;
}

/// 内嵌生图提议卡片所需的动作集合，由集成层绑定到控制器。
class AgentProposalActions {
  const AgentProposalActions({
    this.onUpdateProposal,
    this.onAddReference,
    this.onRemoveReference,
    this.onConfirm,
    this.onTextOnly,
    this.onUseExistingAsset,
    this.onSkip,
    this.onCancel,
    this.onReEdit,
    this.onRetryDownload,
    this.onAbandon,
    this.onRegenerate,
    this.onApplyToBeat,
    this.onDiscard,
    this.onMattingApplied,
  });

  final ImageProposalUpdateCallback? onUpdateProposal;
  final VoidCallback? onAddReference;
  final ValueChanged<String>? onRemoveReference;
  final VoidCallback? onConfirm;
  final VoidCallback? onTextOnly;
  final VoidCallback? onUseExistingAsset;
  final VoidCallback? onSkip;
  final VoidCallback? onCancel;
  final VoidCallback? onReEdit;
  final VoidCallback? onRetryDownload;
  final VoidCallback? onAbandon;
  final VoidCallback? onRegenerate;
  final ValueChanged<GeneratedImage>? onApplyToBeat;
  final VoidCallback? onDiscard;
  final void Function(GeneratedImage image, SpriteMattingResult result)?
  onMattingApplied;
}

/// 对话输入区底栏的快捷模型切换项。
class AgentModelSwitchOption {
  const AgentModelSwitchOption({
    required this.value,
    required this.providerId,
    required this.providerLabel,
    required this.modelId,
    required this.modelLabel,
    this.protocolLabel,
    this.supportsVision = true,
    this.hasApiKey = true,
  });

  final String value;
  final String providerId;
  final String providerLabel;
  final String modelId;
  final String modelLabel;
  final String? protocolLabel;
  final bool supportsVision;
  final bool hasApiKey;
}

/// 内置 Agent 对话面板（纯展示与回调，不直接依赖控制器实现）。
class AgentChatPanel extends StatefulWidget {
  const AgentChatPanel({
    super.key,
    required this.workingCopyName,
    required this.writableScopeLabel,
    required this.onStop,
    this.activeContext,
    this.isRunning = false,
    this.isWorking,
    this.statusLabel,
    this.checklist = const [],
    this.checklistExpanded = false,
    this.onChecklistExpansionChanged,
    this.checklistInitiallyExpanded = false,
    this.messages = const [],
    this.proposalActions = const AgentProposalActions(),
    this.deliverySummary,
    this.turnSummary,
    this.draftAttachments = const [],
    this.maxAttachments = 6,
    this.onAddAttachment,
    this.onRemoveAttachment,
    this.onUpdateAttachmentUsages,
    this.onSend,
    this.onPlay,
    this.onCompareBeforeAfter,
    this.onLocateIssue,
    this.onLocateChanges,
    this.onUndoTurn,
    this.onRestoreSnapshot,
    this.onMergeToOriginal,
    this.onSaveAsNew,
    this.onDiscardCopy,
    this.onClearError,
    this.errorBanner,
    this.onLinkTap,
    this.showHeader = false,
    this.showContextChip = false,
    this.attachmentUsageActions = const AgentAttachmentUsageActions(),
    this.isCompact,
    this.reasoningEfforts = const [],
    this.reasoningEffort,
    this.onReasoningEffortChanged,
    this.modelSwitchOptions = const <AgentModelSwitchOption>[],
    this.activeModelSwitchValue,
    this.onModelSwitchSelected,
    this.onManageModels,
    this.modelSwitchNotice,
  });

  final String workingCopyName;
  final String writableScopeLabel;
  final EditorActiveContext? activeContext;
  final bool isRunning;

  /// 是否显示模型运行中动效；省略时沿用 [isRunning]，便于区分「等待确认」暂停态。
  final bool? isWorking;
  final String? statusLabel;
  final VoidCallback onStop;
  final List<AgentShotChecklistItem> checklist;
  final bool checklistExpanded;
  final ValueChanged<bool>? onChecklistExpansionChanged;

  /// 旧版参数，保留用于向后兼容；与 [checklistExpanded] 任一为 true 即展开。
  final bool checklistInitiallyExpanded;
  final List<AgentChatMessageView> messages;
  final AgentProposalActions proposalActions;
  final AgentDeliverySummary? deliverySummary;
  final AgentTurnChangeSummary? turnSummary;
  final List<AgentAttachmentDraft> draftAttachments;
  final int maxAttachments;
  final VoidCallback? onAddAttachment;
  final ValueChanged<String>? onRemoveAttachment;
  final void Function(String id, Set<AttachmentUsage> usages)?
  onUpdateAttachmentUsages;
  final void Function(String text, List<AgentAttachmentDraft> attachments)?
  onSend;
  final VoidCallback? onPlay;
  final VoidCallback? onCompareBeforeAfter;
  final VoidCallback? onLocateIssue;
  final VoidCallback? onLocateChanges;
  final VoidCallback? onUndoTurn;
  final VoidCallback? onRestoreSnapshot;
  final VoidCallback? onMergeToOriginal;
  final VoidCallback? onSaveAsNew;
  final VoidCallback? onDiscardCopy;
  final VoidCallback? onClearError;
  final String? errorBanner;
  final void Function(String label, String url)? onLinkTap;
  final bool showHeader;

  /// 默认不展示，避免把 `◎ s1 / b2 · 0:00` 这类内部引用直接暴露给用户。
  final bool showContextChip;
  final AgentAttachmentUsageActions attachmentUsageActions;
  final bool? isCompact;

  /// 可选的思考强度候选值；为空时不渲染快捷切换器。
  final List<String> reasoningEfforts;

  /// 当前思考强度；`null` 或空串表示自动（不传该参数）。
  final String? reasoningEffort;
  final ValueChanged<String>? onReasoningEffortChanged;

  /// 可选的快捷模型切换项；为空时不渲染切换器。
  final List<AgentModelSwitchOption> modelSwitchOptions;

  /// 当前选中的快捷模型项对应的 [AgentModelSwitchOption.value]。
  final String? activeModelSwitchValue;
  final ValueChanged<AgentModelSwitchOption>? onModelSwitchSelected;

  /// 菜单末尾「管理模型配置…」入口；为空时不渲染该入口。
  final VoidCallback? onManageModels;

  /// 非空时在输入卡片正上方展示纯文本模型降级提示。
  final String? modelSwitchNotice;

  @override
  State<AgentChatPanel> createState() => _AgentChatPanelState();
}

class _AgentChatPanelState extends State<AgentChatPanel> {
  final TextEditingController _inputCtrl = TextEditingController();
  final FocusNode _inputFocus = FocusNode();
  final ScrollController _scroll = ScrollController();

  bool _inputFocused = false;
  bool _contextDismissed = false;
  bool _stickToBottom = true;
  bool _justSent = false;
  bool _summaryWarningsExpanded = false;
  String? _dismissedSummaryKey;

  String? _currentSummaryKey() {
    final turn = widget.turnSummary;
    if (turn != null) {
      return 'turn:${turn.turnId}:${turn.patchCount}:${turn.summary}';
    }
    final legacy = widget.deliverySummary;
    if (legacy != null) {
      return 'delivery:${legacy.versionLabel}:${legacy.statusLabel}:${legacy.manualReviewNote ?? ''}';
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _inputFocus.addListener(_onInputFocusChanged);
    _scroll.addListener(_onScroll);
  }

  bool get _isWorking => widget.isWorking ?? widget.isRunning;

  @override
  void didUpdateWidget(AgentChatPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_contextSignature(widget.activeContext) !=
        _contextSignature(oldWidget.activeContext)) {
      _contextDismissed = false;
    }
    if (widget.turnSummary?.turnId != oldWidget.turnSummary?.turnId) {
      _summaryWarningsExpanded = false;
    }
    final summaryKey = _currentSummaryKey();
    if (_dismissedSummaryKey != null && _dismissedSummaryKey != summaryKey) {
      _dismissedSummaryKey = null;
    }
    final oldWorking = oldWidget.isWorking ?? oldWidget.isRunning;
    final startedWorking = _isWorking && !oldWorking;
    final oldLast = oldWidget.messages.isEmpty
        ? null
        : oldWidget.messages.last.id;
    final newLast = widget.messages.isEmpty ? null : widget.messages.last.id;
    final lastBodyChanged =
        newLast != null &&
        newLast == oldLast &&
        widget.messages.last.body != oldWidget.messages.last.body;
    final hasNewMessage =
        widget.messages.length > oldWidget.messages.length ||
        (newLast != null && newLast != oldLast) ||
        lastBodyChanged;
    if ((hasNewMessage || startedWorking) && (_stickToBottom || _justSent)) {
      _justSent = false;
      _scrollToBottomSoon();
    }
  }

  @override
  void dispose() {
    _inputFocus.removeListener(_onInputFocusChanged);
    _scroll.removeListener(_onScroll);
    _inputFocus.dispose();
    _inputCtrl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onInputFocusChanged() {
    if (mounted && _inputFocused != _inputFocus.hasFocus) {
      setState(() => _inputFocused = _inputFocus.hasFocus);
    }
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    _stickToBottom = position.maxScrollExtent - position.pixels <= 80;
  }

  void _scrollToBottomSoon() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
      _stickToBottom = true;
    });
  }

  String _contextSignature(EditorActiveContext? ctx) {
    if (ctx == null) return '';
    return '${ctx.sceneRef}|${ctx.beatRef}|${ctx.playheadTimeMs}|'
        '${ctx.commandRefs.join(',')}';
  }

  bool get _overLimit => widget.draftAttachments.length > widget.maxAttachments;

  bool get _canSend =>
      !widget.isRunning &&
      !_overLimit &&
      (_inputCtrl.text.trim().isNotEmpty ||
          widget.draftAttachments.isNotEmpty) &&
      widget.onSend != null;

  static bool get _isMobilePlatform =>
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  void _send() {
    if (!_canSend) return;
    final text = _inputCtrl.text.trim();
    widget.onSend?.call(text, List.unmodifiable(widget.draftAttachments));
    _inputCtrl.clear();
    _justSent = true;
    _scrollToBottomSoon();
    setState(() {});
  }

  void _insertNewline() {
    final value = _inputCtrl.value;
    final selection = value.selection;
    final text = value.text;
    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    final next = text.replaceRange(start, end, '\n');
    _inputCtrl.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: start + 1),
    );
    setState(() {});
  }

  KeyEventResult _handlePanelKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        widget.isRunning) {
      widget.onStop();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _handleInputKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    if (_isMobilePlatform) return KeyEventResult.ignored;
    // IME 组合输入期间回车用于上屏候选词，绝不当作发送或换行。
    if (!_inputCtrl.value.composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isShiftPressed) {
      _insertNewline();
      return KeyEventResult.handled;
    }
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    if (_canSend) _send();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _handlePanelKeyEvent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.showHeader) _buildHeader(context),
          Expanded(
            child: SingleChildScrollView(
              controller: _scroll,
              padding: const EdgeInsets.all(AkSpacing.s3),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.checklist.isNotEmpty) ...[
                    _buildChecklist(context),
                    const SizedBox(height: AkSpacing.s2),
                  ],
                  ..._buildMessages(context),
                  if (_isWorking) ...[
                    const SizedBox(height: AkSpacing.s2),
                    _AgentWorkingBanner(
                      key: const Key('agent-working-banner'),
                      label: _workingBannerLabel(),
                    ),
                  ],
                  if ((widget.turnSummary != null ||
                          widget.deliverySummary != null) &&
                      _dismissedSummaryKey != _currentSummaryKey()) ...[
                    const SizedBox(height: AkSpacing.s3),
                    _buildSummaryCard(context),
                  ],
                ],
              ),
            ),
          ),
          if (widget.errorBanner != null &&
              widget.errorBanner!.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AkSpacing.s3,
                AkSpacing.s2,
                AkSpacing.s3,
                0,
              ),
              child: AkNotice(
                key: const Key('agent-chat-error'),
                text: widget.errorBanner!,
                tone: AkNoticeTone.danger,
                icon: Icons.error_outline,
                trailing: widget.onClearError == null
                    ? null
                    : AkIconButton(
                        key: const Key('agent-chat-error-clear'),
                        icon: Icons.close,
                        size: AkControlSize.xs,
                        iconSize: 14,
                        tooltip: '关闭错误提示',
                        onPressed: widget.onClearError,
                      ),
              ),
            ),
          if (widget.modelSwitchNotice != null &&
              widget.modelSwitchNotice!.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AkSpacing.s3,
                AkSpacing.s2,
                AkSpacing.s3,
                0,
              ),
              child: AkNotice(
                key: const Key('agent-chat-model-switch-notice'),
                text: widget.modelSwitchNotice!.trim(),
                tone: AkNoticeTone.warning,
                icon: Icons.visibility_off_outlined,
              ),
            ),
          _buildComposer(context),
        ],
      ),
    );
  }

  Color _headerDotColor(AkSemantic c) {
    if (widget.isRunning) return c.accent;
    if (widget.errorBanner != null && widget.errorBanner!.trim().isNotEmpty) {
      return c.danger;
    }
    return c.fgMuted;
  }

  String _workingBannerLabel() {
    final raw = widget.statusLabel?.trim();
    if (raw == null || raw.isEmpty || raw == '空闲' || raw == '运行中') {
      return '正在处理中';
    }
    return raw;
  }

  Widget _buildHeader(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final label = widget.statusLabel ?? (widget.isRunning ? '运行中' : '空闲');
    return Container(
      key: const Key('agent-chat-header'),
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: AkSpacing.s3),
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Row(
        children: [
          AkPulseDot(color: _headerDotColor(c), size: 8, active: _isWorking),
          const SizedBox(width: AkSpacing.s2),
          Expanded(
            child: Text(
              widget.workingCopyName,
              key: const Key('agent-chat-working-copy'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: AkTypography.sans,
                color: c.fg,
                fontSize: AkTypography.base,
                fontWeight: FontWeight.w600,
                height: 1.2,
              ),
            ),
          ),
          const SizedBox(width: AkSpacing.s2),
          AkTag(
            label,
            tone: widget.isRunning ? AkTagTone.accent : AkTagTone.subtle,
          ),
        ],
      ),
    );
  }

  Widget _buildChecklist(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return AkAccordion(
      title: '分镜与约束清单',
      subtitle: '${widget.checklist.length} 项',
      initiallyExpanded:
          widget.checklistExpanded || widget.checklistInitiallyExpanded,
      onExpansionChanged: widget.onChecklistExpansionChanged,
      children: [
        for (final item in widget.checklist)
          Padding(
            padding: const EdgeInsets.only(bottom: AkSpacing.s1),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  item.completed
                      ? Icons.check_circle_outline
                      : Icons.radio_button_unchecked,
                  size: 15,
                  color: item.completed ? c.success : c.fgMuted,
                ),
                const SizedBox(width: AkSpacing.s1),
                AkTag(item.kind.label, tone: _checklistTone(item.kind)),
                const SizedBox(width: AkSpacing.s1),
                Expanded(
                  child: Text(
                    item.label,
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      color: item.completed ? c.fgSecondary : c.fg,
                      fontSize: AkTypography.sm,
                      height: 1.4,
                      decoration: item.completed
                          ? TextDecoration.lineThrough
                          : null,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  AkTagTone _checklistTone(AgentShotChecklistKind kind) => switch (kind) {
    AgentShotChecklistKind.hardRequirement => AkTagTone.dangerSoft,
    AgentShotChecklistKind.preference => AkTagTone.accentSoft,
    AgentShotChecklistKind.inference => AkTagTone.subtle,
  };

  List<Widget> _buildMessages(BuildContext context) {
    if (widget.messages.isEmpty) {
      return const [
        AkEmpty(
          icon: Icons.chat_bubble_outline,
          title: '还没有对话',
          message: '描述你想修改的分镜或剧情，助手会实时修改当前作品并支持撤回。',
        ),
      ];
    }
    return [
      for (var i = 0; i < widget.messages.length; i++) ...[
        if (i > 0) const SizedBox(height: AkSpacing.s2),
        _buildMessage(context, widget.messages[i]),
      ],
    ];
  }

  Widget _attachmentIcon(AkSemantic c, IconData icon) => SizedBox(
    width: 28,
    height: 28,
    child: Icon(icon, size: 16, color: c.fgMuted),
  );

  Widget _buildUserAttachment(BuildContext context, AgentAttachmentDraft a) {
    final c = AkControlTheme.colorsOf(context);
    final thumb = a.thumbnailBytes;
    return Container(
      key: Key('agent-message-attachment-${a.id}'),
      constraints: const BoxConstraints(maxWidth: 200),
      padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
      decoration: BoxDecoration(
        color: c.bgSurface2,
        border: Border.all(color: c.borderSubtle),
        borderRadius: AkRadius.none,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (thumb != null)
            SizedBox(
              width: 28,
              height: 28,
              child: Image.memory(
                thumb,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) =>
                    _attachmentIcon(c, Icons.image_outlined),
              ),
            )
          else
            _attachmentIcon(
              c,
              _isAudioAttachment(a) ? Icons.audiotrack : Icons.attach_file,
            ),
          const SizedBox(width: 6),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  a.fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.xs,
                    color: c.fg,
                    height: 1.25,
                  ),
                ),
                Text(
                  _formatBytes(a.sizeBytes),
                  maxLines: 1,
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.xs,
                    color: c.fgMuted,
                    height: 1.25,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMessage(BuildContext context, AgentChatMessageView msg) {
    final c = AkControlTheme.colorsOf(context);
    if (msg.role == AgentChatRole.user) {
      return Container(
        key: Key('agent-message-${msg.id}'),
        padding: const EdgeInsets.symmetric(
          horizontal: AkSpacing.s3,
          vertical: AkSpacing.s2,
        ),
        decoration: BoxDecoration(
          color: c.accentSubtle,
          border: Border.all(color: c.borderSubtle),
          borderRadius: AkRadius.none,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (msg.body.isNotEmpty)
              SelectableText(
                msg.body,
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  color: c.fg,
                  fontSize: AkTypography.md,
                  height: 1.5,
                ),
              ),
            if (msg.attachments.isNotEmpty) ...[
              const SizedBox(height: AkSpacing.s1),
              Wrap(
                spacing: AkSpacing.s1,
                runSpacing: AkSpacing.s1,
                children: [
                  for (final a in msg.attachments)
                    _buildUserAttachment(context, a),
                ],
              ),
            ],
          ],
        ),
      );
    }

    final isPlainSystem =
        msg.role == AgentChatRole.system &&
        msg.activityGroup == null &&
        msg.proposal == null &&
        msg.attachmentUsageProposal == null &&
        msg.previewTimecode == null &&
        msg.previewFrameNote == null &&
        msg.previewFrameBytes == null;
    if (isPlainSystem) {
      return Container(
        key: Key('agent-message-${msg.id}'),
        padding: const EdgeInsets.symmetric(
          horizontal: AkSpacing.s2,
          vertical: AkSpacing.s1,
        ),
        decoration: BoxDecoration(
          color: c.bgSurface2,
          border: Border(left: BorderSide(color: c.borderStrong, width: 2)),
          borderRadius: AkRadius.none,
        ),
        child: SelectableText(
          msg.body,
          style: TextStyle(
            fontFamily: AkTypography.sans,
            color: c.fgMuted,
            fontSize: AkTypography.sm,
            height: 1.45,
          ),
        ),
      );
    }

    final children = <Widget>[];
    if (msg.activityGroup != null) {
      children.add(_AgentActivityGroupView(group: msg.activityGroup!));
    }
    if (msg.body.isNotEmpty) {
      if (children.isNotEmpty) {
        children.add(const SizedBox(height: AkSpacing.s2));
      }
      if (msg.role == AgentChatRole.assistant) {
        children.add(
          AgentMarkdown(
            data: msg.body,
            baseStyle: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.md,
              color: c.fg,
              height: 1.55,
            ),
            onLinkTap: widget.onLinkTap,
          ),
        );
      } else {
        children.add(
          SelectableText(
            msg.body,
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.sm,
              color: c.fgSecondary,
              height: 1.5,
            ),
          ),
        );
      }
    }
    if (msg.toolSummary != null &&
        msg.toolSummary!.isNotEmpty &&
        msg.activityGroup == null) {
      if (children.isNotEmpty) {
        children.add(const SizedBox(height: AkSpacing.s1));
      }
      children.add(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(Icons.build_outlined, size: 11, color: c.fgMuted),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                msg.toolSummary!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.xs,
                  color: c.fgMuted,
                  height: 1.35,
                ),
              ),
            ),
          ],
        ),
      );
    }
    if (msg.previewTimecode != null ||
        msg.previewFrameNote != null ||
        msg.previewFrameBytes != null) {
      if (children.isNotEmpty) {
        children.add(const SizedBox(height: AkSpacing.s2));
      }
      children.add(_buildPreviewBox(context, msg));
    }
    if (msg.attachmentUsageProposal != null) {
      if (children.isNotEmpty) {
        children.add(const SizedBox(height: AkSpacing.s2));
      }
      final p = msg.attachmentUsageProposal!;
      children.add(
        AttachmentUsageProposalCard(
          key: Key('agent-usage-proposal-${p.proposalId}'),
          fileName: p.fileName,
          mimeType: p.mimeType,
          thumbnailBytes: p.thumbnailBytes,
          targetBeatRef: p.targetBeatRef,
          assetCategory: p.assetCategory,
          reason: p.reason,
          statusLabel: p.statusLabel,
          isPending: p.isPending,
          onAccept: widget.attachmentUsageActions.onAccept,
          onReject: widget.attachmentUsageActions.onReject,
        ),
      );
    }
    if (msg.proposal != null) {
      if (children.isNotEmpty) {
        children.add(const SizedBox(height: AkSpacing.s2));
      }
      children.add(
        ImageProposalCard(
          proposal: msg.proposal!,
          images: msg.proposalImages,
          failure: msg.proposalFailure,
          downloadHost: msg.proposalDownloadHost,
          onUpdateProposal: widget.proposalActions.onUpdateProposal,
          onAddReference: widget.proposalActions.onAddReference,
          onRemoveReference: widget.proposalActions.onRemoveReference,
          onConfirm: widget.proposalActions.onConfirm,
          onTextOnly: widget.proposalActions.onTextOnly,
          onUseExistingAsset: widget.proposalActions.onUseExistingAsset,
          onSkip: widget.proposalActions.onSkip,
          onCancel: widget.proposalActions.onCancel,
          onReEdit: widget.proposalActions.onReEdit,
          onRetryDownload: widget.proposalActions.onRetryDownload,
          onAbandon: widget.proposalActions.onAbandon,
          onRegenerate: widget.proposalActions.onRegenerate,
          onApplyToBeat: widget.proposalActions.onApplyToBeat,
          onDiscard: widget.proposalActions.onDiscard,
          onMattingApplied: widget.proposalActions.onMattingApplied,
        ),
      );
    }
    return Column(
      key: Key('agent-message-${msg.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  Widget _buildPreviewBox(BuildContext context, AgentChatMessageView msg) {
    final c = AkControlTheme.colorsOf(context);
    final frame = msg.previewFrameBytes;
    Widget frameWidget = Container(
      width: 48,
      height: 48,
      alignment: Alignment.center,
      color: c.bgInset,
      child: Icon(Icons.movie_outlined, size: 18, color: c.fgMuted),
    );
    if (frame != null) {
      frameWidget = Container(
        width: 48,
        height: 48,
        color: c.bgInset,
        child: Image.memory(
          frame,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) =>
              Icon(Icons.movie_outlined, color: c.fgMuted),
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.all(AkSpacing.s2),
      decoration: BoxDecoration(
        color: c.bgSurface2,
        border: Border.all(color: c.borderSubtle),
        borderRadius: AkRadius.none,
      ),
      child: Row(
        children: [
          if (frame != null)
            GestureDetector(
              key: const Key('agent-preview-frame'),
              onTap: () =>
                  _showFramePreview(context, frame, msg.previewTimecode, '试播帧'),
              child: frameWidget,
            )
          else ...[
            Icon(Icons.movie_outlined, size: 18, color: c.fgMuted),
            const SizedBox(width: AkSpacing.s1),
          ],
          if (frame != null) const SizedBox(width: AkSpacing.s2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (msg.previewTimecode != null)
                  Text(
                    '试播时间码 ${msg.previewTimecode}',
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      color: c.fg,
                      fontSize: AkTypography.sm,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                if (msg.previewFrameNote != null)
                  Text(
                    '帧缩略图：${msg.previewFrameNote}',
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      color: c.fgSecondary,
                      fontSize: AkTypography.xs,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryCard(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final turn = widget.turnSummary;
    final legacy = widget.deliverySummary;
    final summaryText = turn != null
        ? turn.summary
        : '交付摘要 · ${legacy!.versionLabel}';
    final statusLabel = turn != null ? turn.statusLabel : legacy!.statusLabel;
    final warnings = turn != null ? turn.warnings : legacy!.warnings;
    final visuallyVerified = turn != null
        ? turn.visuallyVerified
        : legacy!.visuallyVerified;
    final manualReviewNote = turn != null
        ? turn.manualReviewNote
        : legacy!.manualReviewNote;
    final canUndoTurn = turn != null && widget.onUndoTurn != null;
    final dotColor = warnings.isNotEmpty
        ? c.warning
        : (visuallyVerified ? c.success : c.accent);

    return AkCard(
      key: const Key('agent-turn-summary'),
      padding: const EdgeInsets.all(AkSpacing.s3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: dotColor,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
              const SizedBox(width: AkSpacing.s2),
              Expanded(
                child: Text(
                  summaryText,
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    color: c.fg,
                    fontSize: AkTypography.md,
                    fontWeight: FontWeight.w600,
                    height: 1.4,
                  ),
                ),
              ),
              if (statusLabel != null) ...[
                const SizedBox(width: AkSpacing.s1),
                AkTag(statusLabel, tone: AkTagTone.accentSoft),
              ],
              if (visuallyVerified) ...[
                const SizedBox(width: AkSpacing.s1),
                Tooltip(
                  message: '已完成视觉验证',
                  child: Icon(
                    Icons.check_circle_outline,
                    key: const Key('agent-summary-verified'),
                    size: 15,
                    color: c.success,
                  ),
                ),
              ],
              const SizedBox(width: AkSpacing.s1),
              AkButton(
                key: const Key('agent-summary-dismiss'),
                icon: Icons.close,
                tooltip: '关闭',
                variant: AkButtonVariant.ghost,
                size: AkControlSize.xs,
                onPressed: () =>
                    setState(() => _dismissedSummaryKey = _currentSummaryKey()),
              ),
            ],
          ),
          if (warnings.isNotEmpty) ...[
            const SizedBox(height: AkSpacing.s1),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(
                    Icons.warning_amber_outlined,
                    size: 13,
                    color: c.warning,
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    warnings.first,
                    maxLines: _summaryWarningsExpanded ? null : 2,
                    overflow: _summaryWarningsExpanded
                        ? TextOverflow.visible
                        : TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.xs,
                      color: c.warning,
                      height: 1.4,
                    ),
                  ),
                ),
                if (warnings.length > 1)
                  AkButton(
                    key: const Key('agent-summary-warnings-toggle'),
                    label: _summaryWarningsExpanded
                        ? '收起'
                        : '全部 ${warnings.length}',
                    variant: AkButtonVariant.ghost,
                    size: AkControlSize.xs,
                    onPressed: () => setState(
                      () =>
                          _summaryWarningsExpanded = !_summaryWarningsExpanded,
                    ),
                  ),
              ],
            ),
            if (_summaryWarningsExpanded)
              for (final warning in warnings.skip(1))
                Padding(
                  padding: const EdgeInsets.only(left: 17, top: 2),
                  child: Text(
                    warning,
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.xs,
                      color: c.warning,
                      height: 1.4,
                    ),
                  ),
                ),
          ],
          if (manualReviewNote != null) ...[
            const SizedBox(height: AkSpacing.s1),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(
                    Icons.fact_check_outlined,
                    size: 13,
                    color: c.fgMuted,
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    '待人工复核：$manualReviewNote',
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.xs,
                      color: c.fgSecondary,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: AkSpacing.s2),
          Wrap(
            spacing: AkSpacing.s2,
            runSpacing: AkSpacing.s1,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              AkButton(
                key: const Key('agent-summary-play'),
                label: '播放',
                icon: Icons.play_arrow,
                size: AkControlSize.sm,
                variant: AkButtonVariant.primary,
                onPressed: widget.onPlay,
              ),
              if (canUndoTurn)
                AkButton(
                  key: const Key('agent-summary-undo-turn'),
                  label: '撤回本轮',
                  icon: Icons.undo,
                  size: AkControlSize.sm,
                  variant: AkButtonVariant.outline,
                  onPressed: widget.onUndoTurn,
                ),
            ],
          ),
        ],
      ),
    );
  }

  String _contextChipLabel(EditorActiveContext ctx) {
    final parts = <String>[];
    final refs = [
      if (ctx.sceneRef != null) ctx.sceneRef!,
      if (ctx.beatRef != null) ctx.beatRef!,
    ];
    if (refs.isNotEmpty) parts.add(refs.join(' / '));
    if (ctx.playheadTimeMs != null) {
      parts.add(_formatMs(ctx.playheadTimeMs!));
    }
    if (ctx.commandRefs.isNotEmpty) {
      parts.add('已选 ${ctx.commandRefs.length} 条');
    }
    if (parts.isEmpty) return '◎ 当前未选择分镜';
    return '◎ ${parts.join(' · ')}';
  }

  String _formatMs(int ms) {
    final totalSeconds = ms ~/ 1000;
    final m = totalSeconds ~/ 60;
    final s = totalSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  Widget _buildComposer(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final ctx = widget.activeContext;
    final showChip =
        widget.showContextChip && ctx != null && !_contextDismissed;
    final draftCount = widget.draftAttachments.length;
    final hasModelSwitcher =
        widget.modelSwitchOptions.isNotEmpty &&
        widget.onModelSwitchSelected != null;
    final showCount = draftCount >= widget.maxAttachments - 1;

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AkSpacing.s3,
        AkSpacing.s2,
        AkSpacing.s3,
        AkSpacing.s3,
      ),
      child: Container(
        key: const Key('agent-chat-composer'),
        decoration: BoxDecoration(
          color: c.bgSurface2,
          border: Border.all(color: _inputFocused ? c.accent : c.borderStrong),
          borderRadius: AkRadius.none,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showChip)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 6, 0),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    key: const Key('agent-context-chip'),
                    padding: const EdgeInsets.fromLTRB(6, 2, 2, 2),
                    decoration: BoxDecoration(
                      color: c.accentSubtle,
                      border: Border.all(color: c.borderSubtle),
                      borderRadius: AkRadius.none,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.my_location_outlined,
                          size: 12,
                          color: c.accent,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            _contextChipLabel(ctx),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: AkTypography.sans,
                              fontSize: AkTypography.xs,
                              color: c.fgSecondary,
                              height: 1.2,
                            ),
                          ),
                        ),
                        AkIconButton(
                          key: const Key('agent-context-chip-dismiss'),
                          icon: Icons.close,
                          size: AkControlSize.xs,
                          iconSize: 12,
                          tooltip: '移除上下文引用',
                          onPressed: () =>
                              setState(() => _contextDismissed = true),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (widget.draftAttachments.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final a in widget.draftAttachments)
                      _buildDraftAttachment(context, a),
                  ],
                ),
              ),
            if (_overLimit)
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
                child: AkNotice(
                  key: const Key('agent-chat-attachment-limit'),
                  text: '单条消息最多 ${widget.maxAttachments} 个文件，请分批发送',
                  tone: AkNoticeTone.danger,
                  icon: Icons.error_outline,
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
              child: Focus(
                onKeyEvent: _handleInputKeyEvent,
                child: TextField(
                  key: const Key('agent-chat-input'),
                  controller: _inputCtrl,
                  focusNode: _inputFocus,
                  minLines: 1,
                  maxLines: 6,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  cursorColor: c.accent,
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.md,
                    color: c.fg,
                    height: 1.45,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    isCollapsed: true,
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    disabledBorder: InputBorder.none,
                    errorBorder: InputBorder.none,
                    contentPadding: EdgeInsets.zero,
                    hintText: '描述你想修改的分镜、剧情或素材…',
                    hintStyle: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.md,
                      color: c.fgSubtle,
                    ),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 2, 6, 6),
              child: Row(
                children: [
                  AkIconButton(
                    key: const Key('agent-chat-add-attachment'),
                    icon: Icons.add,
                    tooltip:
                        '添加附件（支持图片、音频、TXT/MD，最多 ${widget.maxAttachments} 个）',
                    onPressed: widget.onAddAttachment,
                  ),
                  if (showCount)
                    Padding(
                      padding: const EdgeInsets.only(left: 2),
                      child: Text(
                        '$draftCount/${widget.maxAttachments}',
                        key: const Key('agent-attachment-count'),
                        style: TextStyle(
                          fontFamily: AkTypography.sans,
                          fontSize: AkTypography.xs,
                          color: _overLimit ? c.danger : c.fgMuted,
                        ),
                      ),
                    ),
                  if (hasModelSwitcher) ...[
                    const SizedBox(width: 4),
                    Flexible(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: _buildModelSwitcherMenu(context),
                      ),
                    ),
                  ],
                  if (widget.reasoningEfforts.isNotEmpty &&
                      widget.onReasoningEffortChanged != null) ...[
                    const SizedBox(width: 4),
                    Flexible(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: _buildReasoningEffortMenu(context),
                      ),
                    ),
                    const SizedBox(width: 4),
                  ] else
                    const Spacer(),
                  KeyedSubtree(
                    key: const Key('agent-chat-primary-action'),
                    child: _buildPrimaryAction(context),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static const String _manageModelsMenuValue = '__agent_manage_models__';

  Widget _buildModelSwitcherMenu(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final options = widget.modelSwitchOptions;
    AgentModelSwitchOption? selected;
    for (final option in options) {
      if (option.value == widget.activeModelSwitchValue) {
        selected = option;
        break;
      }
    }
    final disabled = widget.isRunning;
    final fg = disabled ? c.fgSubtle : c.fgSecondary;
    final triggerLabel = selected == null ? '选择模型' : selected.modelLabel;
    final selectedProtocol = selected == null
        ? null
        : _modelSwitchAnnotation(selected);
    final triggerTooltip = selected == null
        ? '切换对话模型'
        : [
            selected.providerLabel,
            selected.modelLabel,
            if (selectedProtocol != null &&
                selectedProtocol.toLowerCase() !=
                    selected.providerLabel.trim().toLowerCase())
              selectedProtocol,
          ].join(' · ');

    // 按供应商分组展示：避免长供应商名和协议名挤掉模型 ID。
    final grouped = <String, List<AgentModelSwitchOption>>{};
    for (final option in options) {
      grouped.putIfAbsent(option.providerId, () => []).add(option);
    }

    final menu = AkMenuButton<String>(
      key: const Key('agent-chat-model-switcher'),
      tooltip: triggerTooltip,
      mobileSheetTitle: '切换对话模型',
      size: AkControlSize.xs,
      itemBuilder: (_) {
        final entries = <AkMenuEntry<String>>[];
        var groupIndex = 0;
        for (final group in grouped.values) {
          if (group.isEmpty) continue;
          if (groupIndex > 0) entries.add(const AkMenuEntry<String>.divider());
          final first = group.first;
          final protocol = _modelSwitchAnnotation(first);
          final headerLabel =
              protocol == null ||
                  protocol.toLowerCase() ==
                      first.providerLabel.trim().toLowerCase()
              ? first.providerLabel
              : '${first.providerLabel} · $protocol';
          entries.add(AkMenuEntry<String>.header(headerLabel));
          for (final option in group) {
            entries.add(
              AkMenuEntry<String>(
                value: option.value,
                label:
                    '${option.modelLabel}'
                    '${option.hasApiKey ? '' : '（缺密钥）'}',
                selected: option.value == widget.activeModelSwitchValue,
              ),
            );
          }
          groupIndex++;
        }
        if (widget.onManageModels != null) {
          if (entries.isNotEmpty) {
            entries.add(const AkMenuEntry<String>.divider());
          }
          entries.add(
            const AkMenuEntry<String>(
              value: _manageModelsMenuValue,
              label: '管理模型配置…',
              icon: Icons.settings_outlined,
            ),
          );
        }
        return entries;
      },
      onSelected: (value) {
        if (disabled) return;
        if (value == _manageModelsMenuValue) {
          widget.onManageModels?.call();
          return;
        }
        for (final option in options) {
          if (option.value == value) {
            widget.onModelSwitchSelected?.call(option);
            return;
          }
        }
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.smart_toy_outlined, size: 14, color: fg),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                triggerLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.xs,
                  color: fg,
                  height: 1.2,
                ),
              ),
            ),
            const SizedBox(width: 2),
            Icon(Icons.expand_more, size: 14, color: fg),
          ],
        ),
      ),
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 210),
      child: Opacity(
        opacity: disabled ? 0.5 : 1,
        child: IgnorePointer(ignoring: disabled, child: menu),
      ),
    );
  }

  String? _modelSwitchAnnotation(AgentModelSwitchOption option) {
    final protocol = option.protocolLabel?.trim();
    if (protocol == null || protocol.isEmpty) return null;
    return protocol;
  }

  Widget _buildReasoningEffortMenu(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final current = widget.reasoningEffort?.trim() ?? '';
    final options = <String>[];
    for (final raw in widget.reasoningEfforts) {
      final value = raw.trim();
      if (value.isEmpty || options.contains(value)) continue;
      options.add(value);
    }
    final disabled = widget.isRunning;
    final fg = disabled ? c.fgSubtle : c.fgSecondary;
    final menu = AkMenuButton<String>(
      key: const Key('agent-chat-reasoning-effort'),
      tooltip: '思考强度',
      mobileSheetTitle: '思考强度',
      size: AkControlSize.xs,
      itemBuilder: (_) => [
        AkMenuEntry<String>(
          value: '',
          label: '自动（不传）',
          selected: current.isEmpty,
        ),
        for (final option in options)
          AkMenuEntry<String>(
            value: option,
            label: option,
            selected: current == option,
          ),
      ],
      onSelected: (value) {
        if (disabled) return;
        widget.onReasoningEffortChanged?.call(value);
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.psychology_outlined, size: 14, color: fg),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                current.isEmpty ? '默认' : current,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.xs,
                  color: fg,
                  height: 1.2,
                ),
              ),
            ),
            const SizedBox(width: 2),
            Icon(Icons.expand_more, size: 14, color: fg),
          ],
        ),
      ),
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 132),
      child: Opacity(
        opacity: disabled ? 0.5 : 1,
        child: IgnorePointer(ignoring: disabled, child: menu),
      ),
    );
  }

  Widget _buildPrimaryAction(BuildContext context) {
    if (widget.isRunning) {
      return AkButton(
        key: const Key('agent-chat-stop'),
        variant: AkButtonVariant.danger,
        size: AkControlSize.sm,
        icon: Icons.stop,
        label: '停止',
        onPressed: widget.onStop,
      );
    }
    return AkButton(
      key: const Key('agent-chat-send'),
      variant: AkButtonVariant.primary,
      size: AkControlSize.sm,
      icon: Icons.arrow_upward,
      label: '发送',
      onPressed: _canSend ? _send : null,
    );
  }

  bool _isImageAttachment(AgentAttachmentDraft a) {
    final mime = a.mimeType?.toLowerCase();
    if (mime != null && mime.startsWith('image/')) return true;
    if (a.thumbnailBytes != null) return true;
    final name = a.fileName.toLowerCase();
    return name.endsWith('.png') ||
        name.endsWith('.jpg') ||
        name.endsWith('.jpeg') ||
        name.endsWith('.webp') ||
        name.endsWith('.gif') ||
        name.endsWith('.bmp');
  }

  bool _isAudioAttachment(AgentAttachmentDraft a) {
    final mime = a.mimeType?.toLowerCase();
    if (mime != null && mime.startsWith('audio/')) return true;
    final name = a.fileName.toLowerCase();
    return name.endsWith('.mp3') ||
        name.endsWith('.wav') ||
        name.endsWith('.ogg') ||
        name.endsWith('.m4a') ||
        name.endsWith('.aac') ||
        name.endsWith('.flac');
  }

  Widget _buildDraftAttachment(BuildContext context, AgentAttachmentDraft a) {
    final c = AkControlTheme.colorsOf(context);
    final isImage = _isImageAttachment(a);
    final isAudio = _isAudioAttachment(a);

    Widget preview;
    if (isImage) {
      Widget thumb;
      if (a.thumbnailBytes != null) {
        thumb = Image.memory(
          a.thumbnailBytes!,
          width: 40,
          height: 40,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            color: c.bgInset,
            child: Icon(Icons.image_outlined, size: 18, color: c.fgMuted),
          ),
        );
      } else {
        thumb = Container(
          width: 40,
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: c.bgInset,
            border: Border.all(color: c.borderSubtle),
          ),
          child: Icon(Icons.image_outlined, size: 18, color: c.fgMuted),
        );
      }
      preview = thumb;
    } else {
      preview = Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 5),
        decoration: BoxDecoration(
          color: c.bgInset,
          border: Border.all(color: c.borderSubtle),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isAudio ? Icons.audiotrack_outlined : Icons.description_outlined,
              size: 14,
              color: c.fgSecondary,
            ),
            const SizedBox(width: 4),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 110),
              child: Text(
                a.fileName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.xs,
                  color: c.fg,
                  height: 1.2,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      key: Key('agent-attachment-tile-${a.id}'),
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: c.bgSurface3,
        border: Border.all(color: c.borderSubtle),
        borderRadius: AkRadius.none,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AkMenuButton<AttachmentUsage>(
                key: Key('agent-attachment-chip-${a.id}'),
                tooltip: '切换用途：${a.fileName}',
                size: AkControlSize.xs,
                mobileSheetTitle: '附件用途',
                itemBuilder: (_) => [
                  for (final usage in AttachmentUsage.values)
                    AkMenuEntry(
                      value: usage,
                      label: usage.label,
                      icon: switch (usage) {
                        AttachmentUsage.understandingReference =>
                          Icons.menu_book_outlined,
                        AttachmentUsage.imageReference => Icons.image_outlined,
                        AttachmentUsage.addToProject =>
                          Icons.library_add_outlined,
                      },
                      selected: a.usages.contains(usage),
                    ),
                ],
                onSelected: (usage) {
                  final next = {...a.usages};
                  if (!next.remove(usage)) next.add(usage);
                  widget.onUpdateAttachmentUsages?.call(a.id, next);
                },
                child: preview,
              ),
              AkIconButton(
                key: Key('agent-attachment-remove-${a.id}'),
                icon: Icons.close,
                size: AkControlSize.xs,
                iconSize: 12,
                tooltip: '移除附件',
                onPressed: widget.onRemoveAttachment == null
                    ? null
                    : () => widget.onRemoveAttachment!(a.id),
              ),
            ],
          ),
          if (a.usages.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 0, 2, 2),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 132),
                child: Text(
                  a.usages.map((u) => u.label).join(' / '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: 9.5,
                    color: c.fgMuted,
                    height: 1.2,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _showFramePreview(
    BuildContext context,
    Uint8List bytes,
    String? timecode,
    String? label,
  ) {
    return showAkDialog<void>(
      context: context,
      builder: (dialogContext) {
        final c = AkControlTheme.colorsOf(dialogContext);
        final title = timecode == null
            ? (label ?? '帧预览')
            : '${label ?? '帧预览'} · $timecode';
        return AkDialog(
          title: title,
          size: AkDialogSize.lg,
          content: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.62,
            ),
            child: InteractiveViewer(
              minScale: 0.5,
              maxScale: 4,
              child: Center(
                child: Image.memory(
                  bytes,
                  key: const Key('agent-frame-preview-image'),
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) =>
                      Icon(Icons.broken_image_outlined, color: c.fgMuted),
                ),
              ),
            ),
          ),
          actions: [
            AkButton(
              label: '关闭',
              size: AkControlSize.sm,
              onPressed: () => Navigator.of(dialogContext).pop(),
            ),
          ],
        );
      },
    );
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

class _AgentActivityGroupView extends StatefulWidget {
  const _AgentActivityGroupView({required this.group});

  final AgentActivityGroup group;

  @override
  State<_AgentActivityGroupView> createState() =>
      _AgentActivityGroupViewState();
}

class _AgentActivityGroupViewState extends State<_AgentActivityGroupView> {
  bool _expanded = false;
  String? _openDetailStepId;
  String? _copiedStepId;

  Color _dotColor(AkSemantic c, AgentActivityGroup group) {
    if (group.isRunning) return c.accent;
    if (group.steps.any((s) => s.status == AgentActivityStepStatus.failed)) {
      return c.danger;
    }
    if (group.hasWarning ||
        group.steps.any((s) => s.status == AgentActivityStepStatus.warning)) {
      return c.warning;
    }
    return c.fgMuted;
  }

  Color _stepColor(AkSemantic c, AgentActivityStepStatus status) =>
      switch (status) {
        AgentActivityStepStatus.running => c.accent,
        AgentActivityStepStatus.done => c.fgMuted,
        AgentActivityStepStatus.warning => c.warning,
        AgentActivityStepStatus.failed => c.danger,
      };

  Widget _dot(Color color, double size, {bool active = false}) =>
      AkPulseDot(color: color, size: size, active: active);

  String _formatDuration(int ms) {
    if (ms < 1000) return '${ms}ms';
    if (ms < 60000) return '${(ms / 1000).toStringAsFixed(1)}s';
    final minutes = ms ~/ 60000;
    final seconds = (ms % 60000) / 1000;
    return '${minutes}m${seconds.toStringAsFixed(1)}s';
  }

  Widget _thumb(
    BuildContext context,
    Uint8List bytes, {
    required double width,
    required double height,
  }) {
    final c = AkControlTheme.colorsOf(context);
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: c.bgInset,
        border: Border.all(color: c.borderSubtle),
      ),
      child: Image.memory(
        bytes,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) =>
            Icon(Icons.image_outlined, size: 16, color: c.fgMuted),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final group = widget.group;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _expanded = !_expanded),
          child: Container(
            key: Key('agent-activity-${group.id}'),
            padding: const EdgeInsets.symmetric(
              horizontal: AkSpacing.s2,
              vertical: 6,
            ),
            decoration: BoxDecoration(
              color: c.bgSurface2,
              border: Border.all(color: c.borderSubtle),
              borderRadius: AkRadius.none,
            ),
            child: Row(
              children: [
                _dot(_dotColor(c, group), 7, active: group.isRunning),
                const SizedBox(width: 6),
                Text(
                  _expanded ? '▾' : '▸',
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: 10,
                    color: c.fgMuted,
                    height: 1,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    group.summary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.sm,
                      color: c.fgSecondary,
                      height: 1.3,
                    ),
                  ),
                ),
                if (group.isRunning) ...[
                  const SizedBox(width: 6),
                  Text(
                    '运行中',
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: 10.5,
                      color: c.accent,
                      height: 1.2,
                    ),
                  ),
                ],
                if (group.durationMs != null) ...[
                  const SizedBox(width: 6),
                  Text(
                    _formatDuration(group.durationMs!),
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: 10.5,
                      color: c.fgMuted,
                      height: 1.2,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (_expanded)
          Padding(
            padding: const EdgeInsets.only(left: 8, right: 4, top: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final step in group.steps) _buildStep(context, c, step),
                if (group.previewFrames.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4, bottom: 4),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final frame in group.previewFrames)
                          GestureDetector(
                            key: Key('agent-activity-preview-${frame.frameId}'),
                            onTap: () => _showFramePreview(
                              context,
                              frame.bytes,
                              frame.timecode,
                              '帧 ${frame.frameId}',
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _thumb(
                                  context,
                                  frame.bytes,
                                  width: 64,
                                  height: 40,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  frame.timecode,
                                  style: TextStyle(
                                    fontFamily: AkTypography.sans,
                                    fontSize: 10,
                                    color: c.fgMuted,
                                    height: 1.2,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildStep(
    BuildContext context,
    AkSemantic c,
    AgentActivityStep step,
  ) {
    final detailOpen = _openDetailStepId == step.id;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _dot(
                _stepColor(c, step.status),
                6,
                active: step.status == AgentActivityStepStatus.running,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  step.label,
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.sm,
                    color: c.fg,
                    height: 1.35,
                  ),
                ),
              ),
              if (step.durationMs != null)
                Text(
                  _formatDuration(step.durationMs!),
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: 10.5,
                    color: c.fgMuted,
                  ),
                ),
              if (step.detailJson != null)
                AkButton(
                  key: Key('agent-activity-step-detail-${step.id}'),
                  label: detailOpen ? '收起详情' : '查看详情',
                  variant: AkButtonVariant.ghost,
                  size: AkControlSize.xs,
                  onPressed: () => setState(() {
                    _openDetailStepId = detailOpen ? null : step.id;
                  }),
                ),
            ],
          ),
          if (step.frameBytes != null)
            Padding(
              padding: const EdgeInsets.only(left: 12, top: 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: GestureDetector(
                  key: Key('agent-activity-frame-${step.id}'),
                  onTap: () => _showFramePreview(
                    context,
                    step.frameBytes!,
                    step.frameTimecode,
                    step.label,
                  ),
                  child: _thumb(
                    context,
                    step.frameBytes!,
                    width: 72,
                    height: 44,
                  ),
                ),
              ),
            ),
          if (step.detailJson != null && detailOpen)
            Padding(
              padding: const EdgeInsets.only(left: 12, top: 4),
              child: Container(
                key: Key('agent-activity-detail-${step.id}'),
                constraints: const BoxConstraints(maxHeight: 170),
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: c.bgInset,
                  border: Border.all(color: c.borderSubtle),
                  borderRadius: AkRadius.none,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '脱敏详情 JSON',
                            style: TextStyle(
                              fontFamily: AkTypography.sans,
                              fontSize: 10,
                              color: c.fgMuted,
                              height: 1.2,
                            ),
                          ),
                        ),
                        AkIconButton(
                          key: Key('agent-activity-copy-${step.id}'),
                          icon: _copiedStepId == step.id
                              ? Icons.check
                              : Icons.copy,
                          size: AkControlSize.xs,
                          iconSize: 12,
                          tooltip: '复制 JSON',
                          onPressed: () {
                            Clipboard.setData(
                              ClipboardData(text: step.detailJson!),
                            );
                            setState(() => _copiedStepId = step.id);
                          },
                        ),
                      ],
                    ),
                    Flexible(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: SelectableText(
                          step.detailJson!,
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11,
                            color: c.fgSecondary,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _showFramePreview(
    BuildContext context,
    Uint8List bytes,
    String? timecode,
    String? label,
  ) {
    return showAkDialog<void>(
      context: context,
      builder: (dialogContext) {
        final c = AkControlTheme.colorsOf(dialogContext);
        final title = timecode == null
            ? (label ?? '帧预览')
            : '${label ?? '帧预览'} · $timecode';
        return AkDialog(
          title: title,
          size: AkDialogSize.lg,
          content: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.62,
            ),
            child: InteractiveViewer(
              minScale: 0.5,
              maxScale: 4,
              child: Center(
                child: Image.memory(
                  bytes,
                  key: const Key('agent-frame-preview-image'),
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) =>
                      Icon(Icons.broken_image_outlined, color: c.fgMuted),
                ),
              ),
            ),
          ),
          actions: [
            AkButton(
              label: '关闭',
              size: AkControlSize.sm,
              onPressed: () => Navigator.of(dialogContext).pop(),
            ),
          ],
        );
      },
    );
  }
}

/// 模型持续处理期间的底部工业风状态条：菱形涟漪、步进方块、等宽计时与扫描光轨。
class _AgentWorkingBanner extends StatefulWidget {
  const _AgentWorkingBanner({super.key, required this.label});

  final String label;

  @override
  State<_AgentWorkingBanner> createState() => _AgentWorkingBannerState();
}

class _AgentWorkingBannerState extends State<_AgentWorkingBanner>
    with SingleTickerProviderStateMixin {
  Timer? _elapsedTimer;
  int _elapsedSeconds = 0;
  late final AnimationController _stepController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void initState() {
    super.initState();
    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _elapsedSeconds++);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _stepController.stop();
      _stepController.value = 0;
    } else if (!_stepController.isAnimating) {
      _stepController.repeat();
    }
  }

  @override
  void dispose() {
    _elapsedTimer?.cancel();
    _stepController.dispose();
    super.dispose();
  }

  String _formatElapsed(int totalSeconds) {
    final m = totalSeconds ~/ 60;
    final s = totalSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.bgSurface2,
        border: Border.all(color: c.borderSubtle),
        borderRadius: AkRadius.none,
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(width: 3, color: c.accent),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AkSpacing.s2,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        AkSpinner(
                          size: 16,
                          color: c.accent,
                          semanticsLabel: null,
                        ),
                        const SizedBox(width: AkSpacing.s2),
                        Expanded(
                          child: Semantics(
                            liveRegion: true,
                            label: widget.label,
                            child: ExcludeSemantics(
                              child: Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      widget.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontFamily: AkTypography.sans,
                                        fontSize: AkTypography.sm,
                                        fontWeight: FontWeight.w600,
                                        color: c.fg,
                                        height: 1.25,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  AnimatedBuilder(
                                    animation: _stepController,
                                    builder: (context, _) {
                                      final activeIndex = disableAnimations
                                          ? -1
                                          : (_stepController.value * 3)
                                                    .floor() %
                                                3;
                                      return Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          for (var i = 0; i < 3; i++) ...[
                                            if (i > 0) const SizedBox(width: 3),
                                            Container(
                                              width: 4,
                                              height: 4,
                                              color:
                                                  disableAnimations ||
                                                      i == activeIndex
                                                  ? c.accent
                                                  : c.borderStrong,
                                            ),
                                          ],
                                        ],
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: AkSpacing.s2),
                        // 等宽计时只作可视化参考，避免每秒触发无障碍实时播报。
                        ExcludeSemantics(
                          child: Text(
                            _formatElapsed(_elapsedSeconds),
                            key: const Key('agent-working-elapsed'),
                            style: AkTypography.tabular.copyWith(
                              fontSize: AkTypography.xs,
                              color: c.fgMuted,
                              height: 1.2,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  AkScanBar(
                    height: 2,
                    color: c.accent,
                    backgroundColor: c.bgSurface3,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

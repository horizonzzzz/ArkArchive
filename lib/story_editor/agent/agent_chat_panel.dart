import 'dart:typed_data';

import 'package:arknights_story_player/app/theme/ak_control_theme.dart';
import 'package:arknights_story_player/app/theme/components/components.dart';
import 'package:arknights_story_player/app/theme/tokens/tokens.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/agent/image_proposal_card.dart';
import 'package:arknights_story_player/story_editor/agent/sprite_matting_dialog.dart';
import 'package:arknights_story_player/story_editor/shared/editor_refs.dart';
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
  });

  final String id;
  final String fileName;
  final int sizeBytes;
  final Set<AttachmentUsage> usages;
  final AgentAssetCategory? assetCategory;
  final String? targetBeatHint;

  AgentAttachmentDraft copyWith({
    Set<AttachmentUsage>? usages,
    AgentAssetCategory? assetCategory,
    String? targetBeatHint,
  }) => AgentAttachmentDraft(
    id: id,
    fileName: fileName,
    sizeBytes: sizeBytes,
    usages: usages ?? this.usages,
    assetCategory: assetCategory ?? this.assetCategory,
    targetBeatHint: targetBeatHint ?? this.targetBeatHint,
  );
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
}

/// 交付摘要展示模型。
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

/// 内置 Agent 对话面板（纯展示与回调，不直接依赖控制器实现）。
class AgentChatPanel extends StatefulWidget {
  const AgentChatPanel({
    super.key,
    required this.workingCopyName,
    required this.writableScopeLabel,
    required this.onStop,
    this.activeContext,
    this.isRunning = false,
    this.statusLabel,
    this.checklist = const [],
    this.checklistInitiallyExpanded = true,
    this.messages = const [],
    this.proposalActions = const AgentProposalActions(),
    this.deliverySummary,
    this.draftAttachments = const [],
    this.maxAttachments = 6,
    this.onAddAttachment,
    this.onRemoveAttachment,
    this.onUpdateAttachmentUsages,
    this.onSend,
    this.onPlay,
    this.onCompareBeforeAfter,
    this.onLocateIssue,
    this.onMergeToOriginal,
    this.onSaveAsNew,
    this.onDiscardCopy,
    this.isCompact,
  });

  final String workingCopyName;
  final String writableScopeLabel;
  final EditorActiveContext? activeContext;
  final bool isRunning;
  final String? statusLabel;
  final VoidCallback onStop;
  final List<AgentShotChecklistItem> checklist;
  final bool checklistInitiallyExpanded;
  final List<AgentChatMessageView> messages;
  final AgentProposalActions proposalActions;
  final AgentDeliverySummary? deliverySummary;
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
  final VoidCallback? onMergeToOriginal;
  final VoidCallback? onSaveAsNew;
  final VoidCallback? onDiscardCopy;
  final bool? isCompact;

  @override
  State<AgentChatPanel> createState() => _AgentChatPanelState();
}

class _AgentChatPanelState extends State<AgentChatPanel> {
  final TextEditingController _inputCtrl = TextEditingController();

  @override
  void dispose() {
    _inputCtrl.dispose();
    super.dispose();
  }

  bool get _overLimit => widget.draftAttachments.length > widget.maxAttachments;

  bool get _canSend =>
      !widget.isRunning &&
      !_overLimit &&
      _inputCtrl.text.trim().isNotEmpty &&
      widget.onSend != null;

  void _send() {
    if (!_canSend) return;
    final text = _inputCtrl.text.trim();
    widget.onSend?.call(text, List.unmodifiable(widget.draftAttachments));
    _inputCtrl.clear();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact =
            widget.isCompact ?? constraints.maxWidth < AkSizing.compactBreakpoint;
        if (compact) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(context),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(AkSpacing.s3),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (widget.checklist.isNotEmpty) ...[
                        _buildChecklist(context),
                        const SizedBox(height: AkSpacing.s3),
                      ],
                      ..._buildMessages(context),
                      if (widget.deliverySummary != null) ...[
                        const SizedBox(height: AkSpacing.s3),
                        _buildDeliveryCard(context, widget.deliverySummary!),
                      ],
                    ],
                  ),
                ),
              ),
              _buildComposer(context),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(context),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(AkSpacing.s3),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: _buildMessages(context),
                            ),
                          ),
                        ),
                        _buildComposer(context),
                      ],
                    ),
                  ),
                  if (widget.checklist.isNotEmpty ||
                      widget.deliverySummary != null) ...[
                    const VerticalDivider(width: 1),
                    SizedBox(
                      width: 320,
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(AkSpacing.s3),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (widget.checklist.isNotEmpty) ...[
                              _buildChecklist(context),
                              const SizedBox(height: AkSpacing.s3),
                            ],
                            if (widget.deliverySummary != null)
                              _buildDeliveryCard(
                                context,
                                widget.deliverySummary!,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildHeader(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final ctx = widget.activeContext;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AkSpacing.s3,
        vertical: AkSpacing.s2,
      ),
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Wrap(
        spacing: AkSpacing.s2,
        runSpacing: AkSpacing.s1,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Icon(Icons.smart_toy_outlined, size: 18, color: c.accent),
          Text(
            widget.workingCopyName,
            key: const Key('agent-chat-working-copy'),
            style: TextStyle(
              color: c.fg,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          AkTag(
            '可写范围：${widget.writableScopeLabel}',
            tone: AkTagTone.outline,
          ),
          if (ctx != null)
            AkTag(
              _contextSummary(ctx),
              tone: AkTagTone.subtle,
              icon: Icons.my_location_outlined,
            ),
          AkTag(
            widget.statusLabel ?? (widget.isRunning ? '运行中' : '空闲'),
            tone: widget.isRunning ? AkTagTone.accent : AkTagTone.subtle,
          ),
          AkButton(
            key: const Key('agent-chat-stop'),
            label: '停止',
            icon: Icons.stop_circle_outlined,
            size: AkControlSize.sm,
            variant: AkButtonVariant.danger,
            onPressed: widget.isRunning ? widget.onStop : widget.onStop,
          ),
        ],
      ),
    );
  }

  String _contextSummary(EditorActiveContext ctx) {
    final parts = <String>[];
    if (ctx.sceneRef != null) parts.add('场景 ${ctx.sceneRef}');
    if (ctx.beatRef != null) parts.add('分镜 ${ctx.beatRef}');
    if (ctx.playheadTimeMs != null) {
      parts.add('时间码 ${_formatMs(ctx.playheadTimeMs!)}');
    }
    if (ctx.commandRefs.isNotEmpty) {
      parts.add('选区 ${ctx.commandRefs.length} 条');
    }
    if (parts.isEmpty) return '当前未选择分镜';
    return parts.join(' · ');
  }

  String _formatMs(int ms) {
    final totalSeconds = ms ~/ 1000;
    final m = totalSeconds ~/ 60;
    final s = totalSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  Widget _buildChecklist(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return AkAccordion(
      title: '分镜与约束清单',
      subtitle: '${widget.checklist.length} 项',
      initiallyExpanded: widget.checklistInitiallyExpanded,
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
                      color: item.completed ? c.fgSecondary : c.fg,
                      fontSize: 12,
                      height: 1.4,
                      decoration:
                          item.completed ? TextDecoration.lineThrough : null,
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
    final c = AkControlTheme.colorsOf(context);
    if (widget.messages.isEmpty) {
      return [
        AkEmpty(
          icon: Icons.chat_bubble_outline,
          title: '还没有对话',
          message: '描述你想修改的分镜或剧情，Agent 会在工作副本中操作。',
        ),
      ];
    }
    return [
      for (var i = 0; i < widget.messages.length; i++) ...[
        if (i > 0) const SizedBox(height: AkSpacing.s2),
        _buildMessage(context, c, widget.messages[i]),
      ],
    ];
  }

  Widget _buildMessage(
    BuildContext context,
    AkSemantic c,
    AgentChatMessageView msg,
  ) {
    final isUser = msg.role == AgentChatRole.user;
    return Container(
      key: Key('agent-message-${msg.id}'),
      padding: const EdgeInsets.all(AkSpacing.s2),
      decoration: BoxDecoration(
        color: isUser ? c.accentSubtle : c.bgSurface,
        border: Border.all(color: c.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              AkTag(
                msg.role.label,
                tone: isUser ? AkTagTone.accent : AkTagTone.subtle,
              ),
              if (msg.toolSummary != null) ...[
                const SizedBox(width: AkSpacing.s1),
                Flexible(
                  child: AkTag(
                    '工具：${msg.toolSummary}',
                    tone: AkTagTone.outline,
                    icon: Icons.build_outlined,
                  ),
                ),
              ],
            ],
          ),
          if (msg.body.isNotEmpty) ...[
            const SizedBox(height: AkSpacing.s1),
            SelectableText(
              msg.body,
              style: TextStyle(color: c.fg, fontSize: 13, height: 1.45),
            ),
          ],
          if (msg.attachments.isNotEmpty) ...[
            const SizedBox(height: AkSpacing.s1),
            Wrap(
              spacing: AkSpacing.s1,
              runSpacing: AkSpacing.s1,
              children: [
                for (final a in msg.attachments)
                  AkChip(
                    label: '${a.fileName}（${_formatBytes(a.sizeBytes)}）',
                    icon: Icons.attach_file,
                  ),
              ],
            ),
          ],
          if (msg.previewTimecode != null || msg.previewFrameNote != null) ...[
            const SizedBox(height: AkSpacing.s2),
            Container(
              padding: const EdgeInsets.all(AkSpacing.s2),
              decoration: BoxDecoration(
                color: c.bgSurface2,
                border: Border.all(color: c.borderSubtle),
              ),
              child: Row(
                children: [
                  if (msg.previewFrameBytes != null) ...[
                    SizedBox(
                      width: 52,
                      height: 52,
                      child: Image.memory(
                        msg.previewFrameBytes!,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => Icon(
                          Icons.movie_outlined,
                          color: c.fgMuted,
                        ),
                      ),
                    ),
                    const SizedBox(width: AkSpacing.s2),
                  ] else ...[
                    Icon(Icons.movie_outlined, size: 18, color: c.fgMuted),
                    const SizedBox(width: AkSpacing.s1),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (msg.previewTimecode != null)
                          Text(
                            '试播时间码 ${msg.previewTimecode}',
                            style: TextStyle(
                              color: c.fg,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        if (msg.previewFrameNote != null)
                          Text(
                            '帧缩略图：${msg.previewFrameNote}',
                            style: TextStyle(color: c.fgSecondary, fontSize: 11),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (msg.proposal != null) ...[
            const SizedBox(height: AkSpacing.s2),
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
          ],
        ],
      ),
    );
  }

  Widget _buildDeliveryCard(BuildContext context, AgentDeliverySummary summary) {
    final c = AkControlTheme.colorsOf(context);
    return AkCard(
      key: const Key('agent-delivery-card'),
      padding: const EdgeInsets.all(AkSpacing.s3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.verified_outlined, size: 18, color: c.accent),
              const SizedBox(width: AkSpacing.s1),
              Expanded(
                child: Text(
                  '交付摘要',
                  style: TextStyle(
                    color: c.fg,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              AkTag(summary.versionLabel, tone: AkTagTone.outline),
              const SizedBox(width: AkSpacing.s1),
              AkTag(summary.statusLabel, tone: AkTagTone.accentSoft),
            ],
          ),
          const SizedBox(height: AkSpacing.s2),
          Wrap(
            spacing: AkSpacing.s1,
            runSpacing: AkSpacing.s1,
            children: [
              AkTag(
                summary.visuallyVerified ? '已完成视觉验证' : '未进行视觉验证',
                tone: summary.visuallyVerified
                    ? AkTagTone.successSoft
                    : AkTagTone.warningSoft,
              ),
            ],
          ),
          if (summary.manualReviewNote != null) ...[
            const SizedBox(height: AkSpacing.s2),
            AkNotice(
              text: '待人工复核：${summary.manualReviewNote}',
              tone: AkNoticeTone.info,
              icon: Icons.fact_check_outlined,
            ),
          ],
          if (summary.warnings.isNotEmpty) ...[
            const SizedBox(height: AkSpacing.s2),
            for (final warning in summary.warnings)
              Padding(
                padding: const EdgeInsets.only(bottom: AkSpacing.s1),
                child: AkNotice(
                  text: warning,
                  tone: AkNoticeTone.warning,
                  icon: Icons.warning_amber_outlined,
                ),
              ),
          ],
          const SizedBox(height: AkSpacing.s2),
          Wrap(
            spacing: AkSpacing.s2,
            runSpacing: AkSpacing.s1,
            children: [
              AkButton(
                key: const Key('agent-delivery-play'),
                label: '播放',
                icon: Icons.play_arrow,
                size: AkControlSize.sm,
                variant: AkButtonVariant.primary,
                onPressed: widget.onPlay,
              ),
              AkButton(
                key: const Key('agent-delivery-compare'),
                label: '查看前后对比',
                icon: Icons.compare_arrows,
                size: AkControlSize.sm,
                onPressed: widget.onCompareBeforeAfter,
              ),
              AkButton(
                key: const Key('agent-delivery-locate'),
                label: '定位问题',
                icon: Icons.flag_outlined,
                size: AkControlSize.sm,
                onPressed: widget.onLocateIssue,
              ),
              AkButton(
                key: const Key('agent-delivery-merge'),
                label: '合并回原作品',
                icon: Icons.merge_type,
                size: AkControlSize.sm,
                variant: AkButtonVariant.outline,
                onPressed: widget.onMergeToOriginal,
              ),
              AkButton(
                key: const Key('agent-delivery-save-as-new'),
                label: '另存为新作品',
                icon: Icons.save_alt,
                size: AkControlSize.sm,
                variant: AkButtonVariant.outline,
                onPressed: widget.onSaveAsNew,
              ),
              AkButton(
                key: const Key('agent-delivery-discard-copy'),
                label: '放弃副本',
                icon: Icons.delete_outline,
                size: AkControlSize.sm,
                variant: AkButtonVariant.danger,
                onPressed: widget.onDiscardCopy,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildComposer(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return Container(
      padding: const EdgeInsets.all(AkSpacing.s3),
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border(top: BorderSide(color: c.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.draftAttachments.isNotEmpty) ...[
            for (final a in widget.draftAttachments)
              _buildDraftAttachment(context, a),
            const SizedBox(height: AkSpacing.s1),
          ],
          if (_overLimit) ...[
            AkNotice(
              key: const Key('agent-chat-attachment-limit'),
              text:
                  '单条消息最多 ${widget.maxAttachments} 个文件，请分批发送',
              tone: AkNoticeTone.danger,
              icon: Icons.error_outline,
            ),
            const SizedBox(height: AkSpacing.s2),
          ],
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              AkButton(
                key: const Key('agent-chat-add-attachment'),
                label: '添加附件',
                icon: Icons.attach_file,
                size: AkControlSize.sm,
                variant: AkButtonVariant.outline,
                onPressed: widget.onAddAttachment,
              ),
              const SizedBox(width: AkSpacing.s2),
              Expanded(
                child: AkInput(
                  key: const Key('agent-chat-input'),
                  controller: _inputCtrl,
                  hintText: '描述你想修改的分镜、剧情或素材…',
                  minLines: 1,
                  maxLines: 3,
                  enabled: !widget.isRunning,
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: AkSpacing.s2),
              AkButton(
                key: const Key('agent-chat-send'),
                label: '发送',
                icon: Icons.send,
                size: AkControlSize.sm,
                variant: AkButtonVariant.primary,
                loading: widget.isRunning,
                onPressed: _canSend ? _send : null,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDraftAttachment(BuildContext context, AgentAttachmentDraft a) {
    final c = AkControlTheme.colorsOf(context);
    return Container(
      margin: const EdgeInsets.only(bottom: AkSpacing.s1),
      padding: const EdgeInsets.all(AkSpacing.s1),
      decoration: BoxDecoration(
        color: c.bgSurface2,
        border: Border.all(color: c.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.insert_drive_file_outlined, size: 14, color: c.fgMuted),
              const SizedBox(width: AkSpacing.s1),
              Expanded(
                child: Text(
                  '${a.fileName} · ${_formatBytes(a.sizeBytes)}'
                  '${a.assetCategory != null ? ' · ${a.assetCategory!.label}' : ''}'
                  '${a.targetBeatHint != null ? ' · 目标分镜 ${a.targetBeatHint}' : ''}',
                  style: TextStyle(color: c.fg, fontSize: 12),
                ),
              ),
              AkButton(
                key: Key('agent-attachment-remove-${a.id}'),
                label: '移除',
                icon: Icons.close,
                size: AkControlSize.xs,
                variant: AkButtonVariant.ghost,
                onPressed: widget.onRemoveAttachment == null
                    ? null
                    : () => widget.onRemoveAttachment!(a.id),
              ),
            ],
          ),
          const SizedBox(height: AkSpacing.s1),
          Wrap(
            spacing: AkSpacing.s1,
            runSpacing: AkSpacing.s1,
            children: [
              for (final usage in AttachmentUsage.values)
                AkChip(
                  key: Key('agent-attachment-${a.id}-usage-${usage.name}'),
                  label: usage.label,
                  selected: a.usages.contains(usage),
                  onTap: widget.onUpdateAttachmentUsages == null
                      ? null
                      : () {
                          final next = {...a.usages};
                          if (!next.remove(usage)) next.add(usage);
                          widget.onUpdateAttachmentUsages!(a.id, next);
                        },
                ),
            ],
          ),
        ],
      ),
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

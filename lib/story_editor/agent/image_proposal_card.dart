import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:arknights_story_player/app/theme/components/components.dart';
import 'package:arknights_story_player/app/theme/tokens/tokens.dart';
import 'package:arknights_story_player/app/theme/ak_control_theme.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/agent/sprite_matting.dart';
import 'package:arknights_story_player/story_editor/agent/sprite_matting_dialog.dart';
import 'package:material_ui/material_ui.dart';

/// 编辑提议字段时使用的回调；未传入的字段保持不变。
typedef ImageProposalUpdateCallback = void Function({
  String? prompt,
  int? count,
  String? size,
});

/// 生图提议卡片。
///
/// 所有状态均由外部传入的 [proposal] 驱动；卡片自身只维护内联编辑状态与
/// 双击提交锁，避免重复调用生图服务。
class ImageProposalCard extends StatefulWidget {
  const ImageProposalCard({
    super.key,
    required this.proposal,
    this.images = const [],
    this.failure,
    this.downloadHost,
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
    this.showEditInitially = false,
  });

  final ImageProposal proposal;
  final List<GeneratedImage> images;
  final ImageGenFailure? failure;

  /// 下载失败时用于提示的主机名（通常是第三方 CDN 主机）。
  final String? downloadHost;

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
  final bool showEditInitially;

  @override
  State<ImageProposalCard> createState() => _ImageProposalCardState();
}

class _ImageProposalCardState extends State<ImageProposalCard> {
  late final TextEditingController _promptCtrl;
  late final TextEditingController _countCtrl;
  late final TextEditingController _sizeCtrl;
  late bool _editing;
  bool _submitLocked = false;
  bool _retryLocked = false;
  int _selectedImage = 0;
  final Map<String, SolidBackgroundDetection> _detections = {};
  final Set<String> _detectRequested = {};

  @override
  void initState() {
    super.initState();
    _editing = widget.showEditInitially;
    _promptCtrl = TextEditingController(text: widget.proposal.prompt);
    _countCtrl = TextEditingController(text: '${widget.proposal.count}');
    _sizeCtrl = TextEditingController(text: widget.proposal.size);
    _scheduleDetection();
  }

  @override
  void didUpdateWidget(covariant ImageProposalCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.proposal.proposalId != widget.proposal.proposalId ||
        oldWidget.proposal.status != widget.proposal.status ||
        oldWidget.failure != widget.failure) {
      _submitLocked = false;
      _retryLocked = false;
    }
    if (oldWidget.proposal.proposalId != widget.proposal.proposalId) {
      _promptCtrl.text = widget.proposal.prompt;
      _countCtrl.text = '${widget.proposal.count}';
      _sizeCtrl.text = widget.proposal.size;
      _submitLocked = false;
      _selectedImage = 0;
    }
    _scheduleDetection();
  }

  @override
  void dispose() {
    _promptCtrl.dispose();
    _countCtrl.dispose();
    _sizeCtrl.dispose();
    super.dispose();
  }

  bool get _canMatting =>
      widget.proposal.usage == ImageUsageKind.character ||
      widget.proposal.usage == ImageUsageKind.prop;

  void _scheduleDetection() {
    if (!_canMatting ||
        widget.proposal.status != ImageProposalStatus.completed ||
        widget.images.isEmpty) {
      return;
    }
    for (final image in widget.images) {
      final key = image.sha256;
      if (_detectRequested.contains(key) || !_looksLikeImage(image.bytes)) {
        continue;
      }
      _detectRequested.add(key);
      _detectSolid(image).then((detection) {
        if (!mounted || detection == null) return;
        setState(() => _detections[key] = detection);
      });
    }
  }

  Future<SolidBackgroundDetection?> _detectSolid(GeneratedImage image) async {
    try {
      final decoded = await _decodeRgba(image.bytes);
      if (decoded == null) return null;
      return detectSolidBackground(decoded.rgba, decoded.width, decoded.height);
    } catch (_) {
      return null;
    }
  }

  Future<_DecodedRgba?> _decodeRgba(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final image = frame.image;
    final width = image.width;
    final height = image.height;
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    codec.dispose();
    if (data == null) return null;
    final rgba = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    return _DecodedRgba(Uint8List.fromList(rgba), width, height);
  }

  bool _looksLikeImage(Uint8List bytes) {
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return true;
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return true;
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }
    return false;
  }

  void _openEditor() {
    setState(() {
      _editing = true;
      _promptCtrl.text = widget.proposal.prompt;
      _countCtrl.text = '${widget.proposal.count}';
      _sizeCtrl.text = widget.proposal.size;
    });
  }

  void _saveEdit() {
    final count = int.tryParse(_countCtrl.text.trim());
    widget.onUpdateProposal?.call(
      prompt: _promptCtrl.text.trim(),
      count: count == null ? widget.proposal.count : count.clamp(1, 4),
      size: _sizeCtrl.text.trim().isEmpty
          ? widget.proposal.size
          : _sizeCtrl.text.trim(),
    );
    setState(() => _editing = false);
  }

  void _handleConfirm() {
    if (_submitLocked ||
        widget.proposal.status != ImageProposalStatus.pending) {
      return;
    }
    _submitLocked = true;
    setState(() {});
    widget.onConfirm?.call();
  }

  void _handleRetryDownload() {
    if (_retryLocked) return;
    setState(() => _retryLocked = true);
    widget.onRetryDownload?.call();
  }

  Future<void> _handleMatting(GeneratedImage image) async {
    if (!_looksLikeImage(image.bytes)) return;
    final decoded = await _decodeRgba(image.bytes);
    if (!mounted || decoded == null) return;
    final result = await showSpriteMattingDialog(
      context,
      rgba: decoded.rgba,
      width: decoded.width,
      height: decoded.height,
    );
    if (!mounted || result == null) return;
    widget.onMattingApplied?.call(image, result);
  }

  Future<void> _handleRegenerate() async {
    final confirmed = await showAkDialog<bool>(
      context: context,
      builder: (context) => AkDialog(
        title: '重新生成确认',
        size: AkDialogSize.sm,
        content: Text(
          '重新生成会再次调用生图服务，并可能产生新的费用。\n'
          '当前配置：${widget.proposal.serviceDomain} · ${widget.proposal.modelId}',
          style: TextStyle(
            color: AkControlTheme.colorsOf(context).fgSecondary,
            fontSize: 13,
            height: 1.5,
          ),
        ),
        actions: [
          AkButton(
            label: '拒绝',
            variant: AkButtonVariant.ghost,
            onPressed: () => Navigator.of(context).pop(false),
          ),
          AkButton(
            label: '接受',
            variant: AkButtonVariant.primary,
            onPressed: () => Navigator.of(context).pop(true),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      widget.onRegenerate?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final proposal = widget.proposal;
    final status = proposal.status;
    return AkCard(
      padding: const EdgeInsets.all(AkSpacing.s3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(context),
          const SizedBox(height: AkSpacing.s2),
          _buildMeta(context),
          const SizedBox(height: AkSpacing.s2),
          if (_editing) _buildEditor(context) else _buildPrompt(context),
          if (proposal.references.isNotEmpty) ...[
            const SizedBox(height: AkSpacing.s2),
            _buildReferences(context),
          ],
          if (proposal.transparentFallbackNote != null) ...[
            const SizedBox(height: AkSpacing.s2),
            AkNotice(
              text: proposal.transparentFallbackNote!,
              tone: AkNoticeTone.info,
              icon: Icons.info_outline,
            ),
          ],
          const SizedBox(height: AkSpacing.s2),
          ..._buildStatusSection(context, c, status),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final proposal = widget.proposal;
    return Wrap(
      spacing: AkSpacing.s2,
      runSpacing: AkSpacing.s1,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Icon(
          Icons.image_outlined,
          size: 18,
          color: AkControlTheme.colorsOf(context).accent,
        ),
        Text(
          '图片生成提议',
          style: TextStyle(
            color: AkControlTheme.colorsOf(context).fg,
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
        AkTag(_usageLabel(proposal.usage), tone: AkTagTone.accentSoft),
        AkTag(
          proposal.mode == ImageGenMode.edits
              ? '/images/edits'
              : '/images/generations',
          tone: proposal.mode == ImageGenMode.edits
              ? AkTagTone.accent
              : AkTagTone.outline,
        ),
        AkTag(
          _statusLabel(proposal.status),
          tone: _statusTone(proposal.status),
        ),
        if (proposal.transparentRequested)
          const AkTag('透明背景', tone: AkTagTone.outline),
      ],
    );
  }

  Widget _buildMeta(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final proposal = widget.proposal;
    return Wrap(
      spacing: AkSpacing.s2,
      runSpacing: AkSpacing.s1,
      children: [
        _MetaText('目标分镜：${proposal.targetBeatRef}'),
        _MetaText('尺寸：${proposal.size}'),
        _MetaText('数量：${proposal.count} 张'),
        _MetaText('模型：${proposal.modelId}'),
        _MetaText('服务：${proposal.serviceDomain}'),
        if (proposal.quality != null) _MetaText('质量：${proposal.quality}'),
        _MetaText('预计费用：${proposal.estimatedCostNote}'),
        Text(
          proposal.mode == ImageGenMode.edits
              ? '参考图编辑模式：/images/edits'
              : '文生图模式：/images/generations',
          style: TextStyle(color: c.accent, fontSize: 12),
        ),
      ],
    );
  }

  Widget _buildPrompt(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return Container(
      padding: const EdgeInsets.all(AkSpacing.s2),
      decoration: BoxDecoration(
        color: c.bgSurface2,
        border: Border.all(color: c.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text('提示词', style: TextStyle(color: c.fgMuted, fontSize: 11)),
              const Spacer(),
              if (widget.proposal.status == ImageProposalStatus.pending)
                AkIconButton(
                  key: const Key('image-proposal-edit'),
                  icon: Icons.edit_outlined,
                  tooltip: '编辑提示词与参考图',
                  size: AkControlSize.xs,
                  onPressed: _openEditor,
                ),
            ],
          ),
          const SizedBox(height: 4),
          SelectableText(
            widget.proposal.prompt,
            style: TextStyle(color: c.fg, fontSize: 13, height: 1.45),
          ),
        ],
      ),
    );
  }

  Widget _buildEditor(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AkInput(
          key: const Key('image-proposal-prompt-input'),
          controller: _promptCtrl,
          labelText: '提示词',
          hintText: '描述要生成的画面',
          maxLines: 4,
          minLines: 2,
        ),
        const SizedBox(height: AkSpacing.s2),
        Row(
          children: [
            Expanded(
              child: AkInput(
                key: const Key('image-proposal-count-input'),
                controller: _countCtrl,
                labelText: '生成张数（1-4）',
                keyboardType: TextInputType.number,
              ),
            ),
            const SizedBox(width: AkSpacing.s2),
            Expanded(
              child: AkInput(
                key: const Key('image-proposal-size-input'),
                controller: _sizeCtrl,
                labelText: '尺寸',
                hintText: '如 1024x1024',
              ),
            ),
          ],
        ),
        const SizedBox(height: AkSpacing.s2),
        Wrap(
          spacing: AkSpacing.s2,
          runSpacing: AkSpacing.s1,
          children: [
            AkButton(
              key: const Key('image-proposal-add-reference'),
              label: '添加参考图',
              icon: Icons.add_photo_alternate_outlined,
              size: AkControlSize.sm,
              onPressed: widget.onAddReference,
            ),
            for (final ref in widget.proposal.references)
              AkChip(
                key: Key('image-proposal-remove-ref-${ref.refId}'),
                label: '移除 ${ref.label.isEmpty ? ref.refId : ref.label}',
                icon: Icons.close,
                onTap: widget.onRemoveReference == null
                    ? null
                    : () => widget.onRemoveReference!(ref.refId),
              ),
          ],
        ),
        const SizedBox(height: AkSpacing.s2),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            AkButton(
              label: '取消编辑',
              variant: AkButtonVariant.ghost,
              size: AkControlSize.sm,
              onPressed: () => setState(() => _editing = false),
            ),
            const SizedBox(width: AkSpacing.s2),
            AkButton(
              key: const Key('image-proposal-save-edit'),
              label: '应用修改',
              variant: AkButtonVariant.primary,
              size: AkControlSize.sm,
              onPressed: widget.onUpdateProposal == null ? null : _saveEdit,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildReferences(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final refs = widget.proposal.references;
    return Container(
      padding: const EdgeInsets.all(AkSpacing.s2),
      decoration: BoxDecoration(
        color: c.bgSurface2,
        border: Border.all(color: c.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                '参考图（${refs.length}）',
                style: TextStyle(
                  color: c.fg,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              if (widget.onAddReference != null)
                AkButton(
                  label: '添加参考图',
                  icon: Icons.add,
                  size: AkControlSize.xs,
                  variant: AkButtonVariant.ghost,
                  onPressed: widget.onAddReference,
                ),
            ],
          ),
          const SizedBox(height: AkSpacing.s1),
          for (final ref in refs)
            _ReferenceRow(
              reference: ref,
              onRemove: widget.onRemoveReference == null
                  ? null
                  : () => widget.onRemoveReference!(ref.refId),
            ),
        ],
      ),
    );
  }

  List<Widget> _buildStatusSection(
    BuildContext context,
    _AkColorsLike c,
    ImageProposalStatus status,
  ) {
    switch (status) {
      case ImageProposalStatus.pending:
        return [
          AkNotice(
            text: widget.proposal.mode == ImageGenMode.edits
                ? '尚未确认：确认后才会通过 /images/edits 发送参考图并调用生图服务。'
                : '尚未确认：确认后才会调用生图服务并可能产生费用。',
            tone: AkNoticeTone.info,
            icon: Icons.pending_actions_outlined,
          ),
          const SizedBox(height: AkSpacing.s2),
          if (widget.failure != null) ...[
            const SizedBox(height: AkSpacing.s2),
            AkNotice(
              text: _failureText('确认失败'),
              tone: AkNoticeTone.danger,
              icon: Icons.error_outline,
            ),
          ],
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              AkButton(
                key: const Key('image-proposal-skip'),
                label: '拒绝',
                variant: AkButtonVariant.ghost,
                onPressed: widget.onSkip,
              ),
              const SizedBox(width: AkSpacing.s2),
              AkButton(
                key: const Key('image-proposal-confirm'),
                label: '接受',
                variant: AkButtonVariant.primary,
                loading: _submitLocked,
                onPressed: _handleConfirm,
              ),
            ],
          ),
        ];
      case ImageProposalStatus.inFlight:
        return [
          AkNotice(
            text: '正在生成（请求已发送），请勿重复提交；等待结果返回或取消。',
            tone: AkNoticeTone.info,
            icon: Icons.hourglass_top,
          ),
          const SizedBox(height: AkSpacing.s2),
          Row(
            children: [
              const AkSpinner(size: 18, semanticsLabel: '正在生成图片'),
              const SizedBox(width: AkSpacing.s2),
              Expanded(
                child: Text(
                  '生成中…',
                  style: TextStyle(color: c.fgSecondary, fontSize: 13),
                ),
              ),
              AkButton(
                key: const Key('image-proposal-cancel-inflight'),
                label: '取消',
                variant: AkButtonVariant.danger,
                onPressed: widget.onCancel,
              ),
            ],
          ),
        ];
      case ImageProposalStatus.completed:
        return _buildCompleted(context, c);
      case ImageProposalStatus.failed:
        return [
          AkNotice(
            text: _failureText('生成失败'),
            tone: AkNoticeTone.danger,
            icon: Icons.error_outline,
          ),
          const SizedBox(height: AkSpacing.s2),
          Wrap(
            spacing: AkSpacing.s2,
            children: [
              AkButton(
                key: const Key('image-proposal-reedit'),
                label: '重新编辑',
                icon: Icons.edit_outlined,
                variant: AkButtonVariant.primary,
                onPressed: () {
                  widget.onReEdit?.call();
                  _openEditor();
                },
              ),
              AkButton(
                label: '跳过',
                variant: AkButtonVariant.ghost,
                onPressed: widget.onSkip,
              ),
            ],
          ),
        ];
      case ImageProposalStatus.downloadFailed:
        return [
          AkNotice(
            text: _downloadFailureText(),
            tone: AkNoticeTone.danger,
            icon: Icons.cloud_off_outlined,
          ),
          const SizedBox(height: AkSpacing.s2),
          Wrap(
            spacing: AkSpacing.s2,
            children: [
              AkButton(
                key: const Key('image-proposal-retry-download'),
                label: '重试下载',
                icon: Icons.refresh,
                variant: AkButtonVariant.primary,
                loading: _retryLocked,
                onPressed: _retryLocked ? null : _handleRetryDownload,
              ),
              AkButton(
                key: const Key('image-proposal-abandon'),
                label: '放弃',
                variant: AkButtonVariant.ghost,
                onPressed: widget.onAbandon ?? widget.onSkip,
              ),
            ],
          ),
        ];
      case ImageProposalStatus.unknownBilling:
        return [
          const AkNotice(
            text: '结果未知，可能已计费，请勿重复提交。请先检查服务端记录后再决定下一步。',
            tone: AkNoticeTone.danger,
            icon: Icons.report_problem_outlined,
          ),
          const SizedBox(height: AkSpacing.s2),
          Align(
            alignment: Alignment.centerLeft,
            child: AkButton(
              key: const Key('image-proposal-abandon'),
              label: '放弃',
              variant: AkButtonVariant.ghost,
              onPressed: widget.onAbandon ?? widget.onSkip,
            ),
          ),
        ];
      case ImageProposalStatus.rejected:
      case ImageProposalStatus.expired:
      case ImageProposalStatus.cancelled:
        return [
          AkNotice(
            text: _statusLabel(status),
            tone: AkNoticeTone.info,
            icon: Icons.info_outline,
          ),
          const SizedBox(height: AkSpacing.s2),
          Align(
            alignment: Alignment.centerLeft,
            child: AkButton(
              key: const Key('image-proposal-close'),
              label: '关闭',
              variant: AkButtonVariant.ghost,
              onPressed: widget.onDiscard ?? widget.onSkip,
            ),
          ),
        ];
    }
  }

  List<Widget> _buildCompleted(BuildContext context, _AkColorsLike c) {
    final images = widget.images;
    final selected = images.isEmpty
        ? null
        : images[_selectedImage.clamp(0, images.length - 1)];
    final mattingImage =
        selected != null &&
            _canMatting &&
            (_detections[selected.sha256]?.hasSolidBackground ?? false)
        ? selected
        : null;
    return [
      if (images.isNotEmpty) ...[
        Row(
          children: [
            Expanded(
              child: Text(
                '生成结果（${images.length} 张）',
                style: TextStyle(
                  color: c.fg,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (mattingImage != null)
              AkButton(
                key: Key('image-proposal-matting-${mattingImage.sha256}'),
                label: '边缘去底',
                icon: Icons.auto_fix_high_outlined,
                variant: AkButtonVariant.ghost,
                size: AkControlSize.xs,
                onPressed: () => _handleMatting(mattingImage),
              ),
            if (widget.onRegenerate != null) ...[
              if (mattingImage != null) const SizedBox(width: AkSpacing.s1),
              AkIconButton(
                key: const Key('image-proposal-regenerate'),
                icon: Icons.refresh,
                tooltip: '重新生成',
                size: AkControlSize.xs,
                onPressed: _handleRegenerate,
              ),
            ],
          ],
        ),
        const SizedBox(height: AkSpacing.s2),
        Wrap(
          spacing: AkSpacing.s2,
          runSpacing: AkSpacing.s2,
          children: [
            for (var i = 0; i < images.length; i++)
              _GeneratedImageTile(
                key: Key('image-proposal-image-$i'),
                image: images[i],
                index: i,
                selected: i == _selectedImage.clamp(0, images.length - 1),
                onTap: () => setState(() => _selectedImage = i),
              ),
          ],
        ),
        const SizedBox(height: AkSpacing.s2),
      ] else
        AkNotice(
          text: '生图已完成，但当前未附带可预览的图片。',
          tone: AkNoticeTone.warning,
          icon: Icons.image_not_supported_outlined,
        ),
      Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          AkButton(
            key: const Key('image-proposal-discard'),
            label: '拒绝',
            variant: AkButtonVariant.ghost,
            onPressed: widget.onDiscard ?? widget.onSkip,
          ),
          const SizedBox(width: AkSpacing.s2),
          AkButton(
            key: const Key('image-proposal-apply'),
            label: '接受',
            variant: AkButtonVariant.primary,
            onPressed: selected == null
                ? null
                : () => widget.onApplyToBeat?.call(selected),
          ),
        ],
      ),
    ];
  }

  String _failureText(String prefix) {
    final failure = widget.failure;
    if (failure == null) return prefix;
    final code = failure.statusCode != null
        ? 'HTTP ${failure.statusCode} · ${failure.errorCode}'
        : failure.errorCode;
    return '$prefix（$code）：${failure.sanitizedMessage}';
  }

  String _downloadFailureText() {
    final failure = widget.failure;
    final host = widget.downloadHost;
    final parts = <String>[];
    if (host != null && host.isNotEmpty) parts.add('下载主机：$host');
    if (failure != null) {
      parts.add(
        failure.statusCode != null
            ? '状态：HTTP ${failure.statusCode}'
            : '状态：${failure.errorCode}',
      );
      parts.add(failure.sanitizedMessage);
    }
    if (parts.isEmpty) return '下载生成结果失败，请重试下载。';
    return '${parts.join(' · ')}。本次生成已成功，无需重新生成；请仅重试下载或放弃。';
  }

  static String _usageLabel(ImageUsageKind usage) => switch (usage) {
    ImageUsageKind.background => '背景',
    ImageUsageKind.cg => 'CG',
    ImageUsageKind.character => '立绘',
    ImageUsageKind.prop => '道具',
  };

  static String _statusLabel(ImageProposalStatus status) => switch (status) {
    ImageProposalStatus.pending => '待确认',
    ImageProposalStatus.inFlight => '生成中',
    ImageProposalStatus.completed => '已完成',
    ImageProposalStatus.rejected => '已拒绝',
    ImageProposalStatus.expired => '已过期',
    ImageProposalStatus.failed => '生成失败',
    ImageProposalStatus.downloadFailed => '下载失败',
    ImageProposalStatus.unknownBilling => '结果未知',
    ImageProposalStatus.cancelled => '已取消',
  };

  static AkTagTone _statusTone(ImageProposalStatus status) => switch (status) {
    ImageProposalStatus.pending => AkTagTone.accentSoft,
    ImageProposalStatus.inFlight => AkTagTone.accent,
    ImageProposalStatus.completed => AkTagTone.successSoft,
    ImageProposalStatus.rejected ||
    ImageProposalStatus.expired ||
    ImageProposalStatus.cancelled => AkTagTone.subtle,
    ImageProposalStatus.failed ||
    ImageProposalStatus.downloadFailed ||
    ImageProposalStatus.unknownBilling => AkTagTone.dangerSoft,
  };
}

class _DecodedRgba {
  const _DecodedRgba(this.rgba, this.width, this.height);
  final Uint8List rgba;
  final int width;
  final int height;
}

class _MetaText extends StatelessWidget {
  const _MetaText(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return Text(text, style: TextStyle(color: c.fgSecondary, fontSize: 12));
  }
}

class _ReferenceRow extends StatelessWidget {
  const _ReferenceRow({required this.reference, this.onRemove});

  final ImageReferenceInput reference;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final source = switch (reference.sourceType) {
      ImageReferenceSource.userAttachment => '用户文件',
      ImageReferenceSource.importedAsset => '已导入素材',
      ImageReferenceSource.officialAsset => '官方素材',
    };
    final sha = reference.sha256;
    return Container(
      margin: const EdgeInsets.only(top: AkSpacing.s1),
      padding: const EdgeInsets.all(AkSpacing.s1),
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border.all(color: c.borderSubtle),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 56,
            height: 56,
            child: _ReferenceThumb(reference: reference),
          ),
          const SizedBox(width: AkSpacing.s2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: AkSpacing.s1,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      reference.label.isEmpty
                          ? reference.refId
                          : reference.label,
                      style: TextStyle(
                        color: c.fg,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    AkTag(source, tone: AkTagTone.outline),
                    AkTag('角色：${reference.role}', tone: AkTagTone.subtle),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '尺寸：${reference.width ?? '?'} × ${reference.height ?? '?'}'
                  '${reference.mimeType != null ? ' · ${reference.mimeType}' : ''}',
                  style: TextStyle(color: c.fgSecondary, fontSize: 11),
                ),
                Text(
                  'SHA-256 摘要：${sha == null ? '—' : sha.substring(0, sha.length.clamp(0, 12))}',
                  style: TextStyle(color: c.fgMuted, fontSize: 11),
                ),
              ],
            ),
          ),
          if (onRemove != null)
            AkButton(
              label: '移除',
              icon: Icons.close,
              size: AkControlSize.xs,
              variant: AkButtonVariant.ghost,
              onPressed: onRemove,
            ),
        ],
      ),
    );
  }
}

class _ReferenceThumb extends StatelessWidget {
  const _ReferenceThumb({required this.reference});
  final ImageReferenceInput reference;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final bytes = reference.bytes;
    if (bytes != null && _hasImageMagic(bytes)) {
      return Image.memory(
        bytes,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => _placeholder(c),
      );
    }
    return _placeholder(c);
  }

  Widget _placeholder(_AkColorsLike c) {
    return Container(
      color: c.bgSurface2,
      alignment: Alignment.center,
      child: Icon(Icons.image_outlined, size: 20, color: c.fgMuted),
    );
  }
}

class _GeneratedImageTile extends StatelessWidget {
  const _GeneratedImageTile({
    super.key,
    required this.image,
    required this.index,
    required this.selected,
    required this.onTap,
  });

  final GeneratedImage image;
  final int index;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 136,
        padding: const EdgeInsets.all(AkSpacing.s1),
        decoration: BoxDecoration(
          color: c.bgSurface2,
          border: Border.all(
            color: selected ? c.accent : c.borderSubtle,
            width: selected ? 2 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 96,
              child: CustomPaint(
                painter: _CheckerboardPainter(
                  light: c.bgCanvas.computeLuminance() < 0.5,
                ),
                child: _hasImageMagic(image.bytes)
                    ? Image.memory(
                        image.bytes,
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) =>
                            Icon(Icons.broken_image_outlined, color: c.fgMuted),
                      )
                    : Icon(Icons.image_outlined, color: c.fgMuted),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '结果 ${index + 1}${selected ? '（已选）' : ''}',
              style: TextStyle(color: c.fg, fontSize: 11),
              textAlign: TextAlign.center,
            ),
            Text(
              image.mimeType,
              style: TextStyle(color: c.fgMuted, fontSize: 10),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _CheckerboardPainter extends CustomPainter {
  const _CheckerboardPainter({required this.light});

  final bool light;

  @override
  void paint(Canvas canvas, Size size) {
    final a = light ? const Color(0xFFD9D9D9) : const Color(0xFF3A3D42);
    final b = light ? const Color(0xFFBFC2C6) : const Color(0xFF2A2D31);
    const cell = 10.0;
    final paint = Paint();
    for (double y = 0; y < size.height; y += cell) {
      for (double x = 0; x < size.width; x += cell) {
        paint.color = ((x / cell).floor() + (y / cell).floor()).isEven ? a : b;
        canvas.drawRect(Rect.fromLTWH(x, y, cell, cell), paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _CheckerboardPainter oldDelegate) =>
      oldDelegate.light != light;
}

bool _hasImageMagic(Uint8List bytes) {
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    return true;
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return true;
  }
  return false;
}

/// 仅用于避免在多个私有组件中重复写 `AkControlTheme.colorsOf(context)` 的类型。
typedef _AkColorsLike = AkSemantic;

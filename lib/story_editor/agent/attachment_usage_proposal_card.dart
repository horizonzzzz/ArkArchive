import 'dart:typed_data';

import 'package:arknights_story_player/app/theme/ak_control_theme.dart';
import 'package:arknights_story_player/app/theme/components/components.dart';
import 'package:arknights_story_player/app/theme/tokens/tokens.dart';
import 'package:material_ui/material_ui.dart';

/// 附件用途升级确认卡：把仅用于理解参考的附件切换为作品素材。
///
/// 纯展示组件，不依赖控制器；由调用方根据 [isPending] 切换双按钮与状态提示。
class AttachmentUsageProposalCard extends StatelessWidget {
  const AttachmentUsageProposalCard({
    super.key,
    required this.fileName,
    required this.mimeType,
    this.thumbnailBytes,
    this.targetBeatRef,
    this.assetCategory,
    this.reason,
    this.statusLabel,
    this.isPending = true,
    this.onAccept,
    this.onReject,
  });

  final String fileName;
  final String mimeType;
  final Uint8List? thumbnailBytes;
  final String? targetBeatRef;
  final String? assetCategory;
  final String? reason;
  final String? statusLabel;
  final bool isPending;
  final VoidCallback? onAccept;
  final VoidCallback? onReject;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final hasCategory = assetCategory != null && assetCategory!.trim().isNotEmpty;
    final hasReason = reason != null && reason!.trim().isNotEmpty;
    final hasBeat = targetBeatRef != null && targetBeatRef!.trim().isNotEmpty;

    return AkCard(
      padding: const EdgeInsets.all(AkSpacing.s3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '将附件加入作品？',
            style: TextStyle(
              color: c.fg,
              fontSize: AkTypography.md,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: AkSpacing.s2),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildThumbnail(c),
              const SizedBox(width: AkSpacing.s3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      fileName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: c.fg,
                        fontSize: AkTypography.sm,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      mimeType,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.fgMuted, fontSize: 11),
                    ),
                    if (hasCategory || hasBeat) ...[
                      const SizedBox(height: AkSpacing.s1),
                      Wrap(
                        spacing: AkSpacing.s1,
                        runSpacing: AkSpacing.s1,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (hasCategory)
                            AkTag(assetCategory!, tone: AkTagTone.accentSoft),
                          if (hasBeat)
                            AkTag(
                              '目标分镜：$targetBeatRef',
                              tone: AkTagTone.subtle,
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AkSpacing.s2),
          Container(
            padding: const EdgeInsets.all(AkSpacing.s2),
            color: c.bgInset,
            child: Text(
              '当前仅用于『理解参考』，接受后将切换为『加入作品』并导入素材库',
              style: TextStyle(
                color: c.fgSecondary,
                fontSize: AkTypography.sm,
                height: 1.5,
              ),
            ),
          ),
          if (hasReason) ...[
            const SizedBox(height: AkSpacing.s2),
            Text(
              reason!,
              style: TextStyle(
                color: c.fgSecondary,
                fontSize: AkTypography.sm,
                height: 1.5,
              ),
            ),
          ],
          const SizedBox(height: AkSpacing.s2),
          if (isPending)
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                AkButton(
                  key: const Key('attachment-usage-reject'),
                  label: '拒绝',
                  variant: AkButtonVariant.ghost,
                  onPressed: onReject,
                ),
                const SizedBox(width: AkSpacing.s2),
                AkButton(
                  key: const Key('attachment-usage-accept'),
                  label: '接受',
                  variant: AkButtonVariant.primary,
                  onPressed: onAccept,
                ),
              ],
            )
          else
            AkNotice(
              text: statusLabel ?? '已处理',
              tone: AkNoticeTone.info,
              icon: Icons.info_outline,
            ),
        ],
      ),
    );
  }

  Widget _buildThumbnail(AkSemantic c) {
    final fallback = ColoredBox(
      color: c.bgSurface2,
      child: Icon(Icons.insert_drive_file_outlined, size: 24, color: c.fgMuted),
    );
    return Container(
      width: 56,
      height: 56,
      clipBehavior: Clip.hardEdge,
      decoration: BoxDecoration(
        color: c.bgSurface2,
        border: Border.all(color: c.borderSubtle),
        borderRadius: AkRadius.none,
      ),
      child: thumbnailBytes != null
          ? Image.memory(
              thumbnailBytes!,
              width: 56,
              height: 56,
              fit: BoxFit.cover,
              errorBuilder: (context, error, stackTrace) => fallback,
            )
          : fallback,
    );
  }
}

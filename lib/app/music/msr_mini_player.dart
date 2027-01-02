import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/media/hycdn_image.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';

import 'msr_audio_controller.dart';

/// 全局 44px 紧凑迷你播放条：仅在存在活跃塞壬唱片播放队列时出现。
class MsrMiniPlayer extends StatelessWidget {
  const MsrMiniPlayer({
    super.key,
    required this.controller,
    required this.store,
    required this.onOpenPlayer,
    this.bottomSafeArea = false,
  });

  final MsrAudioController controller;
  final AssetStore store;
  final VoidCallback onOpenPlayer;
  final bool bottomSafeArea;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) {
      final track = controller.currentTrack;
      if (track == null) return const SizedBox.shrink();
      final c = AkControlTheme.colorsOf(context);
      final durationMs = controller.duration.inMilliseconds;
      final progress = durationMs > 0
          ? (controller.position.inMilliseconds / durationMs).clamp(0.0, 1.0)
          : (controller.isLoading ? null : 0.0);
      final subtitle = controller.error != null
          ? controller.error!
          : controller.isLoading
          ? '正在缓冲音频…'
          : (controller.activeLyricText ??
                (track.albumName.isNotEmpty
                    ? '${track.artistLabel} · ${track.albumName}'
                    : track.artistLabel));

      final bar = Container(
        key: const Key('msr-mini-player'),
        decoration: BoxDecoration(
          color: c.bgSurface,
          border: Border(top: BorderSide(color: c.border)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AkProgress(
              value: progress,
              height: 2,
              semanticsLabel: '当前曲目播放进度',
            ),
            SizedBox(
              height: 44,
              child: Row(
                children: [
                  Expanded(
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: onOpenPlayer,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: Row(
                            children: [
                              Container(
                                width: 32,
                                height: 32,
                                decoration: BoxDecoration(
                                  border: Border.all(color: c.borderSubtle),
                                ),
                                child: HycdnImage(
                                  store: store,
                                  url: track.coverUrl,
                                  fallbackLabel: '',
                                  fallbackIcon: Icons.album_outlined,
                                  cacheWidth: 120,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Flexible(
                                          child: Text(
                                            track.name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: AkTypography.sm,
                                              fontWeight: FontWeight.w700,
                                              color: c.fg,
                                              height: 1.2,
                                            ),
                                          ),
                                        ),
                                        if (controller.isPlayingOfflineFile) ...[
                                          const SizedBox(width: 6),
                                          const AkTag(
                                            '离线',
                                            tone: AkTagTone.accentSoft,
                                          ),
                                        ],
                                      ],
                                    ),
                                    Text(
                                      subtitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: AkTypography.xs,
                                        color: controller.error != null
                                            ? c.danger
                                            : c.fgMuted,
                                        height: 1.2,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (controller.isLoading)
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 8),
                      child: AkSpinner(size: 16),
                    )
                  else
                    AkIconButton(
                      key: const Key('msr-mini-toggle'),
                      size: AkControlSize.sm,
                      tooltip: controller.isPlaying ? '暂停' : '播放',
                      icon: controller.isPlaying
                          ? Icons.pause
                          : Icons.play_arrow,
                      onPressed: () => unawaited(controller.togglePlayPause()),
                    ),
                  AkIconButton(
                    key: const Key('msr-mini-next'),
                    size: AkControlSize.sm,
                    tooltip: '下一曲',
                    icon: Icons.skip_next,
                    onPressed: controller.queue.length > 1
                        ? () => unawaited(controller.next())
                        : null,
                  ),
                  AkIconButton(
                    key: const Key('msr-mini-close'),
                    size: AkControlSize.sm,
                    tooltip: '关闭播放器',
                    icon: Icons.close,
                    onPressed: () => unawaited(controller.stopAndClear()),
                  ),
                  const SizedBox(width: 4),
                ],
              ),
            ),
          ],
        ),
      );
      return bottomSafeArea ? SafeArea(top: false, child: bar) : bar;
    },
  );
}

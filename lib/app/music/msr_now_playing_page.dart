import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/collections/collections_model.dart';
import 'package:arknights_story_player/app/collections/collections_store.dart';
import 'package:arknights_story_player/app/collections/quote_editor_dialog.dart';
import 'package:arknights_story_player/app/media/hycdn_image.dart';
import 'package:arknights_story_player/app/media/media_favorites_store.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';

import 'lrc_parser.dart';
import 'msr_audio_controller.dart';
import 'msr_models.dart';
import 'msr_repository.dart';

/// 塞壬唱片完整播放与 LRC 歌词同步页。
class MsrNowPlayingPage extends StatefulWidget {
  const MsrNowPlayingPage({
    super.key,
    required this.controller,
    required this.repository,
    required this.store,
    required this.favorites,
    this.collections,
    this.onOpenExternalLink,
  });

  final MsrAudioController controller;
  final MsrRepository repository;
  final AssetStore store;
  final MediaFavoritesStore favorites;
  final CollectionsStore? collections;
  final Future<void> Function(Uri uri)? onOpenExternalLink;

  @override
  State<MsrNowPlayingPage> createState() => _MsrNowPlayingPageState();
}

class _MsrNowPlayingPageState extends State<MsrNowPlayingPage> {
  double? _scrubMs;
  bool _mobileShowLyrics = false;
  int _lastScrolledLyricIndex = -1;
  String? _lastTrackCid;
  final Map<int, GlobalKey> _lyricKeys = <int, GlobalKey>{};
  DateTime? _manualScrollUntil;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onPlayerUpdate);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onPlayerUpdate);
    super.dispose();
  }

  void _onPlayerUpdate() {
    if (!mounted) return;
    final track = widget.controller.currentTrack;
    if (track?.cid != _lastTrackCid) {
      _lastTrackCid = track?.cid;
      _lastScrolledLyricIndex = -1;
      _lyricKeys.clear();
      _scrubMs = null;
    }
    final activeIdx = widget.controller.activeLyricIndex;
    if (activeIdx >= 0 && activeIdx != _lastScrolledLyricIndex) {
      _lastScrolledLyricIndex = activeIdx;
      final now = DateTime.now();
      if (_manualScrollUntil == null || now.isAfter(_manualScrollUntil!)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final key = _lyricKeys[activeIdx];
          final ctx = key?.currentContext;
          if (ctx != null) {
            Scrollable.ensureVisible(
              ctx,
              alignment: 0.4,
              duration: AkMotion.duration(context, AkMotion.normal),
              curve: Curves.easeOutCubic,
            );
          }
        });
      }
    }
  }

  String _formatDuration(Duration d) {
    final totalSec = d.inSeconds < 0 ? 0 : d.inSeconds;
    final min = totalSec ~/ 60;
    final sec = totalSec % 60;
    return '${min.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}';
  }

  IconData _playModeIcon(MsrPlayMode mode) => switch (mode) {
    MsrPlayMode.sequence => Icons.repeat,
    MsrPlayMode.repeatOne => Icons.repeat_one,
    MsrPlayMode.shuffle => Icons.shuffle,
  };

  String _playModeLabel(MsrPlayMode mode) => switch (mode) {
    MsrPlayMode.sequence => '列表循环',
    MsrPlayMode.repeatOne => '单曲循环',
    MsrPlayMode.shuffle => '随机播放',
  };

  Future<void> _copyLyric(MsrQueueTrack track, LrcLine line) async {
    try {
      await Clipboard.setData(
        ClipboardData(text: '【塞壬唱片 · ${track.name}】\n${line.text}'),
      );
      if (mounted) {
        AkToast.show(context, '已复制歌词', tone: AkToastTone.success);
      }
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '复制失败，请重试', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _bookmarkLyric(MsrQueueTrack track, LrcLine line) async {
    final collections = widget.collections;
    if (collections == null) return;
    final source = track.albumName.isEmpty
        ? '塞壬唱片 · ${track.name}'
        : '塞壬唱片 · ${track.albumName} · ${track.name}';
    final result = await showQuoteEditorDialog(
      context: context,
      sourceLabel: source,
      selectedLines: [QuoteLine(type: 'narration', text: line.text)],
      suggestedTags: collections.allTags,
      doctorName: widget.store.playbackSettings.effectiveDoctorName,
    );
    if (result == null || !mounted) return;
    try {
      await collections.saveQuote(
        storyPath: 'msr://song/${track.cid}',
        chapterName: track.albumName.isEmpty ? '塞壬唱片' : track.albumName,
        storyTitle: track.name,
        lines: result.lines,
        note: result.note,
        tags: result.tags,
      );
      if (mounted) {
        AkToast.show(context, '已收藏到台词摘录本', tone: AkToastTone.success);
      }
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '摘录保存失败，请稍后重试', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _toggleOfflineCache(MsrQueueTrack track) async {
    if (widget.repository.isSongCached(track.cid)) {
      await widget.repository.removeCachedSong(track.cid);
      if (mounted) {
        AkToast.show(context, '已删除离线音频「${track.name}」');
      }
      return;
    }
    if (widget.repository.isSongCaching(track.cid)) return;
    final confirmed = await showAkDialog<bool>(
      context: context,
      builder: (dialogContext) => AkDialog(
        size: AkDialogSize.sm,
        title: '离线缓存曲目',
        content: Text(
          '塞壬唱片官方音源多为无损 WAV 格式，单首通常占 50~70 MB 空间。确认缓存「${track.name}」到本地离线目录吗？',
        ),
        actions: [
          AkButton(
            variant: AkButtonVariant.ghost,
            size: AkControlSize.sm,
            label: '取消',
            onPressed: () => Navigator.pop(dialogContext, false),
          ),
          AkButton(
            variant: AkButtonVariant.primary,
            size: AkControlSize.sm,
            label: '开始缓存',
            onPressed: () => Navigator.pop(dialogContext, true),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final cached = await widget.repository.cacheSong(track);
      if (mounted) {
        final mb = (cached.bytes / (1024 * 1024)).toStringAsFixed(1);
        AkToast.show(
          context,
          '已离线缓存「${track.name}」（$mb MB）',
          tone: AkToastTone.success,
        );
      }
    } catch (error) {
      if (mounted) {
        AkToast.show(context, '离线缓存失败：$error', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _openQueueSheet() async {
    final queue = widget.controller.queue;
    if (queue.isEmpty) return;
    await showAkDialog<void>(
      context: context,
      builder: (dialogContext) => AnimatedBuilder(
        animation: widget.controller,
        builder: (context, _) {
          final c = AkControlTheme.colorsOf(context);
          final items = widget.controller.queue;
          return AkDialog(
            title: '播放队列（${items.length}）',
            size: AkDialogSize.md,
            actions: [
              AkButton(
                variant: AkButtonVariant.ghost,
                size: AkControlSize.sm,
                label: '关闭',
                onPressed: () => Navigator.of(dialogContext).pop(),
              ),
            ],
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 380),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: items.length,
                separatorBuilder: (_, _) =>
                    Divider(height: 1, color: c.borderSubtle),
                itemBuilder: (context, index) {
                  final item = items[index];
                  final active = index == widget.controller.currentIndex;
                  return AkListItem(
                    key: ValueKey('msr-queue-item-${item.cid}'),
                    dense: true,
                    selected: active,
                    leading: Text(
                      '${index + 1}'.padLeft(2, '0'),
                      style: AkTypography.tacticalCode.copyWith(
                        fontSize: AkTypography.xs,
                        color: active ? c.accent : c.fgMuted,
                      ),
                    ),
                    title: Text(
                      item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AkTypography.sm,
                        fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                        color: active ? c.accent : c.fg,
                      ),
                    ),
                    subtitle: Text(
                      item.albumName.isEmpty
                          ? item.artistLabel
                          : '${item.artistLabel} · ${item.albumName}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AkTypography.xs,
                        color: c.fgMuted,
                      ),
                    ),
                    trailing: active
                        ? Icon(Icons.equalizer, size: 16, color: c.accent)
                        : null,
                    onTap: () {
                      Navigator.of(dialogContext).pop();
                      unawaited(widget.controller.playIndex(index));
                    },
                  );
                },
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildLyricsPanel(MsrQueueTrack track) {
    final c = AkControlTheme.colorsOf(context);
    final controller = widget.controller;
    final lyrics = controller.lyrics;

    if (controller.isLoadingLyrics) {
      return const Center(child: AkSpinner(size: 24));
    }

    if (lyrics.isEmpty) {
      final intro = controller.currentAlbumDetail?.intro ?? '';
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.music_note_outlined, size: 32, color: c.fgMuted),
              const SizedBox(height: 10),
              Text(
                '纯音乐或暂无官方同步歌词',
                style: TextStyle(
                  fontSize: AkTypography.base,
                  fontWeight: FontWeight.w600,
                  color: c.fgSecondary,
                ),
              ),
              if (intro.isNotEmpty) ...[
                const SizedBox(height: 16),
                AkPanel(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        '专辑简介',
                        style: AkTypography.overlineStyle.copyWith(
                          color: c.accent,
                        ),
                      ),
                      const SizedBox(height: 8),
                      SelectableText(
                        intro,
                        style: TextStyle(
                          fontSize: AkTypography.md,
                          height: AkTypography.lhBody,
                          color: c.fgSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    final activeIdx = controller.activeLyricIndex;
    return NotificationListener<UserScrollNotification>(
      onNotification: (_) {
        _manualScrollUntil = DateTime.now().add(const Duration(seconds: 4));
        return false;
      },
      child: ListView.builder(
        key: Key('msr-lyrics-list-${track.cid}'),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
        itemCount: lyrics.lines.length,
        itemBuilder: (context, index) {
          final line = lyrics.lines[index];
          final active = index == activeIdx;
          final lineKey = _lyricKeys.putIfAbsent(index, GlobalKey.new);
          return Padding(
            key: lineKey,
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: AkContextMenuRegion<String>(
              enableLongPress: true,
              mobileSheetTitle: '歌词操作',
              itemBuilder: (context, _) => [
                const AkMenuEntry(
                  value: 'seek',
                  icon: Icons.play_arrow,
                  label: '从此处播放',
                ),
                const AkMenuEntry(
                  value: 'copy',
                  icon: Icons.copy_outlined,
                  label: '复制歌词',
                ),
                if (widget.collections != null)
                  const AkMenuEntry(
                    value: 'bookmark',
                    icon: Icons.bookmark_add_outlined,
                    label: '收藏到台词摘录本',
                  ),
              ],
              onSelected: (action) => switch (action) {
                'seek' => unawaited(controller.seek(line.timestamp)),
                'copy' => unawaited(_copyLyric(track, line)),
                'bookmark' => unawaited(_bookmarkLyric(track, line)),
                _ => null,
              },
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => unawaited(controller.seek(line.timestamp)),
                  child: AnimatedContainer(
                    duration: AkMotion.duration(context, AkMotion.fast),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: active ? c.accentSubtle : Colors.transparent,
                      border: Border(
                        left: BorderSide(
                          color: active ? c.accent : Colors.transparent,
                          width: 2,
                        ),
                      ),
                    ),
                    child: Text(
                      line.text,
                      style: TextStyle(
                        fontSize: active ? AkTypography.lg : AkTypography.md,
                        fontWeight: active ? FontWeight.w700 : FontWeight.w400,
                        color: active ? c.accent : c.fgSecondary,
                        height: 1.55,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildControlsSection(MsrQueueTrack track, {required bool wide}) {
    final c = AkControlTheme.colorsOf(context);
    final controller = widget.controller;
    final durationMs = controller.duration.inMilliseconds;
    final sliderMax = durationMs > 0 ? durationMs.toDouble() : 1.0;
    final currentMs = (_scrubMs ?? controller.position.inMilliseconds.toDouble())
        .clamp(0.0, sliderMax);
    final fav = widget.favorites.isSongFavorited(track.cid);
    final cached = widget.repository.isSongCached(track.cid);
    final caching = widget.repository.isSongCaching(track.cid);
    final mvUrl = controller.currentSongDetail?.mvUrl;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    track.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AkTypography.xl,
                      fontWeight: FontWeight.w700,
                      color: c.fg,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    track.albumName.isEmpty
                        ? track.artistLabel
                        : '${track.artistLabel} · ${track.albumName}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AkTypography.sm,
                      color: c.fgMuted,
                    ),
                  ),
                ],
              ),
            ),
            AkIconButton(
              key: const Key('msr-player-fav-btn'),
              tooltip: fav ? '取消收藏单曲' : '收藏单曲',
              icon: fav ? Icons.favorite : Icons.favorite_border,
              selected: fav,
              onPressed: () => unawaited(widget.favorites.toggleSong(track.cid)),
            ),
            const SizedBox(width: 4),
            if (caching)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 6),
                child: AkSpinner(size: 18),
              )
            else
              AkIconButton(
                key: const Key('msr-player-cache-btn'),
                tooltip: cached ? '已离线缓存（点击移除）' : '离线缓存本曲',
                icon: cached
                    ? Icons.download_done
                    : Icons.download_for_offline_outlined,
                selected: cached,
                onPressed: () => unawaited(_toggleOfflineCache(track)),
              ),
            if (mvUrl != null &&
                mvUrl.isNotEmpty &&
                widget.onOpenExternalLink != null) ...[
              const SizedBox(width: 4),
              AkIconButton(
                tooltip: '打开官方 MV',
                icon: Icons.ondemand_video_outlined,
                onPressed: () =>
                    unawaited(widget.onOpenExternalLink!(Uri.parse(mvUrl))),
              ),
            ],
          ],
        ),
        if (controller.error != null) ...[
          const SizedBox(height: 10),
          AkNotice(
            text: controller.error!,
            tone: AkNoticeTone.danger,
            trailing: AkButton(
              variant: AkButtonVariant.outline,
              size: AkControlSize.xs,
              label: '重试',
              onPressed: () => unawaited(controller.togglePlayPause()),
            ),
          ),
        ],
        const SizedBox(height: 14),
        AkSlider(
          key: const Key('msr-player-seek'),
          value: currentMs,
          min: 0,
          max: sliderMax,
          onChanged: durationMs > 0
              ? (value) => setState(() => _scrubMs = value)
              : null,
          onChangeEnd: durationMs > 0
              ? (value) {
                  setState(() => _scrubMs = null);
                  unawaited(
                    controller.seek(Duration(milliseconds: value.round())),
                  );
                }
              : null,
        ),
        const SizedBox(height: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              _formatDuration(Duration(milliseconds: currentMs.round())),
              style: AkTypography.tabular.copyWith(
                fontSize: AkTypography.xs,
                color: c.fgMuted,
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (controller.isPlayingOfflineFile)
                  const AkTag('本地离线', tone: AkTagTone.accentSoft)
                else
                  const AkTag('在线流式', tone: AkTagTone.subtle),
              ],
            ),
            Text(
              _formatDuration(controller.duration),
              style: AkTypography.tabular.copyWith(
                fontSize: AkTypography.xs,
                color: c.fgMuted,
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            AkIconButton(
              key: const Key('msr-player-mode-btn'),
              tooltip: _playModeLabel(controller.playMode),
              icon: _playModeIcon(controller.playMode),
              onPressed: controller.cyclePlayMode,
            ),
            AkIconButton(
              key: const Key('msr-player-prev-btn'),
              tooltip: '上一曲',
              icon: Icons.skip_previous,
              onPressed: controller.queue.isNotEmpty
                  ? () => unawaited(controller.previous())
                  : null,
            ),
            if (controller.isLoading)
              const SizedBox(
                width: 44,
                height: 44,
                child: Center(child: AkSpinner(size: 24)),
              )
            else
              AkButton(
                key: const Key('msr-player-toggle-btn'),
                variant: AkButtonVariant.primary,
                size: AkControlSize.lg,
                icon: controller.isPlaying ? Icons.pause : Icons.play_arrow,
                label: controller.isPlaying ? '暂停' : '播放',
                onPressed: () => unawaited(controller.togglePlayPause()),
              ),
            AkIconButton(
              key: const Key('msr-player-next-btn'),
              tooltip: '下一曲',
              icon: Icons.skip_next,
              onPressed: controller.queue.length > 1
                  ? () => unawaited(controller.next())
                  : null,
            ),
            AkIconButton(
              key: const Key('msr-player-queue-btn'),
              tooltip: '播放队列',
              icon: Icons.queue_music,
              onPressed: () => unawaited(_openQueueSheet()),
            ),
          ],
        ),
        if (wide) ...[
          const SizedBox(height: 14),
          Row(
            children: [
              Icon(
                controller.volume == 0 ? Icons.volume_off : Icons.volume_up,
                size: 16,
                color: c.fgMuted,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: AkSlider(
                  value: controller.volume,
                  min: 0,
                  max: 1,
                  onChanged: (v) => unawaited(controller.setVolume(v)),
                  readout: '${(controller.volume * 100).round()}%',
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([
        widget.controller,
        widget.favorites,
        widget.repository,
      ]),
      builder: (context, _) {
        final c = AkControlTheme.colorsOf(context);
        final track = widget.controller.currentTrack;
        if (track == null) {
          return Scaffold(
            backgroundColor: c.bgCanvas,
            appBar: const AkAppBar(title: '塞壬唱片'),
            body: const AkEmpty(
              icon: Icons.music_off_outlined,
              title: '当前没有播放中的曲目',
              message: '从塞壬唱片馆选择专辑或单曲即可开始流式播放。',
            ),
          );
        }

        final wide = MediaQuery.sizeOf(context).width >= 860;
        return Scaffold(
          backgroundColor: c.bgCanvas,
          appBar: AkAppBar(
            title: track.albumName.isEmpty ? '塞壬唱片' : track.albumName,
            actions: [
              if (!wide)
                AkButton(
                  key: const Key('msr-mobile-lyrics-toggle'),
                  variant: AkButtonVariant.ghost,
                  size: AkControlSize.sm,
                  icon: _mobileShowLyrics
                      ? Icons.album_outlined
                      : Icons.lyrics_outlined,
                  label: _mobileShowLyrics ? '封面' : '歌词',
                  onPressed: () =>
                      setState(() => _mobileShowLyrics = !_mobileShowLyrics),
                ),
              if (widget.onOpenExternalLink != null)
                AkIconButton(
                  size: AkControlSize.sm,
                  tooltip: '前往塞壬唱片官网',
                  icon: Icons.open_in_new,
                  onPressed: () => unawaited(
                    widget.onOpenExternalLink!(
                      track.albumCid.isNotEmpty
                          ? MsrRepository.albumOfficialUri(track.albumCid)
                          : Uri.parse(MsrRepository.officialSiteUrl),
                    ),
                  ),
                ),
            ],
          ),
          body: SafeArea(
            child: wide
                ? Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1120),
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(
                              width: 380,
                              child: SingleChildScrollView(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    AspectRatio(
                                      aspectRatio: 1,
                                      child: Container(
                                        decoration: BoxDecoration(
                                          border: Border.all(color: c.border),
                                        ),
                                        child: HycdnImage(
                                          store: widget.store,
                                          url: track.coverUrl,
                                          fallbackLabel: track.name,
                                          fallbackIcon: Icons.album_outlined,
                                          cacheWidth: 900,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 18),
                                    _buildControlsSection(track, wide: true),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 28),
                            Expanded(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: c.bgSurface,
                                  border: Border.all(color: c.border),
                                ),
                                child: _buildLyricsPanel(track),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: _mobileShowLyrics
                            ? _buildLyricsPanel(track)
                            : GestureDetector(
                                onTap: () =>
                                    setState(() => _mobileShowLyrics = true),
                                child: Center(
                                  child: Padding(
                                    padding: const EdgeInsets.all(24),
                                    child: ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxWidth: 320,
                                        maxHeight: 320,
                                      ),
                                      child: AspectRatio(
                                        aspectRatio: 1,
                                        child: Container(
                                          decoration: BoxDecoration(
                                            border: Border.all(color: c.border),
                                          ),
                                          child: HycdnImage(
                                            store: widget.store,
                                            url: track.coverUrl,
                                            fallbackLabel: track.name,
                                            fallbackIcon: Icons.album_outlined,
                                            cacheWidth: 800,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                      ),
                      Container(
                        padding: const EdgeInsets.fromLTRB(20, 14, 20, 18),
                        decoration: BoxDecoration(
                          color: c.bgSurface,
                          border: Border(top: BorderSide(color: c.border)),
                        ),
                        child: _buildControlsSection(track, wide: false),
                      ),
                    ],
                  ),
          ),
        );
      },
    );
  }
}

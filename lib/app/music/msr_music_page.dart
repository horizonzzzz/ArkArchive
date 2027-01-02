import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/collections/collections_store.dart';
import 'package:arknights_story_player/app/media/hycdn_image.dart';
import 'package:arknights_story_player/app/media/media_favorites_store.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';

import 'msr_audio_controller.dart';
import 'msr_mini_player.dart';
import 'msr_models.dart';
import 'msr_now_playing_page.dart';
import 'msr_repository.dart';

enum MsrMusicTab { albums, songs, saved }

/// 塞壬唱片（Monster Siren Records）官方免费音乐馆内嵌频道页。
class MsrMusicPage extends StatefulWidget {
  const MsrMusicPage({
    super.key,
    required this.repository,
    required this.audioController,
    required this.store,
    required this.favorites,
    this.collections,
    this.headerTitleWidget,
    this.headerTrailing,
    this.onOpenExternalLink,
  });

  final MsrRepository repository;
  final MsrAudioController audioController;
  final AssetStore store;
  final MediaFavoritesStore favorites;
  final CollectionsStore? collections;
  final Widget? headerTitleWidget;
  final Widget? headerTrailing;
  final Future<void> Function(Uri uri)? onOpenExternalLink;

  @override
  State<MsrMusicPage> createState() => _MsrMusicPageState();
}

class _MsrMusicPageState extends State<MsrMusicPage> {
  final TextEditingController _searchController = TextEditingController();
  MsrMusicTab _tab = MsrMusicTab.albums;
  String _query = '';
  MsrCatalog? _catalog;
  bool _loading = true;
  bool _refreshing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_loadCatalog());
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadCatalog({bool forceRefresh = false}) async {
    if (forceRefresh) {
      setState(() {
        _refreshing = true;
        _error = null;
      });
    } else {
      setState(() {
        _loading = _catalog == null;
        _error = null;
      });
    }

    try {
      final catalog = await widget.repository.loadCatalog(
        forceRefresh: forceRefresh,
      );
      if (!mounted) return;
      setState(() {
        _catalog = catalog;
        _loading = false;
        _refreshing = false;
      });
      if (!forceRefresh) {
        unawaited(_silentRefresh());
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _refreshing = false;
        if (_catalog == null) _error = '$error';
      });
    }
  }

  Future<void> _silentRefresh() async {
    try {
      final fresh = await widget.repository.refreshCatalog();
      if (!mounted) return;
      setState(() => _catalog = fresh);
    } catch (_) {
      // 静默后台刷新失败保留本地缓存。
    }
  }

  void _openAlbum(MsrAlbumSummary album) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MsrAlbumDetailPage(
          album: album,
          repository: widget.repository,
          audioController: widget.audioController,
          store: widget.store,
          favorites: widget.favorites,
          collections: widget.collections,
          onOpenExternalLink: widget.onOpenExternalLink,
        ),
      ),
    );
  }

  Future<bool?> _confirmDialog({
    required String title,
    required String message,
    required String confirmLabel,
    bool danger = false,
  }) => showAkDialog<bool>(
    context: context,
    builder: (dialogContext) => AkDialog(
      size: AkDialogSize.sm,
      accentColor: danger ? AkControlTheme.colorsOf(dialogContext).danger : null,
      title: title,
      content: Text(message),
      actions: [
        AkButton(
          variant: AkButtonVariant.ghost,
          size: AkControlSize.sm,
          label: '取消',
          onPressed: () => Navigator.pop(dialogContext, false),
        ),
        AkButton(
          variant: danger ? AkButtonVariant.danger : AkButtonVariant.primary,
          size: AkControlSize.sm,
          stripes: danger,
          label: confirmLabel,
          onPressed: () => Navigator.pop(dialogContext, true),
        ),
      ],
    ),
  );

  Future<void> _toggleSongOffline(MsrQueueTrack track) async {
    if (widget.repository.isSongCached(track.cid)) {
      await widget.repository.removeCachedSong(track.cid);
      if (mounted) {
        AkToast.show(context, '已删除离线音频「${track.name}」');
      }
      return;
    }
    final confirmed = await _confirmDialog(
      title: '离线缓存曲目',
      message:
          '塞壬唱片官方音源多为无损 WAV（单首约 50~70 MB）。确认离线缓存「${track.name}」吗？',
      confirmLabel: '开始缓存',
    );
    if (confirmed != true || !mounted) return;
    try {
      final record = await widget.repository.cacheSong(track);
      if (mounted) {
        final mb = (record.bytes / (1024 * 1024)).toStringAsFixed(1);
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

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Widget _buildAlbumsGrid(MsrCatalog catalog) {
    final c = AkControlTheme.colorsOf(context);
    final q = _query.trim().toLowerCase();
    final albums = catalog.albums.where((album) {
      if (q.isEmpty) return true;
      return album.name.toLowerCase().contains(q) ||
          album.artistLabel.toLowerCase().contains(q);
    }).toList();

    if (albums.isEmpty) {
      return const Center(
        child: AkEmpty(
          icon: Icons.album_outlined,
          title: '没有匹配的专辑',
          message: '试试更换专辑名或艺术家关键词。',
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final cols = width >= 1200
            ? 5
            : width >= 920
            ? 4
            : width >= 620
            ? 3
            : 2;
        return GridView.builder(
          key: const PageStorageKey('msr-albums-grid'),
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            childAspectRatio: 0.78,
          ),
          itemCount: albums.length,
          itemBuilder: (context, index) {
            final album = albums[index];
            final fav = widget.favorites.isAlbumFavorited(album.cid);
            return DecoratedBox(
              key: ValueKey('msr-album-card-${album.cid}'),
              decoration: BoxDecoration(
                color: c.bgSurface,
                border: Border.all(color: c.border),
              ),
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _openAlbum(album),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            HycdnImage(
                              store: widget.store,
                              url: album.coverUrl,
                              fallbackLabel: '',
                              fallbackIcon: Icons.album_outlined,
                              cacheWidth: 480,
                            ),
                            if (fav)
                              Positioned(
                                top: 6,
                                right: 6,
                                child: Container(
                                  padding: const EdgeInsets.all(4),
                                  color: c.bgOverlay,
                                  child: Icon(
                                    Icons.favorite,
                                    size: 14,
                                    color: c.accent,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              album.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: AkTypography.sm,
                                fontWeight: FontWeight.w700,
                                color: c.fg,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              album.artistLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: AkTypography.xs,
                                color: c.fgMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildSongsList(MsrCatalog catalog) {
    final q = _query.trim().toLowerCase();
    final albumMap = {for (final a in catalog.albums) a.cid: a};
    final songs = catalog.songs.where((song) {
      if (q.isEmpty) return true;
      final album = albumMap[song.albumCid];
      return song.name.toLowerCase().contains(q) ||
          song.artistLabel.toLowerCase().contains(q) ||
          (album?.name.toLowerCase().contains(q) ?? false);
    }).toList();

    if (songs.isEmpty) {
      return const Center(
        child: AkEmpty(
          icon: Icons.music_note_outlined,
          title: '没有匹配的曲目',
          message: '试试更换曲名、专辑名或艺术家关键词。',
        ),
      );
    }

    final tracks = [
      for (final s in songs)
        MsrQueueTrack.fromSummary(s, album: albumMap[s.albumCid]),
    ];

    return ListView.separated(
      key: const PageStorageKey('msr-songs-list'),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
      itemCount: tracks.length,
      separatorBuilder: (_, _) => const SizedBox(height: 6),
      itemBuilder: (context, index) {
        final track = tracks[index];
        return _buildTrackRow(
          track: track,
          onPlay: () => unawaited(
            widget.audioController.playQueue(tracks, initialIndex: index),
          ),
        );
      },
    );
  }

  Widget _buildSavedTab(MsrCatalog catalog) {
    final c = AkControlTheme.colorsOf(context);
    final albumMap = {for (final a in catalog.albums) a.cid: a};
    final songMap = {for (final s in catalog.songs) s.cid: s};
    final favAlbums = [
      for (final cid in widget.favorites.albumCids)
        if (albumMap.containsKey(cid)) albumMap[cid]!,
    ];
    final favSongs = [
      for (final cid in widget.favorites.songCids)
        if (songMap.containsKey(cid))
          MsrQueueTrack.fromSummary(
            songMap[cid]!,
            album: albumMap[songMap[cid]!.albumCid],
          ),
    ];
    final cachedTracks = widget.repository.cachedTracks;

    if (favAlbums.isEmpty && favSongs.isEmpty && cachedTracks.isEmpty) {
      return const Center(
        child: AkEmpty(
          icon: Icons.library_music_outlined,
          title: '暂无收藏或离线单曲',
          message: '收藏喜欢的专辑与曲目，或在曲目菜单中主动离线缓存，即可在这里集中管理。',
        ),
      );
    }

    return ListView(
      key: const PageStorageKey('msr-saved-list'),
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
      children: [
        if (cachedTracks.isNotEmpty) ...[
          Row(
            children: [
              Text(
                '已离线曲目（${cachedTracks.length} 首 · ${_formatBytes(widget.repository.totalCachedBytes)}）',
                style: TextStyle(
                  fontSize: AkTypography.sm,
                  fontWeight: FontWeight.w700,
                  color: c.fg,
                ),
              ),
              const Spacer(),
              AkButton(
                variant: AkButtonVariant.ghost,
                size: AkControlSize.xs,
                icon: Icons.play_arrow,
                label: '播放离线列表',
                onPressed: () => unawaited(
                  widget.audioController.playQueue([
                    for (final item in cachedTracks) item.toQueueTrack(),
                  ]),
                ),
              ),
              const SizedBox(width: 6),
              AkButton(
                variant: AkButtonVariant.ghost,
                size: AkControlSize.xs,
                icon: Icons.delete_outline,
                label: '清空离线音频',
                onPressed: () async {
                  final ok = await _confirmDialog(
                    title: '清空离线音频',
                    message: '将删除全部 ${cachedTracks.length} 首已离线缓存的塞壬唱片音频，保留收藏记录。',
                    confirmLabel: '清空',
                    danger: true,
                  );
                  if (ok == true) {
                    await widget.repository.clearCachedSongs();
                  }
                },
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (var i = 0; i < cachedTracks.length; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            _buildTrackRow(
              track: cachedTracks[i].toQueueTrack(),
              sizeLabel: _formatBytes(cachedTracks[i].bytes),
              onPlay: () => unawaited(
                widget.audioController.playQueue([
                  for (final item in cachedTracks) item.toQueueTrack(),
                ], initialIndex: i),
              ),
            ),
          ],
          const SizedBox(height: 18),
        ],
        if (favAlbums.isNotEmpty) ...[
          Text(
            '收藏专辑（${favAlbums.length}）',
            style: TextStyle(
              fontSize: AkTypography.sm,
              fontWeight: FontWeight.w700,
              color: c.fg,
            ),
          ),
          const SizedBox(height: 8),
          for (final album in favAlbums)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: AkPanel(
                padding: EdgeInsets.zero,
                child: AkListItem(
                  leading: SizedBox(
                    width: 40,
                    height: 40,
                    child: HycdnImage(
                      store: widget.store,
                      url: album.coverUrl,
                      fallbackLabel: '',
                      fallbackIcon: Icons.album_outlined,
                      cacheWidth: 160,
                    ),
                  ),
                  title: Text(album.name),
                  subtitle: Text(album.artistLabel),
                  trailing: Icon(Icons.chevron_right, size: 18, color: c.fgMuted),
                  onTap: () => _openAlbum(album),
                ),
              ),
            ),
          const SizedBox(height: 14),
        ],
        if (favSongs.isNotEmpty) ...[
          Row(
            children: [
              Text(
                '收藏单曲（${favSongs.length}）',
                style: TextStyle(
                  fontSize: AkTypography.sm,
                  fontWeight: FontWeight.w700,
                  color: c.fg,
                ),
              ),
              const Spacer(),
              AkButton(
                variant: AkButtonVariant.ghost,
                size: AkControlSize.xs,
                icon: Icons.play_arrow,
                label: '播放全部',
                onPressed: () =>
                    unawaited(widget.audioController.playQueue(favSongs)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (var i = 0; i < favSongs.length; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            _buildTrackRow(
              track: favSongs[i],
              onPlay: () => unawaited(
                widget.audioController.playQueue(favSongs, initialIndex: i),
              ),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildTrackRow({
    required MsrQueueTrack track,
    required VoidCallback onPlay,
    String? sizeLabel,
  }) {
    final c = AkControlTheme.colorsOf(context);
    final active = widget.audioController.currentTrack?.cid == track.cid;
    final fav = widget.favorites.isSongFavorited(track.cid);
    final cached = widget.repository.isSongCached(track.cid);
    final caching = widget.repository.isSongCaching(track.cid);

    return AkPanel(
      padding: EdgeInsets.zero,
      borderColor: active ? c.accent : null,
      child: AkListItem(
        key: ValueKey('msr-song-row-${track.cid}'),
        selected: active,
        leading: SizedBox(
          width: 40,
          height: 40,
          child: HycdnImage(
            store: widget.store,
            url: track.coverUrl,
            fallbackLabel: '',
            fallbackIcon: Icons.music_note_outlined,
            cacheWidth: 160,
          ),
        ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                track.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AkTypography.md,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                  color: active ? c.accent : c.fg,
                ),
              ),
            ),
            if (cached) ...[
              const SizedBox(width: 6),
              AkTag(sizeLabel ?? '离线', tone: AkTagTone.accentSoft),
            ],
          ],
        ),
        subtitle: Text(
          track.albumName.isEmpty
              ? track.artistLabel
              : '${track.artistLabel} · ${track.albumName}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (caching)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 6),
                child: AkSpinner(size: 16),
              ),
            AkIconButton(
              size: AkControlSize.sm,
              tooltip: fav ? '取消收藏' : '收藏',
              icon: fav ? Icons.favorite : Icons.favorite_border,
              selected: fav,
              onPressed: () => unawaited(widget.favorites.toggleSong(track.cid)),
            ),
            AkMenuButton<String>(
              size: AkControlSize.sm,
              tooltip: '${track.name}更多操作',
              mobileSheetTitle: track.name,
              itemBuilder: (_) => [
                const AkMenuEntry(
                  value: 'next',
                  icon: Icons.playlist_play,
                  label: '下一首播放',
                ),
                AkMenuEntry(
                  value: 'cache',
                  icon: cached
                      ? Icons.delete_outline
                      : Icons.download_for_offline_outlined,
                  danger: cached,
                  label: cached ? '删除离线音频' : '离线缓存（约 50~70 MB）',
                ),
                const AkMenuEntry(
                  value: 'copy',
                  icon: Icons.copy_outlined,
                  label: '复制曲名',
                ),
              ],
              onSelected: (action) async {
                switch (action) {
                  case 'next':
                    widget.audioController.addNext(track);
                    if (mounted) {
                      AkToast.show(context, '已加入下一首播放');
                    }
                  case 'cache':
                    await _toggleSongOffline(track);
                  case 'copy':
                    await Clipboard.setData(ClipboardData(text: track.name));
                    if (mounted) {
                      AkToast.show(context, '已复制曲名', tone: AkToastTone.success);
                    }
                }
              },
            ),
          ],
        ),
        onTap: onPlay,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([
        widget.repository,
        widget.audioController,
        widget.favorites,
      ]),
      builder: (context, _) {
        final catalog = _catalog;
        final savedCount =
            widget.favorites.albumCids.length +
            widget.favorites.songCids.length +
            widget.repository.cachedTracks.length;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AkPageHeader(
              key: const Key('msr-header'),
              title: '塞壬唱片',
              titleWidget: widget.headerTitleWidget,
              trailing: widget.headerTrailing,
              bottom: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: AkInput(
                          key: const Key('msr-search-input'),
                          controller: _searchController,
                          prefixIcon: Icons.search,
                          hintText: '搜索专辑、曲名或艺术家…',
                          onChanged: (v) => setState(() => _query = v),
                        ),
                      ),
                      const SizedBox(width: 8),
                      AkIconButton(
                        size: AkControlSize.sm,
                        tooltip: '刷新目录',
                        icon: Icons.refresh,
                        onPressed: _refreshing
                            ? null
                            : () => unawaited(_loadCatalog(forceRefresh: true)),
                      ),
                      if (widget.onOpenExternalLink != null) ...[
                        const SizedBox(width: 4),
                        AkIconButton(
                          size: AkControlSize.sm,
                          tooltip: '前往塞壬唱片官网',
                          icon: Icons.open_in_new,
                          onPressed: () => unawaited(
                            widget.onOpenExternalLink!(
                              Uri.parse(MsrRepository.officialSiteUrl),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 8),
                  AkTabs(
                    selectedIndex: _tab.index,
                    onSelected: (i) =>
                        setState(() => _tab = MsrMusicTab.values[i]),
                    items: [
                      AkTabItem(
                        key: const Key('msr-tab-albums'),
                        label: '专辑',
                        badge: catalog == null || catalog.albums.isEmpty
                            ? null
                            : '${catalog.albums.length}',
                      ),
                      AkTabItem(
                        key: const Key('msr-tab-songs'),
                        label: '单曲',
                        badge: catalog == null || catalog.songs.isEmpty
                            ? null
                            : '${catalog.songs.length}',
                      ),
                      AkTabItem(
                        key: const Key('msr-tab-saved'),
                        label: '收藏与离线',
                        badge: savedCount == 0 ? null : '$savedCount',
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1200),
                  child: _loading
                      ? const Center(child: AkSpinner(size: 28))
                      : _error != null && catalog == null
                      ? Center(
                          child: AkEmpty(
                            icon: Icons.cloud_off_outlined,
                            title: '塞壬唱片目录加载失败',
                            message: '请检查网络连接后重试，或直接前往官方原站收听。',
                            action: AkButton(
                              variant: AkButtonVariant.primary,
                              size: AkControlSize.sm,
                              label: '重试',
                              onPressed: () =>
                                  unawaited(_loadCatalog(forceRefresh: true)),
                            ),
                          ),
                        )
                      : catalog == null
                      ? const SizedBox.shrink()
                      : switch (_tab) {
                          MsrMusicTab.albums => _buildAlbumsGrid(catalog),
                          MsrMusicTab.songs => _buildSongsList(catalog),
                          MsrMusicTab.saved => _buildSavedTab(catalog),
                        },
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 塞壬唱片专辑详情页。
class MsrAlbumDetailPage extends StatefulWidget {
  const MsrAlbumDetailPage({
    super.key,
    required this.album,
    required this.repository,
    required this.audioController,
    required this.store,
    required this.favorites,
    this.collections,
    this.onOpenExternalLink,
  });

  final MsrAlbumSummary album;
  final MsrRepository repository;
  final MsrAudioController audioController;
  final AssetStore store;
  final MediaFavoritesStore favorites;
  final CollectionsStore? collections;
  final Future<void> Function(Uri uri)? onOpenExternalLink;

  @override
  State<MsrAlbumDetailPage> createState() => _MsrAlbumDetailPageState();
}

class _MsrAlbumDetailPageState extends State<MsrAlbumDetailPage> {
  MsrAlbumDetail? _detail;
  bool _loading = true;
  String? _error;
  bool _introExpanded = false;
  bool _cachingAlbum = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load({bool forceRefresh = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final detail = await widget.repository.loadAlbumDetail(
        widget.album.cid,
        forceRefresh: forceRefresh,
      );
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  List<MsrQueueTrack> _buildTracks(MsrAlbumDetail detail) => [
    for (final song in detail.songs)
      MsrQueueTrack(
        cid: song.cid,
        name: song.name,
        albumCid: detail.cid,
        albumName: detail.name,
        coverUrl: detail.coverUrl.isNotEmpty
            ? detail.coverUrl
            : widget.album.coverUrl,
        artists: song.artists.isNotEmpty ? song.artists : widget.album.artistes,
      ),
  ];

  Future<void> _cacheAlbum(MsrAlbumDetail detail) async {
    if (_cachingAlbum) return;
    final tracks = _buildTracks(detail);
    final pending = tracks
        .where((t) => !widget.repository.isSongCached(t.cid))
        .toList();
    if (pending.isEmpty) {
      AkToast.show(context, '本专辑全部曲目已离线缓存', tone: AkToastTone.success);
      return;
    }
    final estMin = pending.length * 50;
    final estMax = pending.length * 70;
    final confirmed = await showAkDialog<bool>(
      context: context,
      builder: (dialogContext) => AkDialog(
        size: AkDialogSize.sm,
        title: '缓存整张专辑',
        content: Text(
          '将为「${detail.name}」离线缓存 ${pending.length} 首无损音频，预计占用约 $estMin~$estMax MB 空间。确认继续吗？',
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
    setState(() => _cachingAlbum = true);
    var succeeded = 0;
    try {
      for (final track in pending) {
        if (!mounted) break;
        try {
          await widget.repository.cacheSong(track);
          succeeded++;
        } catch (_) {}
      }
      if (mounted) {
        AkToast.show(
          context,
          '已完成 $succeeded / ${pending.length} 首曲目离线缓存',
          tone: succeeded == pending.length
              ? AkToastTone.success
              : AkToastTone.warning,
        );
      }
    } finally {
      if (mounted) setState(() => _cachingAlbum = false);
    }
  }

  void _openNowPlaying() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MsrNowPlayingPage(
          controller: widget.audioController,
          repository: widget.repository,
          store: widget.store,
          favorites: widget.favorites,
          collections: widget.collections,
          onOpenExternalLink: widget.onOpenExternalLink,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([
        widget.repository,
        widget.audioController,
        widget.favorites,
      ]),
      builder: (context, _) {
        final c = AkControlTheme.colorsOf(context);
        final detail = _detail;
        final favAlbum = widget.favorites.isAlbumFavorited(widget.album.cid);
        final tracks = detail == null ? const <MsrQueueTrack>[] : _buildTracks(detail);
        return Scaffold(
          backgroundColor: c.bgCanvas,
          appBar: AkAppBar(
            title: widget.album.name,
            actions: [
              AkIconButton(
                size: AkControlSize.sm,
                tooltip: favAlbum ? '取消收藏专辑' : '收藏专辑',
                icon: favAlbum ? Icons.favorite : Icons.favorite_border,
                selected: favAlbum,
                onPressed: () =>
                    unawaited(widget.favorites.toggleAlbum(widget.album.cid)),
              ),
              if (widget.onOpenExternalLink != null)
                AkIconButton(
                  size: AkControlSize.sm,
                  tooltip: '在官网查看专辑',
                  icon: Icons.open_in_new,
                  onPressed: () => unawaited(
                    widget.onOpenExternalLink!(
                      MsrRepository.albumOfficialUri(widget.album.cid),
                    ),
                  ),
                ),
            ],
          ),
          body: Column(
            children: [
              Expanded(
                child: _loading
                    ? const Center(child: AkSpinner(size: 28))
                    : _error != null && detail == null
                    ? Center(
                        child: AkEmpty(
                          icon: Icons.cloud_off_outlined,
                          title: '专辑详情加载失败',
                          message: '请检查网络连接后重试。',
                          action: AkButton(
                            variant: AkButtonVariant.primary,
                            size: AkControlSize.sm,
                            label: '重试',
                            onPressed: () =>
                                unawaited(_load(forceRefresh: true)),
                          ),
                        ),
                      )
                    : detail == null
                    ? const SizedBox.shrink()
                    : Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 960),
                          child: ListView(
                            padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
                            children: [
                              AkPanel(
                                padding: EdgeInsets.zero,
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    if (detail.coverDeUrl.isNotEmpty)
                                      SizedBox(
                                        height: 150,
                                        child: Stack(
                                          fit: StackFit.expand,
                                          children: [
                                            HycdnImage(
                                              store: widget.store,
                                              url: detail.coverDeUrl,
                                              fallbackLabel: '',
                                              fallbackIcon:
                                                  Icons.album_outlined,
                                              cacheWidth: 1200,
                                            ),
                                            DecoratedBox(
                                              decoration: BoxDecoration(
                                                gradient: LinearGradient(
                                                  begin: Alignment.topCenter,
                                                  end: Alignment.bottomCenter,
                                                  colors: [
                                                    Colors.transparent,
                                                    c.bgSurface.withValues(
                                                      alpha: 0.92,
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    Padding(
                                      padding: const EdgeInsets.all(16),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Container(
                                                width: 88,
                                                height: 88,
                                                decoration: BoxDecoration(
                                                  border: Border.all(
                                                    color: c.border,
                                                  ),
                                                ),
                                                child: HycdnImage(
                                                  store: widget.store,
                                                  url: detail.coverUrl.isNotEmpty
                                                      ? detail.coverUrl
                                                      : widget.album.coverUrl,
                                                  fallbackLabel: detail.name,
                                                  fallbackIcon:
                                                      Icons.album_outlined,
                                                  cacheWidth: 320,
                                                ),
                                              ),
                                              const SizedBox(width: 14),
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      detail.name,
                                                      style: TextStyle(
                                                        fontSize:
                                                            AkTypography.xl,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                        color: c.fg,
                                                      ),
                                                    ),
                                                    const SizedBox(height: 4),
                                                    Text(
                                                      '${widget.album.artistLabel} · ${detail.songs.length} 首曲目',
                                                      style: TextStyle(
                                                        fontSize:
                                                            AkTypography.sm,
                                                        color: c.fgMuted,
                                                      ),
                                                    ),
                                                    const SizedBox(height: 10),
                                                    Wrap(
                                                      spacing: 8,
                                                      runSpacing: 8,
                                                      children: [
                                                        AkButton(
                                                          key: const Key(
                                                            'msr-album-play-all',
                                                          ),
                                                          variant:
                                                              AkButtonVariant
                                                                  .primary,
                                                          size:
                                                              AkControlSize.sm,
                                                          icon: Icons.play_arrow,
                                                          label: '播放全部',
                                                          onPressed:
                                                              tracks.isEmpty
                                                              ? null
                                                              : () => unawaited(
                                                                  widget
                                                                      .audioController
                                                                      .playQueue(
                                                                        tracks,
                                                                        mode: MsrPlayMode
                                                                            .sequence,
                                                                      ),
                                                                ),
                                                        ),
                                                        AkButton(
                                                          variant:
                                                              AkButtonVariant
                                                                  .outline,
                                                          size:
                                                              AkControlSize.sm,
                                                          icon: Icons.shuffle,
                                                          label: '随机播放',
                                                          onPressed:
                                                              tracks.isEmpty
                                                              ? null
                                                              : () => unawaited(
                                                                  widget
                                                                      .audioController
                                                                      .playQueue(
                                                                        tracks,
                                                                        mode: MsrPlayMode
                                                                            .shuffle,
                                                                      ),
                                                                ),
                                                        ),
                                                        AkButton(
                                                          variant:
                                                              AkButtonVariant
                                                                  .outline,
                                                          size:
                                                              AkControlSize.sm,
                                                          icon: Icons
                                                              .download_for_offline_outlined,
                                                          label: _cachingAlbum
                                                              ? '缓存中…'
                                                              : '缓存整张专辑',
                                                          onPressed:
                                                              tracks.isEmpty ||
                                                                  _cachingAlbum
                                                              ? null
                                                              : () => unawaited(
                                                                  _cacheAlbum(
                                                                    detail,
                                                                  ),
                                                                ),
                                                        ),
                                                      ],
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ],
                                          ),
                                          if (detail.intro.isNotEmpty) ...[
                                            const SizedBox(height: 12),
                                            GestureDetector(
                                              onTap: () => setState(
                                                () => _introExpanded =
                                                    !_introExpanded,
                                              ),
                                              child: Text(
                                                detail.intro,
                                                maxLines:
                                                    _introExpanded ? null : 3,
                                                overflow: _introExpanded
                                                    ? TextOverflow.visible
                                                    : TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: AkTypography.sm,
                                                  height: AkTypography.lhBody,
                                                  color: c.fgSecondary,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 14),
                              for (var i = 0; i < tracks.length; i++) ...[
                                if (i > 0) const SizedBox(height: 6),
                                _albumTrackRow(tracks, i),
                              ],
                            ],
                          ),
                        ),
                      ),
              ),
              MsrMiniPlayer(
                controller: widget.audioController,
                store: widget.store,
                onOpenPlayer: _openNowPlaying,
                bottomSafeArea: true,
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _albumTrackRow(List<MsrQueueTrack> tracks, int index) {
    final c = AkControlTheme.colorsOf(context);
    final track = tracks[index];
    final active = widget.audioController.currentTrack?.cid == track.cid;
    final fav = widget.favorites.isSongFavorited(track.cid);
    final cached = widget.repository.isSongCached(track.cid);
    final caching = widget.repository.isSongCaching(track.cid);

    return AkPanel(
      padding: EdgeInsets.zero,
      borderColor: active ? c.accent : null,
      child: AkListItem(
        key: ValueKey('msr-album-track-${track.cid}'),
        selected: active,
        leading: SizedBox(
          width: 28,
          child: Center(
            child: active
                ? Icon(Icons.equalizer, size: 16, color: c.accent)
                : Text(
                    '${index + 1}'.padLeft(2, '0'),
                    style: AkTypography.tacticalCode.copyWith(
                      fontSize: AkTypography.xs,
                      color: c.fgMuted,
                    ),
                  ),
          ),
        ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                track.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AkTypography.md,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                  color: active ? c.accent : c.fg,
                ),
              ),
            ),
            if (cached) ...[
              const SizedBox(width: 6),
              const AkTag('离线', tone: AkTagTone.accentSoft),
            ],
          ],
        ),
        subtitle: Text(track.artistLabel),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (caching)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 6),
                child: AkSpinner(size: 16),
              ),
            AkIconButton(
              size: AkControlSize.sm,
              tooltip: fav ? '取消收藏' : '收藏',
              icon: fav ? Icons.favorite : Icons.favorite_border,
              selected: fav,
              onPressed: () =>
                  unawaited(widget.favorites.toggleSong(track.cid)),
            ),
            AkMenuButton<String>(
              size: AkControlSize.sm,
              tooltip: '${track.name}更多操作',
              mobileSheetTitle: track.name,
              itemBuilder: (_) => [
                const AkMenuEntry(
                  value: 'next',
                  icon: Icons.playlist_play,
                  label: '下一首播放',
                ),
                AkMenuEntry(
                  value: 'cache',
                  icon: cached
                      ? Icons.delete_outline
                      : Icons.download_for_offline_outlined,
                  danger: cached,
                  label: cached ? '删除离线音频' : '离线缓存（约 50~70 MB）',
                ),
                const AkMenuEntry(
                  value: 'copy',
                  icon: Icons.copy_outlined,
                  label: '复制曲名',
                ),
              ],
              onSelected: (action) async {
                switch (action) {
                  case 'next':
                    widget.audioController.addNext(track);
                    if (mounted) AkToast.show(context, '已加入下一首播放');
                  case 'cache':
                    if (cached) {
                      await widget.repository.removeCachedSong(track.cid);
                      if (mounted) {
                        AkToast.show(context, '已删除离线音频「${track.name}」');
                      }
                    } else {
                      final ok = await showAkDialog<bool>(
                        context: context,
                        builder: (dialogContext) => AkDialog(
                          size: AkDialogSize.sm,
                          title: '离线缓存曲目',
                          content: Text(
                            '塞壬唱片官方音源多为无损 WAV（单首约 50~70 MB）。确认缓存「${track.name}」吗？',
                          ),
                          actions: [
                            AkButton(
                              variant: AkButtonVariant.ghost,
                              size: AkControlSize.sm,
                              label: '取消',
                              onPressed: () =>
                                  Navigator.pop(dialogContext, false),
                            ),
                            AkButton(
                              variant: AkButtonVariant.primary,
                              size: AkControlSize.sm,
                              label: '开始缓存',
                              onPressed: () =>
                                  Navigator.pop(dialogContext, true),
                            ),
                          ],
                        ),
                      );
                      if (ok == true) {
                        try {
                          await widget.repository.cacheSong(track);
                          if (mounted) {
                            AkToast.show(
                              context,
                              '已离线缓存「${track.name}」',
                              tone: AkToastTone.success,
                            );
                          }
                        } catch (e) {
                          if (mounted) {
                            AkToast.show(
                              context,
                              '离线缓存失败：$e',
                              tone: AkToastTone.danger,
                            );
                          }
                        }
                      }
                    }
                  case 'copy':
                    await Clipboard.setData(ClipboardData(text: track.name));
                    if (mounted) {
                      AkToast.show(context, '已复制曲名', tone: AkToastTone.success);
                    }
                }
              },
            ),
          ],
        ),
        onTap: () => unawaited(
          widget.audioController.playQueue(tracks, initialIndex: index),
        ),
      ),
    );
  }
}

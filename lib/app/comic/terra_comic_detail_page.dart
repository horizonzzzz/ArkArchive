import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/media/hycdn_image.dart';
import 'package:arknights_story_player/app/media/media_favorites_store.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';

import 'terra_comic_reader_page.dart';
import 'terra_models.dart';
import 'terra_progress_store.dart';
import 'terra_repository.dart';

/// 《泰拉记事社》单部漫画详情与话数目录页。
class TerraComicDetailPage extends StatefulWidget {
  const TerraComicDetailPage({
    super.key,
    required this.comic,
    required this.repository,
    required this.progressStore,
    required this.store,
    required this.favorites,
    this.onOpenExternalLink,
  });

  final TerraComicSummary comic;
  final TerraComicRepository repository;
  final TerraProgressStore progressStore;
  final AssetStore store;
  final MediaFavoritesStore favorites;
  final Future<void> Function(Uri uri)? onOpenExternalLink;

  @override
  State<TerraComicDetailPage> createState() => _TerraComicDetailPageState();
}

class _TerraComicDetailPageState extends State<TerraComicDetailPage> {
  final TextEditingController _episodeSearch = TextEditingController();
  TerraComicDetail? _detail;
  bool _loading = true;
  String? _error;
  bool _ascending = true;
  String _episodeQuery = '';

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _episodeSearch.dispose();
    super.dispose();
  }

  Future<void> _load({bool forceRefresh = false}) async {
    setState(() {
      if (_detail == null) _loading = true;
      _error = null;
    });
    try {
      final detail = await widget.repository.loadComicDetail(
        widget.comic.cid,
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

  void _openEpisode(
    TerraComicDetail detail,
    TerraEpisodeSummary episode, {
    int initialPage = 1,
  }) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TerraComicReaderPage(
          comic: detail,
          initialEpisodeCid: episode.cid,
          initialPageNum: initialPage,
          repository: widget.repository,
          progressStore: widget.progressStore,
          onOpenExternalLink: widget.onOpenExternalLink,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([widget.progressStore, widget.favorites]),
      builder: (context, _) {
        final c = AkControlTheme.colorsOf(context);
        final detail = _detail;
        final fav = widget.favorites.isComicFavorited(widget.comic.cid);
        final progress = widget.progressStore.progressOf(widget.comic.cid);

        return Scaffold(
          backgroundColor: c.bgCanvas,
          appBar: AkAppBar(
            title: widget.comic.title,
            actions: [
              AkIconButton(
                key: const Key('terra-detail-refresh-btn'),
                size: AkControlSize.sm,
                tooltip: '刷新话数列表',
                icon: Icons.refresh,
                onPressed: _loading ? null : () => unawaited(_load(forceRefresh: true)),
              ),
              AkIconButton(
                key: const Key('terra-detail-fav-btn'),
                size: AkControlSize.sm,
                tooltip: fav ? '取消收藏漫画' : '收藏漫画',
                icon: fav ? Icons.favorite : Icons.favorite_border,
                selected: fav,
                onPressed: () =>
                    unawaited(widget.favorites.toggleComic(widget.comic.cid)),
              ),
              if (widget.onOpenExternalLink != null)
                AkIconButton(
                  size: AkControlSize.sm,
                  tooltip: '在官网打开漫画',
                  icon: Icons.open_in_new,
                  onPressed: () => unawaited(
                    widget.onOpenExternalLink!(
                      TerraComicRepository.comicOfficialUri(widget.comic.cid),
                    ),
                  ),
                ),
            ],
          ),
          body: _loading
              ? const Center(child: AkSpinner(size: 28))
              : _error != null && detail == null
              ? Center(
                  child: AkEmpty(
                    icon: Icons.cloud_off_outlined,
                    title: '漫画详情加载失败',
                    message: '请检查网络连接后重试。',
                    action: AkButton(
                      variant: AkButtonVariant.primary,
                      size: AkControlSize.sm,
                      label: '重试',
                      onPressed: () => unawaited(_load(forceRefresh: true)),
                    ),
                  ),
                )
              : detail == null
              ? const SizedBox.shrink()
              : _buildDetailBody(context, detail, progress),
        );
      },
    );
  }

  Widget _buildDetailBody(
    BuildContext context,
    TerraComicDetail detail,
    TerraReadingProgress? progress,
  ) {
    final c = AkControlTheme.colorsOf(context);
    final wide = MediaQuery.sizeOf(context).width >= 720;
    final ordered = _ascending
        ? detail.chronologicalEpisodes
        : detail.episodes;
    final q = _episodeQuery.trim().toLowerCase();
    final visibleEpisodes = ordered.where((ep) {
      if (q.isEmpty) return true;
      return ep.displayLabel.toLowerCase().contains(q) ||
          ep.title.toLowerCase().contains(q) ||
          ep.shortTitle.toLowerCase().contains(q);
    }).toList();

    final resumeEpisode = progress == null
        ? null
        : detail.episodes
              .where((ep) => ep.cid == progress.episodeCid)
              .firstOrNull;
    final firstEpisode = detail.chronologicalEpisodes.firstOrNull;

    final infoColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            AkTag(detail.typeLabel, tone: AkTagTone.accentSoft),
            AkTag(
              detail.defaultDirection == TerraReadDirection.rtl
                  ? '右向左翻页'
                  : '左向右翻页',
              tone: AkTagTone.subtle,
            ),
            AkTag('${detail.episodes.length} 话', tone: AkTagTone.outline),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          detail.title,
          style: TextStyle(
            fontSize: AkTypography.xl,
            fontWeight: FontWeight.w700,
            color: c.fg,
          ),
        ),
        if (detail.subtitle.isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(
            detail.subtitle,
            style: TextStyle(fontSize: AkTypography.sm, color: c.fgSecondary),
          ),
        ],
        const SizedBox(height: 6),
        Text(
          '作者：${detail.authorLabel}',
          style: TextStyle(fontSize: AkTypography.sm, color: c.fgMuted),
        ),
        if (detail.keywords.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final kw in detail.keywords)
                AkTag(kw, tone: AkTagTone.subtle),
            ],
          ),
        ],
        if (detail.introduction.isNotEmpty) ...[
          const SizedBox(height: 10),
          SelectableText(
            detail.introduction,
            style: TextStyle(
              fontSize: AkTypography.sm,
              height: AkTypography.lhBody,
              color: c.fgSecondary,
            ),
          ),
        ],
        const SizedBox(height: 14),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (resumeEpisode != null && progress != null)
              AkButton(
                key: const Key('terra-detail-primary-cta'),
                variant: AkButtonVariant.primary,
                size: AkControlSize.md,
                icon: Icons.play_arrow,
                label: '继续阅读 ${resumeEpisode.displayLabel}',
                onPressed: () => _openEpisode(
                  detail,
                  resumeEpisode,
                  initialPage: progress.pageNum,
                ),
              )
            else if (firstEpisode != null)
              AkButton(
                key: const Key('terra-detail-primary-cta'),
                variant: AkButtonVariant.primary,
                size: AkControlSize.md,
                icon: Icons.auto_stories_outlined,
                label: '开始阅读 ${firstEpisode.displayLabel}',
                onPressed: () => _openEpisode(detail, firstEpisode),
              ),
            if (resumeEpisode != null &&
                firstEpisode != null &&
                firstEpisode.cid != resumeEpisode.cid)
              AkButton(
                variant: AkButtonVariant.outline,
                size: AkControlSize.md,
                label: '从第 1 话阅读',
                onPressed: () => _openEpisode(detail, firstEpisode),
              ),
          ],
        ),
      ],
    );

    final coverBox = Container(
      width: wide ? 150 : 120,
      height: wide ? 210 : 168,
      decoration: BoxDecoration(border: Border.all(color: c.border)),
      child: HycdnImage(
        store: widget.store,
        url: detail.cover.isNotEmpty ? detail.cover : widget.comic.cover,
        fallbackLabel: detail.title,
        fallbackIcon: Icons.auto_stories_outlined,
        cacheWidth: 480,
      ),
    );

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 980),
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
                child: AkPanel(
                  padding: const EdgeInsets.all(16),
                  child: wide
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            coverBox,
                            const SizedBox(width: 18),
                            Expanded(child: infoColumn),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                coverBox,
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      AkTag(
                                        detail.typeLabel,
                                        tone: AkTagTone.accentSoft,
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        detail.title,
                                        style: TextStyle(
                                          fontSize: AkTypography.lg,
                                          fontWeight: FontWeight.w700,
                                          color: c.fg,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        '${detail.authorLabel} · ${detail.episodes.length} 话',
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
                            if (detail.introduction.isNotEmpty) ...[
                              const SizedBox(height: 12),
                              SelectableText(
                                detail.introduction,
                                style: TextStyle(
                                  fontSize: AkTypography.sm,
                                  height: AkTypography.lhBody,
                                  color: c.fgSecondary,
                                ),
                              ),
                            ],
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                if (resumeEpisode != null && progress != null)
                                  AkButton(
                                    key: const Key('terra-detail-primary-cta'),
                                    variant: AkButtonVariant.primary,
                                    size: AkControlSize.sm,
                                    icon: Icons.play_arrow,
                                    label: '继续阅读 ${resumeEpisode.displayLabel}',
                                    onPressed: () => _openEpisode(
                                      detail,
                                      resumeEpisode,
                                      initialPage: progress.pageNum,
                                    ),
                                  )
                                else if (firstEpisode != null)
                                  AkButton(
                                    key: const Key('terra-detail-primary-cta'),
                                    variant: AkButtonVariant.primary,
                                    size: AkControlSize.sm,
                                    icon: Icons.auto_stories_outlined,
                                    label: '开始阅读',
                                    onPressed: () =>
                                        _openEpisode(detail, firstEpisode),
                                  ),
                              ],
                            ),
                          ],
                        ),
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
                child: Row(
                  children: [
                    Text(
                      '话数目录（${visibleEpisodes.length}）',
                      style: TextStyle(
                        fontSize: AkTypography.md,
                        fontWeight: FontWeight.w700,
                        color: c.fg,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: AkInput(
                        key: const Key('terra-episode-search'),
                        controller: _episodeSearch,
                        prefixIcon: Icons.search,
                        hintText: '筛选话数…',
                        onChanged: (v) => setState(() => _episodeQuery = v),
                      ),
                    ),
                    const SizedBox(width: 8),
                    AkButton(
                      key: const Key('terra-episode-sort-btn'),
                      variant: AkButtonVariant.outline,
                      size: AkControlSize.sm,
                      icon: Icons.swap_vert,
                      label: _ascending ? '正序' : '倒序',
                      onPressed: () => setState(() => _ascending = !_ascending),
                    ),
                  ],
                ),
              ),
            ),
            if (visibleEpisodes.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: AkEmpty(
                  icon: Icons.search_off_outlined,
                  title: '没有匹配的话数',
                  message: '试试清空筛选词查看全部话数。',
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
                sliver: SliverList.separated(
                  itemCount: visibleEpisodes.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final ep = visibleEpisodes[index];
                    final isCurrent = progress?.episodeCid == ep.cid;
                    final isRead =
                        progress?.readEpisodeCids.contains(ep.cid) == true;
                    return AkPanel(
                      key: ValueKey('terra-episode-${ep.cid}'),
                      padding: EdgeInsets.zero,
                      borderColor: isCurrent ? c.accent : null,
                      child: AkListItem(
                        selected: isCurrent,
                        title: Row(
                          children: [
                            Expanded(
                              child: Text(
                                ep.displayLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: AkTypography.md,
                                  fontWeight: isCurrent
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: isCurrent
                                      ? c.accent
                                      : isRead
                                      ? c.fgMuted
                                      : c.fg,
                                ),
                              ),
                            ),
                            if (isCurrent && progress != null)
                              AkTag(
                                '上次读至 P${progress.pageNum}',
                                tone: AkTagTone.accentSoft,
                              )
                            else if (isRead)
                              const AkTag('已读', tone: AkTagTone.subtle),
                          ],
                        ),
                        trailing: Icon(
                          Icons.chevron_right,
                          size: 18,
                          color: c.fgMuted,
                        ),
                        onTap: () => _openEpisode(
                          detail,
                          ep,
                          initialPage: isCurrent ? progress!.pageNum : 1,
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

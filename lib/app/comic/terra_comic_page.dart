import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/media/hycdn_image.dart';
import 'package:arknights_story_player/app/media/media_favorites_store.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';

import 'terra_comic_detail_page.dart';
import 'terra_comic_reader_page.dart';
import 'terra_models.dart';
import 'terra_progress_store.dart';
import 'terra_repository.dart';

enum TerraComicFilterTab { all, story, strip, album, favorites }

/// 《泰拉记事社》官方免费漫画馆内嵌频道页。
class TerraComicPage extends StatefulWidget {
  const TerraComicPage({
    super.key,
    required this.repository,
    required this.progressStore,
    required this.store,
    required this.favorites,
    this.headerTitleWidget,
    this.headerTrailing,
    this.onOpenExternalLink,
  });

  final TerraComicRepository repository;
  final TerraProgressStore progressStore;
  final AssetStore store;
  final MediaFavoritesStore favorites;
  final Widget? headerTitleWidget;
  final Widget? headerTrailing;
  final Future<void> Function(Uri uri)? onOpenExternalLink;

  @override
  State<TerraComicPage> createState() => _TerraComicPageState();
}

class _TerraComicPageState extends State<TerraComicPage> {
  final TextEditingController _searchController = TextEditingController();
  TerraComicFilterTab _tab = TerraComicFilterTab.all;
  String _query = '';
  List<TerraComicSummary>? _comics;
  bool _loading = true;
  bool _refreshing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_loadComics());
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadComics({bool forceRefresh = false}) async {
    if (forceRefresh) {
      setState(() {
        _refreshing = true;
        _error = null;
      });
    } else {
      setState(() {
        _loading = _comics == null;
        _error = null;
      });
    }
    try {
      final list = await widget.repository.loadComics(
        forceRefresh: forceRefresh,
      );
      if (!mounted) return;
      setState(() {
        _comics = list;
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
        if (_comics == null) _error = '$error';
      });
    }
  }

  Future<void> _silentRefresh() async {
    try {
      final fresh = await widget.repository.refreshComics();
      if (!mounted) return;
      setState(() => _comics = fresh);
    } catch (_) {}
  }

  void _openComic(TerraComicSummary comic) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TerraComicDetailPage(
          comic: comic,
          repository: widget.repository,
          progressStore: widget.progressStore,
          store: widget.store,
          favorites: widget.favorites,
          onOpenExternalLink: widget.onOpenExternalLink,
        ),
      ),
    );
  }

  Future<void> _resumeLatest(TerraReadingProgress progress) async {
    try {
      final detail = await widget.repository.loadComicDetail(progress.comicCid);
      if (!mounted) return;
      final episode = detail.episodes
          .where((e) => e.cid == progress.episodeCid)
          .firstOrNull;
      if (episode == null) {
        _openComic(
          TerraComicSummary(
            cid: detail.cid,
            type: detail.type,
            cover: detail.cover,
            title: detail.title,
            subtitle: detail.subtitle,
            authors: detail.authors,
          ),
        );
        return;
      }
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => TerraComicReaderPage(
            comic: detail,
            initialEpisodeCid: episode.cid,
            initialPageNum: progress.pageNum,
            repository: widget.repository,
            progressStore: widget.progressStore,
            onOpenExternalLink: widget.onOpenExternalLink,
          ),
        ),
      );
    } catch (error) {
      if (mounted) {
        AkToast.show(context, '续读打开失败：$error', tone: AkToastTone.danger);
      }
    }
  }

  List<TerraComicSummary> _filteredComics(List<TerraComicSummary> all) {
    final q = _query.trim().toLowerCase();
    return all.where((comic) {
      final matchesTab = switch (_tab) {
        TerraComicFilterTab.all => true,
        TerraComicFilterTab.story => comic.type == 1,
        TerraComicFilterTab.strip => comic.type == 3,
        TerraComicFilterTab.album => comic.type == 2,
        TerraComicFilterTab.favorites =>
          widget.favorites.isComicFavorited(comic.cid),
      };
      if (!matchesTab) return false;
      if (q.isEmpty) return true;
      return comic.title.toLowerCase().contains(q) ||
          comic.subtitle.toLowerCase().contains(q) ||
          comic.authorLabel.toLowerCase().contains(q);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([
        widget.repository,
        widget.progressStore,
        widget.favorites,
      ]),
      builder: (context, _) {
        final c = AkControlTheme.colorsOf(context);
        final comics = _comics;
        final filtered = comics == null
            ? const <TerraComicSummary>[]
            : _filteredComics(comics);
        final latest = widget.progressStore.latestProgress;
        final favCount = widget.favorites.comicCids.length;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AkPageHeader(
              key: const Key('terra-header'),
              title: '泰拉记事社',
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
                          key: const Key('terra-search-input'),
                          controller: _searchController,
                          prefixIcon: Icons.search,
                          hintText: '搜索漫画标题或作者…',
                          onChanged: (v) => setState(() => _query = v),
                        ),
                      ),
                      const SizedBox(width: 8),
                      AkIconButton(
                        size: AkControlSize.sm,
                        tooltip: '刷新漫画列表',
                        icon: Icons.refresh,
                        onPressed: _refreshing
                            ? null
                            : () => unawaited(_loadComics(forceRefresh: true)),
                      ),
                      if (widget.onOpenExternalLink != null) ...[
                        const SizedBox(width: 4),
                        AkIconButton(
                          size: AkControlSize.sm,
                          tooltip: '前往泰拉记事社官网',
                          icon: Icons.open_in_new,
                          onPressed: () => unawaited(
                            widget.onOpenExternalLink!(
                              Uri.parse(TerraComicRepository.officialSiteUrl),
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
                        setState(() => _tab = TerraComicFilterTab.values[i]),
                    items: [
                      AkTabItem(
                        key: const Key('terra-tab-all'),
                        label: '全部',
                        badge: comics == null || comics.isEmpty
                            ? null
                            : '${comics.length}',
                      ),
                      const AkTabItem(
                        key: Key('terra-tab-story'),
                        label: '正剧长篇',
                      ),
                      const AkTabItem(
                        key: Key('terra-tab-strip'),
                        label: '日常四格',
                      ),
                      const AkTabItem(
                        key: Key('terra-tab-album'),
                        label: '插画相簿',
                      ),
                      AkTabItem(
                        key: const Key('terra-tab-fav'),
                        label: '我的收藏',
                        badge: favCount == 0 ? null : '$favCount',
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
                      : _error != null && comics == null
                      ? Center(
                          child: AkEmpty(
                            icon: Icons.cloud_off_outlined,
                            title: '泰拉记事社目录加载失败',
                            message: '请检查网络连接后重试，或直接前往官方原站阅读。',
                            action: AkButton(
                              variant: AkButtonVariant.primary,
                              size: AkControlSize.sm,
                              label: '重试',
                              onPressed: () =>
                                  unawaited(_loadComics(forceRefresh: true)),
                            ),
                          ),
                        )
                      : CustomScrollView(
                          key: const PageStorageKey('terra-comics-scroll'),
                          slivers: [
                            if (latest != null && _query.trim().isEmpty)
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    20,
                                    12,
                                    20,
                                    4,
                                  ),
                                  child: AkPanel(
                                    key: const Key('terra-resume-banner'),
                                    padding: const EdgeInsets.all(10),
                                    borderColor: c.accent,
                                    child: Row(
                                      children: [
                                        SizedBox(
                                          width: 44,
                                          height: 58,
                                          child: HycdnImage(
                                            store: widget.store,
                                            url: latest.coverUrl,
                                            fallbackLabel: '',
                                            fallbackIcon:
                                                Icons.auto_stories_outlined,
                                            cacheWidth: 160,
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                '继续阅读 · ${latest.comicTitle}',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: AkTypography.md,
                                                  fontWeight: FontWeight.w700,
                                                  color: c.fg,
                                                ),
                                              ),
                                              const SizedBox(height: 3),
                                              Text(
                                                '${latest.episodeLabel} · 第 ${latest.pageNum} / ${latest.totalPages} 页',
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
                                        const SizedBox(width: 8),
                                        AkButton(
                                          variant: AkButtonVariant.primary,
                                          size: AkControlSize.sm,
                                          icon: Icons.play_arrow,
                                          label: '续读',
                                          onPressed: () =>
                                              unawaited(_resumeLatest(latest)),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            if (filtered.isEmpty)
                              SliverFillRemaining(
                                hasScrollBody: false,
                                child: AkEmpty(
                                  icon: Icons.auto_stories_outlined,
                                  title: _tab == TerraComicFilterTab.favorites
                                      ? '尚未收藏任何漫画'
                                      : '没有匹配的漫画作品',
                                  message: _tab == TerraComicFilterTab.favorites
                                      ? '进入漫画详情页点击收藏即可在这里快速查看。'
                                      : '试试更换筛选分类或搜索关键词。',
                                ),
                              )
                            else
                              SliverPadding(
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  12,
                                  20,
                                  28,
                                ),
                                sliver: SliverLayoutBuilder(
                                  builder: (context, constraints) {
                                    final w = constraints.crossAxisExtent;
                                    final cols = w >= 1120
                                        ? 5
                                        : w >= 860
                                        ? 4
                                        : w >= 580
                                        ? 3
                                        : 2;
                                    return SliverGrid.builder(
                                      gridDelegate:
                                          SliverGridDelegateWithFixedCrossAxisCount(
                                            crossAxisCount: cols,
                                            crossAxisSpacing: 12,
                                            mainAxisSpacing: 12,
                                            childAspectRatio: 0.66,
                                          ),
                                      itemCount: filtered.length,
                                      itemBuilder: (context, index) =>
                                          _comicCard(filtered[index]),
                                    );
                                  },
                                ),
                              ),
                          ],
                        ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _comicCard(TerraComicSummary comic) {
    final c = AkControlTheme.colorsOf(context);
    final progress = widget.progressStore.progressOf(comic.cid);
    final fav = widget.favorites.isComicFavorited(comic.cid);

    return DecoratedBox(
      key: ValueKey('terra-comic-card-${comic.cid}'),
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border.all(color: c.border),
      ),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _openComic(comic),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    HycdnImage(
                      store: widget.store,
                      url: comic.cover,
                      fallbackLabel: '',
                      fallbackIcon: Icons.auto_stories_outlined,
                      cacheWidth: 480,
                    ),
                    Positioned(
                      top: 6,
                      left: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        color: c.bgOverlay,
                        child: Text(
                          comic.typeLabel,
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFFFFFFFF),
                          ),
                        ),
                      ),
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
                    if (progress != null)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          color: c.bgOverlay,
                          child: Text(
                            '读至 ${progress.episodeLabel} · P${progress.pageNum}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 10.5,
                              color: Color(0xFFFFFFFF),
                            ),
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
                      comic.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AkTypography.sm,
                        fontWeight: FontWeight.w700,
                        color: c.fg,
                        height: 1.3,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      comic.authorLabel,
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
  }
}

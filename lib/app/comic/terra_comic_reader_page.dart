import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, KeyEvent, LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';

import 'terra_models.dart';
import 'terra_progress_store.dart';
import 'terra_repository.dart';

/// 《泰拉记事社》原生双模式漫画阅读器。
///
/// 支持：
/// - 竖向连续滚动模式（按 `pageInfos` 精确宽高比预先锁定高度，图片加载零跳动）；
/// - 横向翻页模式（遵循官方 `direction` 方向，支持桌面双页对开且自动识别 `doublePage` 跨页不拆散）；
/// - 滑窗预取 `[当前页 - 1, 当前页 + 3]`、每页独立失败重试、沉浸式 `AkHudScope` 控制栏与进度持久化。
class TerraComicReaderPage extends StatefulWidget {
  const TerraComicReaderPage({
    super.key,
    required this.comic,
    required this.initialEpisodeCid,
    this.initialPageNum = 1,
    required this.repository,
    required this.progressStore,
    this.onOpenExternalLink,
  });

  final TerraComicDetail comic;
  final String initialEpisodeCid;
  final int initialPageNum;
  final TerraComicRepository repository;
  final TerraProgressStore progressStore;
  final Future<void> Function(Uri uri)? onOpenExternalLink;

  @override
  State<TerraComicReaderPage> createState() => _TerraComicReaderPageState();
}

class _TerraComicReaderPageState extends State<TerraComicReaderPage> {
  late String _episodeCid = widget.initialEpisodeCid;
  TerraEpisodeDetail? _episodeDetail;
  bool _loadingEpisode = true;
  String? _episodeError;

  TerraReadMode? _modeOverride;
  TerraReadDirection? _directionOverride;
  late bool _doublePageEnabled = widget.progressStore.doublePageEnabled;
  bool _hudVisible = true;

  int _currentPage = 1;
  int _currentSpreadIndex = 0;
  PageController? _pageController;
  final ScrollController _verticalScroll = ScrollController();
  final Map<int, GlobalKey> _verticalPageKeys = <int, GlobalKey>{};
  int _pageRetryEpoch = 0;
  Timer? _progressDebounce;

  List<TerraEpisodeSummary> get _chronological =>
      widget.comic.chronologicalEpisodes;

  int get _currentChronoIndex =>
      _chronological.indexWhere((ep) => ep.cid == _episodeCid);

  TerraEpisodeSummary? get _currentEpisodeSummary {
    final idx = _currentChronoIndex;
    return idx >= 0 ? _chronological[idx] : null;
  }

  TerraEpisodeSummary? get _prevEpisode {
    final idx = _currentChronoIndex;
    return idx > 0 ? _chronological[idx - 1] : null;
  }

  TerraEpisodeSummary? get _nextEpisode {
    final idx = _currentChronoIndex;
    return idx >= 0 && idx + 1 < _chronological.length
        ? _chronological[idx + 1]
        : null;
  }

  TerraReadMode _effectiveMode(bool wideScreen) =>
      _modeOverride ?? widget.comic.defaultReadMode(wideScreen: wideScreen);

  TerraReadDirection get _effectiveDirection =>
      _directionOverride ?? widget.comic.defaultDirection;

  @override
  void initState() {
    super.initState();
    _currentPage = widget.initialPageNum < 1 ? 1 : widget.initialPageNum;
    _verticalScroll.addListener(_onVerticalScroll);
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
    unawaited(_loadEpisode(_episodeCid, initialPage: _currentPage));
  }

  @override
  void dispose() {
    _progressDebounce?.cancel();
    _flushProgressNow();
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    _verticalScroll.removeListener(_onVerticalScroll);
    _verticalScroll.dispose();
    _pageController?.dispose();
    super.dispose();
  }

  bool _handleKeyEvent(KeyEvent event) {
    if (!mounted || event is! KeyDownEvent) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    final wide = MediaQuery.sizeOf(context).width >= 840;
    final mode = _effectiveMode(wide);
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.escape) {
      Navigator.of(context).maybePop();
      return true;
    }
    if (mode != TerraReadMode.horizontalPage) return false;

    final rtl = _effectiveDirection == TerraReadDirection.rtl;
    if (key == LogicalKeyboardKey.arrowRight) {
      if (rtl) {
        _stepSpread(-1);
      } else {
        _stepSpread(1);
      }
      return true;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (rtl) {
        _stepSpread(1);
      } else {
        _stepSpread(-1);
      }
      return true;
    }
    if (key == LogicalKeyboardKey.space) {
      _stepSpread(1);
      return true;
    }
    return false;
  }

  Future<void> _loadEpisode(String episodeCid, {int initialPage = 1}) async {
    setState(() {
      _episodeCid = episodeCid;
      _loadingEpisode = true;
      _episodeError = null;
      _episodeDetail = null;
      _verticalPageKeys.clear();
    });
    try {
      final detail = await widget.repository.loadEpisodeDetail(
        widget.comic.cid,
        episodeCid,
      );
      if (!mounted || _episodeCid != episodeCid) return;
      final clampedPage = detail.pageCount > 0
          ? initialPage.clamp(1, detail.pageCount)
          : 1;
      setState(() {
        _episodeDetail = detail;
        _loadingEpisode = false;
        _currentPage = clampedPage;
      });
      _syncPagedControllerToPage(clampedPage, jump: true);
      _prefetchAround(clampedPage, detail.pageCount);
      _scheduleSaveProgress();
      if (clampedPage > 1 && _verticalScroll.hasClients) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _jumpVerticalToPage(clampedPage);
        });
      }
    } catch (error) {
      if (!mounted || _episodeCid != episodeCid) return;
      setState(() {
        _loadingEpisode = false;
        _episodeError = '$error';
      });
    }
  }

  List<TerraPageSpread> _buildSpreads(TerraEpisodeDetail detail, bool wide) =>
      TerraPageSpread.buildSpreads(
        detail.pageInfos,
        doublePageEnabled: wide && _doublePageEnabled,
      );

  void _syncPagedControllerToPage(int pageNum, {required bool jump}) {
    final detail = _episodeDetail;
    if (detail == null || !mounted) return;
    final wide = MediaQuery.sizeOf(context).width >= 840;
    final spreads = _buildSpreads(detail, wide);
    var spreadIdx = spreads.indexWhere((s) => s.pageNumbers.contains(pageNum));
    if (spreadIdx < 0) spreadIdx = 0;
    _currentSpreadIndex = spreadIdx;
    final ctrl = _pageController;
    if (ctrl == null) {
      _pageController = PageController(initialPage: spreadIdx);
    } else if (ctrl.hasClients) {
      if (jump) {
        ctrl.jumpToPage(spreadIdx);
      } else {
        unawaited(
          ctrl.animateToPage(
            spreadIdx,
            duration: AkMotion.duration(context, AkMotion.fast),
            curve: Curves.easeOutCubic,
          ),
        );
      }
    } else {
      ctrl.dispose();
      _pageController = PageController(initialPage: spreadIdx);
    }
  }

  void _stepSpread(int delta) {
    final detail = _episodeDetail;
    if (detail == null) return;
    final wide = MediaQuery.sizeOf(context).width >= 840;
    final spreads = _buildSpreads(detail, wide);
    final next = _currentSpreadIndex + delta;
    if (next < 0) {
      final prev = _prevEpisode;
      if (prev != null) {
        unawaited(_loadEpisode(prev.cid));
      } else {
        AkToast.show(context, '已经是第一页');
      }
      return;
    }
    if (next >= spreads.length) {
      final nextEp = _nextEpisode;
      if (nextEp != null) {
        unawaited(_loadEpisode(nextEp.cid));
      } else {
        AkToast.show(context, '已经是最后一页');
      }
      return;
    }
    final ctrl = _pageController;
    if (ctrl != null && ctrl.hasClients) {
      unawaited(
        ctrl.animateToPage(
          next,
          duration: AkMotion.duration(context, AkMotion.fast),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  void _jumpVerticalToPage(int pageNum) {
    final key = _verticalPageKeys[pageNum];
    final ctx = key?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.0,
        duration: Duration.zero,
      );
    }
  }

  void _onVerticalScroll() {
    final detail = _episodeDetail;
    if (detail == null || detail.pageCount == 0 || !_verticalScroll.hasClients) {
      return;
    }
    final maxExtent = _verticalScroll.position.maxScrollExtent;
    if (maxExtent <= 0) return;
    final ratio = (_verticalScroll.offset / maxExtent).clamp(0.0, 1.0);
    final estimatedPage = (ratio * (detail.pageCount - 1)).round() + 1;
    if (estimatedPage != _currentPage) {
      setState(() => _currentPage = estimatedPage);
      _prefetchAround(estimatedPage, detail.pageCount);
      _scheduleSaveProgress();
    }
  }

  void _prefetchAround(int centerPage, int totalPages) {
    widget.repository.prefetchPages(
      widget.comic.cid,
      _episodeCid,
      [centerPage - 1, centerPage, centerPage + 1, centerPage + 2, centerPage + 3],
      totalPages,
    );
  }

  void _scheduleSaveProgress() {
    _progressDebounce?.cancel();
    _progressDebounce = Timer(const Duration(milliseconds: 350), _flushProgressNow);
  }

  void _flushProgressNow() {
    final detail = _episodeDetail;
    final summary = _currentEpisodeSummary;
    if (detail == null || summary == null) return;
    unawaited(
      widget.progressStore.recordProgress(
        comicCid: widget.comic.cid,
        comicTitle: widget.comic.title,
        coverUrl: widget.comic.cover,
        episodeCid: summary.cid,
        episodeLabel: summary.displayLabel,
        pageNum: _currentPage,
        totalPages: detail.pageCount,
      ),
    );
  }

  Future<void> _openEpisodeDrawer() async {
    final episodes = _chronological;
    await showAkDialog<void>(
      context: context,
      builder: (dialogContext) {
        final c = AkControlTheme.colorsOf(dialogContext);
        return AkDialog(
          title: '选择话数（${episodes.length}）',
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
            constraints: const BoxConstraints(maxHeight: 400),
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: episodes.length,
              separatorBuilder: (_, _) =>
                  Divider(height: 1, color: c.borderSubtle),
              itemBuilder: (context, index) {
                final ep = episodes[index];
                final active = ep.cid == _episodeCid;
                return AkListItem(
                  dense: true,
                  selected: active,
                  title: Text(
                    ep.displayLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AkTypography.sm,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                      color: active ? c.accent : c.fg,
                    ),
                  ),
                  trailing: active
                      ? Icon(Icons.check, size: 16, color: c.accent)
                      : null,
                  onTap: () {
                    Navigator.of(dialogContext).pop();
                    if (!active) unawaited(_loadEpisode(ep.cid));
                  },
                );
              },
            ),
          ),
        );
      },
    );
  }

  Widget _buildVerticalReader(TerraEpisodeDetail detail) {
    final nextEp = _nextEpisode;
    return GestureDetector(
      onTap: () => setState(() => _hudVisible = !_hudVisible),
      child: InteractiveViewer(
        minScale: 1.0,
        maxScale: 3.0,
        child: ListView.builder(
          key: Key('terra-vertical-reader-$_episodeCid'),
          controller: _verticalScroll,
          padding: const EdgeInsets.only(top: 64, bottom: 110),
          itemCount: detail.pageCount + (nextEp != null ? 1 : 0),
          itemBuilder: (context, index) {
            if (index >= detail.pageCount) {
              return Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 860),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
                    child: AkHudScope(
                      child: AkPanel(
                        padding: const EdgeInsets.all(16),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    '本话阅读完毕',
                                    style: TextStyle(
                                      fontSize: AkTypography.xs,
                                      color: Color(0xFFB0B8C2),
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    '下一话：${nextEp!.displayLabel}',
                                    style: const TextStyle(
                                      fontSize: AkTypography.base,
                                      fontWeight: FontWeight.w700,
                                      color: Color(0xFFFFFFFF),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            AkButton(
                              key: const Key('terra-vertical-next-ep'),
                              variant: AkButtonVariant.primary,
                              size: AkControlSize.sm,
                              icon: Icons.arrow_forward,
                              label: '进入下一话',
                              onPressed: () => unawaited(_loadEpisode(nextEp.cid)),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }
            final pageNum = index + 1;
            final info = detail.pageInfos[index];
            final pageKey = _verticalPageKeys.putIfAbsent(
              pageNum,
              GlobalKey.new,
            );
            return Center(
              key: pageKey,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 900),
                child: AspectRatio(
                  aspectRatio: info.aspectRatio,
                  child: _TerraComicPageImage(
                    key: ValueKey(
                      'terra-page-$_episodeCid-$pageNum-$_pageRetryEpoch',
                    ),
                    repository: widget.repository,
                    comicCid: widget.comic.cid,
                    episodeCid: _episodeCid,
                    pageNum: pageNum,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildHorizontalReader(TerraEpisodeDetail detail, bool wide) {
    final spreads = _buildSpreads(detail, wide);
    final rtl = _effectiveDirection == TerraReadDirection.rtl;
    final controller = _pageController ??= PageController(
      initialPage: _currentSpreadIndex.clamp(0, spreads.length - 1),
    );

    return LayoutBuilder(
      builder: (context, constraints) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) {
          final dx = details.localPosition.dx;
          final w = constraints.maxWidth;
          if (dx < w * 0.28) {
            _stepSpread(rtl ? 1 : -1);
          } else if (dx > w * 0.72) {
            _stepSpread(rtl ? -1 : 1);
          } else {
            setState(() => _hudVisible = !_hudVisible);
          }
        },
        child: PageView.builder(
          key: Key(
            'terra-horizontal-reader-$_episodeCid-${wide && _doublePageEnabled}-${_effectiveDirection.name}',
          ),
          controller: controller,
          reverse: rtl,
          itemCount: spreads.length,
          onPageChanged: (spreadIndex) {
            final spread = spreads[spreadIndex];
            setState(() {
              _currentSpreadIndex = spreadIndex;
              _currentPage = spread.primaryPage;
            });
            _prefetchAround(spread.primaryPage, detail.pageCount);
            _scheduleSaveProgress();
          },
          itemBuilder: (context, spreadIndex) {
            final spread = spreads[spreadIndex];
            final orderedPages = spread.pageNumbers.length == 2 && rtl
                ? [spread.pageNumbers[1], spread.pageNumbers[0]]
                : spread.pageNumbers;
            return InteractiveViewer(
              minScale: 1.0,
              maxScale: 4.0,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 12,
                  ),
                  child: orderedPages.length == 1
                      ? _TerraComicPageImage(
                          key: ValueKey(
                            'terra-page-$_episodeCid-${orderedPages.first}-$_pageRetryEpoch',
                          ),
                          repository: widget.repository,
                          comicCid: widget.comic.cid,
                          episodeCid: _episodeCid,
                          pageNum: orderedPages.first,
                          fit: BoxFit.contain,
                        )
                      : Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerRight,
                                child: _TerraComicPageImage(
                                  key: ValueKey(
                                    'terra-page-$_episodeCid-${orderedPages[0]}-$_pageRetryEpoch',
                                  ),
                                  repository: widget.repository,
                                  comicCid: widget.comic.cid,
                                  episodeCid: _episodeCid,
                                  pageNum: orderedPages[0],
                                  fit: BoxFit.contain,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: _TerraComicPageImage(
                                  key: ValueKey(
                                    'terra-page-$_episodeCid-${orderedPages[1]}-$_pageRetryEpoch',
                                  ),
                                  repository: widget.repository,
                                  comicCid: widget.comic.cid,
                                  episodeCid: _episodeCid,
                                  pageNum: orderedPages[1],
                                  fit: BoxFit.contain,
                                ),
                              ),
                            ),
                          ],
                        ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 840;
    final mode = _effectiveMode(wide);
    final detail = _episodeDetail;
    final epLabel = _currentEpisodeSummary?.displayLabel ?? '';

    return Scaffold(
      backgroundColor: const Color(0xFF0A0B0C),
      body: Stack(
        children: [
          Positioned.fill(
            child: _loadingEpisode
                ? const Center(child: AkSpinner(size: 32))
                : _episodeError != null && detail == null
                ? AkHudScope(
                    child: Center(
                      child: AkEmpty(
                        icon: Icons.broken_image_outlined,
                        title: '本话加载失败',
                        message: '请检查网络连接后重试。',
                        action: AkButton(
                          variant: AkButtonVariant.primary,
                          size: AkControlSize.sm,
                          label: '重试',
                          onPressed: () => unawaited(
                            _loadEpisode(_episodeCid, initialPage: _currentPage),
                          ),
                        ),
                      ),
                    ),
                  )
                : detail == null || detail.pageCount == 0
                ? const AkHudScope(
                    child: Center(
                      child: AkEmpty(
                        icon: Icons.auto_stories_outlined,
                        title: '本话暂无页面',
                        message: '请切换到其他话数阅读。',
                      ),
                    ),
                  )
                : mode == TerraReadMode.verticalScroll
                ? _buildVerticalReader(detail)
                : _buildHorizontalReader(detail, wide),
          ),
          if (_hudVisible)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: AkHudScope(
                child: Container(
                  key: const Key('terra-reader-top-hud'),
                  color: AkSemantic.hudOverlay.bgSurface.withValues(alpha: 0.92),
                  child: SafeArea(
                    bottom: false,
                    child: SizedBox(
                      height: 48,
                      child: Row(
                        children: [
                          const SizedBox(width: 6),
                          AkIconButton(
                            size: AkControlSize.sm,
                            tooltip: '返回',
                            icon: Icons.arrow_back,
                            onPressed: () => Navigator.of(context).maybePop(),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  widget.comic.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: AkTypography.sm,
                                    fontWeight: FontWeight.w700,
                                    color: AkSemantic.hudOverlay.fg,
                                  ),
                                ),
                                if (epLabel.isNotEmpty)
                                  Text(
                                    epLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: AkTypography.xs,
                                      color: AkSemantic.hudOverlay.fgMuted,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          AkIconButton(
                            key: const Key('terra-reader-episodes-btn'),
                            size: AkControlSize.sm,
                            tooltip: '话数目录',
                            icon: Icons.list,
                            onPressed: () => unawaited(_openEpisodeDrawer()),
                          ),
                          if (widget.onOpenExternalLink != null)
                            AkIconButton(
                              size: AkControlSize.sm,
                              tooltip: '前往官网',
                              icon: Icons.open_in_new,
                              onPressed: () => unawaited(
                                widget.onOpenExternalLink!(
                                  TerraComicRepository.comicOfficialUri(
                                    widget.comic.cid,
                                  ),
                                ),
                              ),
                            ),
                          const SizedBox(width: 6),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (_hudVisible && detail != null && detail.pageCount > 0)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: AkHudScope(
                child: Container(
                  key: const Key('terra-reader-bottom-hud'),
                  color: AkSemantic.hudOverlay.bgSurface.withValues(alpha: 0.92),
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  child: SafeArea(
                    top: false,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Text(
                              '$_currentPage / ${detail.pageCount}',
                              style: AkTypography.tabular.copyWith(
                                fontSize: AkTypography.xs,
                                color: AkSemantic.hudOverlay.fg,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: AkSlider(
                                key: const Key('terra-reader-page-slider'),
                                value: _currentPage
                                    .clamp(1, detail.pageCount)
                                    .toDouble(),
                                min: 1,
                                max: detail.pageCount > 1
                                    ? detail.pageCount.toDouble()
                                    : 2,
                                divisions: detail.pageCount > 1
                                    ? detail.pageCount - 1
                                    : null,
                                onChanged: detail.pageCount <= 1
                                    ? null
                                    : (v) {
                                        final page = v.round().clamp(
                                          1,
                                          detail.pageCount,
                                        );
                                        setState(() => _currentPage = page);
                                        if (mode ==
                                            TerraReadMode.horizontalPage) {
                                          _syncPagedControllerToPage(
                                            page,
                                            jump: true,
                                          );
                                        } else {
                                          _jumpVerticalToPage(page);
                                        }
                                        _prefetchAround(page, detail.pageCount);
                                        _scheduleSaveProgress();
                                      },
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Wrap(
                              spacing: 6,
                              children: [
                                AkButton(
                                  variant: AkButtonVariant.outline,
                                  size: AkControlSize.xs,
                                  icon: Icons.chevron_left,
                                  label: '上一话',
                                  onPressed: _prevEpisode == null
                                      ? null
                                      : () => unawaited(
                                          _loadEpisode(_prevEpisode!.cid),
                                        ),
                                ),
                                AkButton(
                                  variant: AkButtonVariant.outline,
                                  size: AkControlSize.xs,
                                  icon: Icons.chevron_right,
                                  label: '下一话',
                                  onPressed: _nextEpisode == null
                                      ? null
                                      : () => unawaited(
                                          _loadEpisode(_nextEpisode!.cid),
                                        ),
                                ),
                              ],
                            ),
                            Wrap(
                              spacing: 6,
                              children: [
                                AkButton(
                                  key: const Key('terra-reader-mode-btn'),
                                  variant: AkButtonVariant.outline,
                                  size: AkControlSize.xs,
                                  icon: mode == TerraReadMode.verticalScroll
                                      ? Icons.view_day_outlined
                                      : Icons.auto_stories_outlined,
                                  label: mode == TerraReadMode.verticalScroll
                                      ? '竖向条漫'
                                      : '横向翻页',
                                  onPressed: () {
                                    final nextMode =
                                        mode == TerraReadMode.verticalScroll
                                        ? TerraReadMode.horizontalPage
                                        : TerraReadMode.verticalScroll;
                                    setState(() => _modeOverride = nextMode);
                                    if (nextMode ==
                                        TerraReadMode.horizontalPage) {
                                      _syncPagedControllerToPage(
                                        _currentPage,
                                        jump: true,
                                      );
                                    }
                                  },
                                ),
                                if (mode == TerraReadMode.horizontalPage)
                                  AkButton(
                                    key: const Key('terra-reader-dir-btn'),
                                    variant: AkButtonVariant.outline,
                                    size: AkControlSize.xs,
                                    label:
                                        _effectiveDirection ==
                                            TerraReadDirection.rtl
                                        ? '右→左翻页'
                                        : '左→右翻页',
                                    onPressed: () => setState(() {
                                      _directionOverride =
                                          _effectiveDirection ==
                                              TerraReadDirection.rtl
                                          ? TerraReadDirection.ltr
                                          : TerraReadDirection.rtl;
                                    }),
                                  ),
                                if (mode == TerraReadMode.horizontalPage &&
                                    wide)
                                  AkButton(
                                    key: const Key('terra-reader-double-btn'),
                                    variant: _doublePageEnabled
                                        ? AkButtonVariant.primary
                                        : AkButtonVariant.outline,
                                    size: AkControlSize.xs,
                                    label: _doublePageEnabled ? '双页对开' : '单页',
                                    onPressed: () {
                                      final next = !_doublePageEnabled;
                                      setState(() => _doublePageEnabled = next);
                                      unawaited(
                                        widget.progressStore
                                            .setDoublePageEnabled(next),
                                      );
                                      _syncPagedControllerToPage(
                                        _currentPage,
                                        jump: true,
                                      );
                                    },
                                  ),
                                AkIconButton(
                                  size: AkControlSize.xs,
                                  tooltip: '重新加载当前页图片',
                                  icon: Icons.refresh,
                                  onPressed: () =>
                                      setState(() => _pageRetryEpoch++),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _TerraComicPageImage extends StatefulWidget {
  const _TerraComicPageImage({
    super.key,
    required this.repository,
    required this.comicCid,
    required this.episodeCid,
    required this.pageNum,
    required this.fit,
  });

  final TerraComicRepository repository;
  final String comicCid;
  final String episodeCid;
  final int pageNum;
  final BoxFit fit;

  @override
  State<_TerraComicPageImage> createState() => _TerraComicPageImageState();
}

class _TerraComicPageImageState extends State<_TerraComicPageImage> {
  Future<Uint8List>? _future;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _TerraComicPageImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.comicCid != widget.comicCid ||
        oldWidget.episodeCid != widget.episodeCid ||
        oldWidget.pageNum != widget.pageNum) {
      _load();
    }
  }

  void _load() {
    final hit = widget.repository.peekPage(
      widget.comicCid,
      widget.episodeCid,
      widget.pageNum,
    );
    _future = hit != null
        ? Future<Uint8List>.value(hit)
        : widget.repository.loadPageBytes(
            widget.comicCid,
            widget.episodeCid,
            widget.pageNum,
          );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.hasData && snapshot.data!.isNotEmpty) {
          return Image.memory(
            snapshot.data!,
            fit: widget.fit,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => _errorPlaceholder(),
          );
        }
        if (snapshot.hasError) {
          return _errorPlaceholder();
        }
        return Container(
          color: const Color(0xFF141517),
          alignment: Alignment.center,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const AkSpinner(size: 24),
              const SizedBox(height: 8),
              Text(
                'P.${widget.pageNum}',
                style: AkTypography.tacticalCode.copyWith(
                  fontSize: AkTypography.xs,
                  color: const Color(0xFF8C96A4),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _errorPlaceholder() => AkHudScope(
    child: Container(
      color: const Color(0xFF141517),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.broken_image_outlined,
            size: 28,
            color: Color(0xFF8C96A4),
          ),
          const SizedBox(height: 8),
          Text(
            '第 ${widget.pageNum} 页加载失败',
            style: const TextStyle(
              fontSize: AkTypography.sm,
              color: Color(0xFFD0D5DC),
            ),
          ),
          const SizedBox(height: 8),
          AkButton(
            variant: AkButtonVariant.outline,
            size: AkControlSize.xs,
            icon: Icons.refresh,
            label: '重试',
            onPressed: () => setState(_load),
          ),
        ],
      ),
    ),
  );
}

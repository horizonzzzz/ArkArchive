import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/comic/terra_comic_detail_page.dart';
import 'package:arknights_story_player/app/comic/terra_comic_page.dart';
import 'package:arknights_story_player/app/comic/terra_comic_reader_page.dart';
import 'package:arknights_story_player/app/comic/terra_models.dart';
import 'package:arknights_story_player/app/comic/terra_progress_store.dart';
import 'package:arknights_story_player/app/comic/terra_repository.dart';
import 'package:arknights_story_player/app/media/media_favorites_store.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/file_cache.dart';

import '../helpers/memory_cache.dart';

/// 1x1 透明 PNG 最小合法图像字节，供阅读器渲染测试使用。
final Uint8List _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

http.Response _jsonResp(Object body, {int status = 200}) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: const {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  group('TerraPageSpread 跨页编组算法', () {
    test('双页模式保留封面单页与 doublePage 跨页不拆散，单页模式严格每屏 1 页', () {
      const pages = [
        TerraPageInfo(width: 1200, height: 1691, doublePage: false), // 1 封面
        TerraPageInfo(width: 1200, height: 1691, doublePage: false), // 2
        TerraPageInfo(width: 1200, height: 1691, doublePage: false), // 3
        TerraPageInfo(width: 2400, height: 1691, doublePage: true), // 4 跨页
        TerraPageInfo(width: 1200, height: 1691, doublePage: false), // 5
      ];
      final doubleSpreads = TerraPageSpread.buildSpreads(
        pages,
        doublePageEnabled: true,
      );
      expect(
        doubleSpreads.map((s) => s.pageNumbers).toList(),
        [
          [1],
          [2, 3],
          [4],
          [5],
        ],
      );
      expect(doubleSpreads[2].isDoublePage, isTrue);

      final singleSpreads = TerraPageSpread.buildSpreads(
        pages,
        doublePageEnabled: false,
      );
      expect(singleSpreads.length, 5);
    });
  });

  group('TerraComicRepository 有界逻辑键页面缓存与进度保留', () {
    test('按稳定逻辑键缓存单页、403 自动重换签名链、超限按 LRU 裁剪，且清空缓存保留进度', () async {
      final cache = MemoryCache();
      var page1MetaCalls = 0;
      const expiredPage1 = 'https://res01.hycdn.cn/exp/1111/comic/pic/p1.jpg';
      const freshPage1 = 'https://res01.hycdn.cn/ok/2222/comic/pic/p1.jpg';
      const freshPage2 = 'https://res01.hycdn.cn/ok/3333/comic/pic/p2.jpg';
      const freshPage3 = 'https://res01.hycdn.cn/ok/4444/comic/pic/p3.jpg';

      final client = MockClient((request) async {
        final url = request.url.toString();
        if (url == TerraComicRepository.pageMetaUri('3114', '6303', 1).toString()) {
          page1MetaCalls++;
          return _jsonResp({
            'code': 0,
            'data': {
              'pageNum': 1,
              'url': page1MetaCalls == 1 ? expiredPage1 : freshPage1,
            },
          });
        }
        if (url == TerraComicRepository.pageMetaUri('3114', '6303', 2).toString()) {
          return _jsonResp({
            'code': 0,
            'data': {'pageNum': 2, 'url': freshPage2},
          });
        }
        if (url == TerraComicRepository.pageMetaUri('3114', '6303', 3).toString()) {
          return _jsonResp({
            'code': 0,
            'data': {'pageNum': 3, 'url': freshPage3},
          });
        }
        if (url == expiredPage1) return http.Response('forbidden', 403);
        if (url == freshPage1) {
          return http.Response.bytes(Uint8List.fromList(List.filled(60, 1)), 200);
        }
        if (url == freshPage2) {
          return http.Response.bytes(Uint8List.fromList(List.filled(60, 2)), 200);
        }
        if (url == freshPage3) {
          return http.Response.bytes(Uint8List.fromList(List.filled(60, 3)), 200);
        }
        return http.Response('not found', 404);
      });

      final store = AssetStore(client: client, cache: cache);
      addTearDown(store.close);
      // 设 120 字节上限：最多留 2 页，第 3 页写入时应淘汰最久未读的第 1 页。
      final repo = TerraComicRepository(store, pageCacheLimitBytes: 120);
      final progress = TerraProgressStore(store);

      final p1 = await repo.loadPageBytes('3114', '6303', 1);
      expect(p1.length, 60);
      expect(page1MetaCalls, 2); // 首次 403 自动重换链
      // 不把带签名 URL 写入磁盘缓存，只存稳定逻辑键。
      expect(cache.data.containsKey(Uri.parse(freshPage1)), isFalse);
      expect(
        cache.buckets[FileCache.comicPagesBucket]?.containsKey(
          TerraComicRepository.pageLogicalKey('3114', '6303', 1),
        ),
        isTrue,
      );

      await repo.loadPageBytes('3114', '6303', 2);
      await repo.loadPageBytes('3114', '6303', 3);
      expect(
        cache.buckets[FileCache.comicPagesBucket]?.containsKey(
          TerraComicRepository.pageLogicalKey('3114', '6303', 1),
        ),
        isFalse,
      );
      expect(await repo.comicPagesCacheBytes(), 120);

      // 记录阅读进度后清空媒体缓存，页面缓存清空但阅读进度永久保留。
      await progress.recordProgress(
        comicCid: '3114',
        comicTitle: '序言组曲：火与路',
        coverUrl: '',
        episodeCid: '6303',
        episodeLabel: '02 · 下篇',
        pageNum: 2,
        totalPages: 3,
      );
      await store.clearCache();
      expect(await repo.comicPagesCacheBytes(), 0);

      final reloadedProgress = TerraProgressStore(store);
      await reloadedProgress.load();
      expect(reloadedProgress.progressOf('3114')?.pageNum, 2);
      expect(reloadedProgress.progressOf('3114')?.readEpisodeCids, {'6303'});
    });

    test('漫画详情支持 TTL 自动刷新、列表刷新失效与离线缓存回退', () async {
      final cache = MemoryCache();
      var now = DateTime.utc(2027, 1, 2, 10, 0, 0);
      var detailCalls = 0;
      var failRemote = false;

      final client = MockClient((request) async {
        final url = request.url.toString();
        if (url == TerraComicRepository.comicsUri.toString()) {
          return _jsonResp({
            'code': 0,
            'data': [
              {
                'cid': '3114',
                'type': 1,
                'cover': '',
                'title': '序言组曲：火与路',
                'subtitle': '',
                'authors': ['鹰角网络'],
              },
            ],
          });
        }
        if (url == TerraComicRepository.comicDetailUri('3114').toString()) {
          if (failRemote) {
            return http.Response('offline', 503);
          }
          detailCalls++;
          return _jsonResp({
            'code': 0,
            'data': {
              'cid': '3114',
              'type': 1,
              'cover': '',
              'title': '序言组曲：火与路',
              'subtitle': '',
              'authors': ['鹰角网络'],
              'keywords': [],
              'introduction': '简介',
              'direction': 'left',
              'episodes': [
                for (var i = detailCalls; i >= 1; i--)
                  {
                    'cid': 'ep_$i',
                    'type': 1,
                    'shortTitle': '0$i',
                    'title': '第$i话',
                    'displayTime': 1793289600 + i,
                  },
              ],
              'updateTime': 1793289600 + detailCalls,
            },
          });
        }
        return http.Response('not found', 404);
      });

      final store = AssetStore(client: client, cache: cache);
      addTearDown(store.close);
      final repo = TerraComicRepository(
        store,
        detailCacheTtl: const Duration(minutes: 30),
        clock: () => now,
      );

      final first = await repo.loadComicDetail('3114');
      expect(first.episodes, hasLength(1));
      expect(detailCalls, 1);

      // TTL 内命中缓存不重复请求。
      now = now.add(const Duration(minutes: 10));
      final cached = await repo.loadComicDetail('3114');
      expect(cached.episodes, hasLength(1));
      expect(detailCalls, 1);

      // 超过 TTL 后自动联网拉取新话数。
      now = now.add(const Duration(minutes: 25));
      final refreshed = await repo.loadComicDetail('3114');
      expect(refreshed.episodes, hasLength(2));
      expect(detailCalls, 2);

      // 主动刷新列表后，详情时间戳失效，再次读取会拉取最新话数。
      await repo.refreshComics();
      final afterListRefresh = await repo.loadComicDetail('3114');
      expect(afterListRefresh.episodes, hasLength(3));
      expect(detailCalls, 3);

      // 过期且远端不可用时平滑回退本地缓存。
      now = now.add(const Duration(hours: 2));
      failRemote = true;
      final offlineFallback = await repo.loadComicDetail('3114');
      expect(offlineFallback.episodes, hasLength(3));
    });

    test('漫画单页持续 503 下载失败不会产生未捕获异步异常且允许后续重试', () async {
      final cache = MemoryCache();
      var shouldFail = true;
      final client = MockClient((request) async {
        if (shouldFail) {
          return http.Response('unavailable', 503);
        }
        final url = request.url.toString();
        if (url.contains('/page?pageNum=1')) {
          return _jsonResp({
            'code': 0,
            'data': {
              'pageNum': 1,
              'url': 'https://res01.hycdn.cn/ok/retry/p1.png',
            },
          });
        }
        if (url == 'https://res01.hycdn.cn/ok/retry/p1.png') {
          return http.Response.bytes(_tinyPng, 200);
        }
        return http.Response('not found', 404);
      });

      final store = AssetStore(client: client, cache: cache);
      addTearDown(store.close);
      final repo = TerraComicRepository(store);

      final uncaught = <Object>[];
      await runZonedGuarded(
        () async {
          await expectLater(
            repo.loadPageBytes('3114', '6303', 1),
            throwsA(isA<Object>()),
          );
          await Future<void>.delayed(Duration.zero);
        },
        (error, _) => uncaught.add(error),
      );
      expect(uncaught, isEmpty);

      // in-flight 已清理，恢复网络后重试成功。
      shouldFail = false;
      final bytes = await repo.loadPageBytes('3114', '6303', 1);
      expect(bytes, _tinyPng);
    });
  });

  group('泰拉记事社列表、详情与双模式阅读器交互', () {
    testWidgets('列表筛选、详情正倒序切换以及竖向/横向双模式阅读器', (tester) async {
      final cache = MemoryCache();
      final client = MockClient((request) async {
        final url = request.url.toString();
        if (url == TerraComicRepository.comicsUri.toString()) {
          return _jsonResp({
            'code': 0,
            'data': [
              {
                'cid': '3114',
                'type': 1,
                'cover': '',
                'title': '序言组曲：火与路',
                'subtitle': '',
                'authors': ['鹰角网络'],
              },
              {
                'cid': '6253',
                'type': 3,
                'cover': '',
                'title': '123罗德岛！？',
                'subtitle': '',
                'authors': ['鹰角网络'],
              },
            ],
          });
        }
        if (url == TerraComicRepository.comicDetailUri('3114').toString()) {
          return _jsonResp({
            'code': 0,
            'data': {
              'cid': '3114',
              'type': 1,
              'cover': '',
              'title': '序言组曲：火与路',
              'subtitle': '',
              'authors': ['鹰角网络'],
              'keywords': ['塔露拉'],
              'introduction': '浴火前行',
              'direction': 'left',
              'readConfig': {
                'pageMode': 'double',
                'displayDirection': 'horizontal',
              },
              'episodes': [
                {
                  'cid': '6303',
                  'type': 1,
                  'shortTitle': '02',
                  'title': '下篇',
                  'displayTime': 1793376000,
                },
                {
                  'cid': '1565',
                  'type': 1,
                  'shortTitle': '01',
                  'title': '上篇',
                  'displayTime': 1793289600,
                },
              ],
              'updateTime': 1793289600,
            },
          });
        }
        if (url ==
            TerraComicRepository.episodeDetailUri('3114', '1565').toString()) {
          return _jsonResp({
            'code': 0,
            'data': {
              'title': '上篇',
              'shortTitle': '01',
              'type': 1,
              'likes': 100,
              'pageInfos': [
                {'width': 1200, 'height': 1691, 'doublePage': false},
                {'width': 1200, 'height': 1691, 'doublePage': false},
                {'width': 1200, 'height': 1691, 'doublePage': false},
              ],
            },
          });
        }
        if (url.contains('/page?pageNum=')) {
          return _jsonResp({
            'code': 0,
            'data': {
              'pageNum': 1,
              'url': 'https://res01.hycdn.cn/sig/1111/comic/pic/page.png',
            },
          });
        }
        if (url == 'https://res01.hycdn.cn/sig/1111/comic/pic/page.png') {
          return http.Response.bytes(_tinyPng, 200);
        }
        return http.Response('not found', 404);
      });

      final store = AssetStore(client: client, cache: cache);
      addTearDown(store.close);
      final repo = TerraComicRepository(store);
      final progress = TerraProgressStore(store);
      final favorites = MediaFavoritesStore(store);

      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: TerraComicPage(
              repository: repo,
              progressStore: progress,
              store: store,
              favorites: favorites,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 列表显示两部作品，按「日常四格」筛选后仅留《123罗德岛！？》。
      expect(find.text('序言组曲：火与路'), findsOneWidget);
      expect(find.text('123罗德岛！？'), findsOneWidget);
      await tester.tap(find.byKey(const Key('terra-tab-strip')));
      await tester.pumpAndSettle();
      expect(find.text('序言组曲：火与路'), findsNothing);
      expect(find.text('123罗德岛！？'), findsOneWidget);

      // 切回全部并进入《序言组曲：火与路》详情页。
      await tester.tap(find.byKey(const Key('terra-tab-all')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('terra-comic-card-3114')));
      await tester.pumpAndSettle();
      expect(find.byType(TerraComicDetailPage), findsOneWidget);
      expect(find.text('浴火前行'), findsOneWidget);

      // 正序/倒序切换与开始阅读进入阅读器。
      await tester.tap(find.byKey(const Key('terra-episode-sort-btn')));
      await tester.pumpAndSettle();
      expect(find.text('倒序'), findsOneWidget);

      await tester.tap(find.byKey(const Key('terra-detail-primary-cta')));
      await tester.pumpAndSettle();
      expect(find.byType(TerraComicReaderPage), findsOneWidget);
      expect(find.byKey(const Key('terra-reader-top-hud')), findsOneWidget);
      expect(find.byKey(const Key('terra-reader-bottom-hud')), findsOneWidget);
      expect(find.text('右→左翻页'), findsOneWidget);

      // 切换至竖向条漫模式并确认渲染正常。
      await tester.tap(find.byKey(const Key('terra-reader-mode-btn')));
      await tester.pumpAndSettle();
      expect(find.text('竖向条漫'), findsOneWidget);

      // 阅读进度已写入。
      await tester.pump(const Duration(milliseconds: 400));
      expect(progress.progressOf('3114')?.episodeCid, '1565');
    });
  });
}

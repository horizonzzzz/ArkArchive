import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/collections/collections_store.dart';
import 'package:arknights_story_player/app/media/media_audio_coordinator.dart';
import 'package:arknights_story_player/app/media/media_favorites_store.dart';
import 'package:arknights_story_player/app/music/lrc_parser.dart';
import 'package:arknights_story_player/app/music/msr_audio_controller.dart';
import 'package:arknights_story_player/app/music/msr_mini_player.dart';
import 'package:arknights_story_player/app/music/msr_models.dart';
import 'package:arknights_story_player/app/music/msr_music_page.dart';
import 'package:arknights_story_player/app/music/msr_now_playing_page.dart';
import 'package:arknights_story_player/app/music/msr_repository.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/file_cache.dart';

import '../helpers/memory_cache.dart';

class _FakeMsrBackend implements MsrAudioBackend {
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration?>.broadcast();
  final _playingCtrl = StreamController<bool>.broadcast();
  final _doneCtrl = StreamController<bool>.broadcast();

  final List<Uri> loadedUris = [];
  final Set<Uri> failUris = {};
  Duration fakeDuration = const Duration(minutes: 3, seconds: 20);
  Duration? lastSeek;
  double lastVolume = 1.0;
  int playCalls = 0;
  int pauseCalls = 0;
  int stopCalls = 0;

  void emitPosition(Duration d) => _posCtrl.add(d);
  void emitCompleted() => _doneCtrl.add(true);

  @override
  Future<Duration?> setSource(Uri uri) async {
    loadedUris.add(uri);
    if (failUris.contains(uri)) {
      throw StateError('failed source: $uri');
    }
    _durCtrl.add(fakeDuration);
    return fakeDuration;
  }

  @override
  Future<void> play() async {
    playCalls++;
    _playingCtrl.add(true);
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    _playingCtrl.add(false);
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    _playingCtrl.add(false);
  }

  @override
  Future<void> seek(Duration position) async {
    lastSeek = position;
    _posCtrl.add(position);
  }

  @override
  Future<void> setVolume(double volume) async {
    lastVolume = volume;
  }

  @override
  Stream<Duration> get positions => _posCtrl.stream;

  @override
  Stream<Duration?> get durations => _durCtrl.stream;

  @override
  Stream<bool> get playingStream => _playingCtrl.stream;

  @override
  Stream<bool> get completedStream => _doneCtrl.stream;

  @override
  void dispose() {
    _posCtrl.close();
    _durCtrl.close();
    _playingCtrl.close();
    _doneCtrl.close();
  }
}

http.Response _jsonResp(Object body, {int status = 200}) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: const {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  group('LrcDocument 歌词解析器', () {
    test('支持多时间戳展开、offset 偏移、同时间戳双语合并与二分定位', () {
      const raw = '''
[ti:Operation Pyrite]
[offset:500]
[00:01.00]First line
[00:01.00]第一行译文
[00:05.25][00:15.50]Repeated chorus
[00:10.000]Middle verse
''';
      final doc = LrcDocument.parse(raw);
      expect(doc.lines.length, 4);
      expect(doc.lines[0].timestamp, const Duration(milliseconds: 1500));
      expect(doc.lines[0].text, 'First line\n第一行译文');
      expect(doc.lines[1].timestamp, const Duration(milliseconds: 5750));
      expect(doc.lines[1].text, 'Repeated chorus');
      expect(doc.lines[2].timestamp, const Duration(milliseconds: 10500));
      expect(doc.lines[3].timestamp, const Duration(milliseconds: 16000));
      expect(doc.lines[3].text, 'Repeated chorus');

      expect(doc.activeIndexAt(const Duration(milliseconds: 1499)), -1);
      expect(doc.activeIndexAt(const Duration(milliseconds: 1500)), 0);
      expect(doc.activeIndexAt(const Duration(milliseconds: 9000)), 1);
      expect(doc.activeIndexAt(const Duration(milliseconds: 20000)), 3);
    });
  });

  group('MsrRepository 与 MsrAudioController', () {
    test('默认流式起播不落盘，签名过期自动重换链重试，且支持按需离线缓存与清空恢复', () async {
      final cache = MemoryCache();
      var songDetailCalls = 0;
      const expiredAudio = 'https://res01.hycdn.cn/old/1111/siren/audio/a.wav';
      const freshAudio = 'https://res01.hycdn.cn/new/2222/siren/audio/a.wav';
      const lyricUrl = 'https://web.hycdn.cn/siren/lyric/a.lrc';

      final client = MockClient((request) async {
        final url = request.url.toString();
        if (url == MsrRepository.albumsUri.toString()) {
          return _jsonResp({
            'code': 0,
            'data': [
              {
                'cid': '6647',
                'name': 'December Will Shine',
                'coverUrl': 'https://web.hycdn.cn/siren/pic/cover.png',
                'artistes': ['塞壬唱片-MSR'],
              },
            ],
          });
        }
        if (url == MsrRepository.songsUri.toString()) {
          return _jsonResp({
            'code': 0,
            'data': {
              'list': [
                {
                  'cid': '048752',
                  'name': 'December Will Shine',
                  'albumCid': '6647',
                  'artists': ['塞壬唱片-MSR'],
                },
              ],
            },
          });
        }
        if (url == MsrRepository.albumDetailUri('6647').toString()) {
          return _jsonResp({
            'code': 0,
            'data': {
              'cid': '6647',
              'name': 'December Will Shine',
              'intro': '十二月的冬夜。',
              'belong': 'arknights',
              'coverUrl': 'https://web.hycdn.cn/siren/pic/cover.png',
              'coverDeUrl': 'https://web.hycdn.cn/siren/pic/banner.png',
              'songs': [
                {
                  'cid': '048752',
                  'name': 'December Will Shine',
                  'artistes': ['塞壬唱片-MSR'],
                },
              ],
            },
          });
        }
        if (url == MsrRepository.songDetailUri('048752').toString()) {
          songDetailCalls++;
          return _jsonResp({
            'code': 0,
            'data': {
              'cid': '048752',
              'name': 'December Will Shine',
              'albumCid': '6647',
              'sourceUrl': songDetailCalls == 1 ? expiredAudio : freshAudio,
              'lyricUrl': lyricUrl,
              'mvUrl': null,
              'mvCoverUrl': null,
              'artists': ['塞壬唱片-MSR'],
            },
          });
        }
        if (url == lyricUrl) {
          return http.Response.bytes(
            utf8.encode('[00:02.00]Hello Rhodes Island\n[00:08.00]Shine on'),
            200,
          );
        }
        if (url == freshAudio) {
          return http.Response.bytes(Uint8List.fromList([1, 2, 3, 4, 5]), 200);
        }
        return http.Response('not found', 404);
      });

      final store = AssetStore(client: client, cache: cache);
      addTearDown(store.close);
      final repo = MsrRepository(store);
      final favorites = MediaFavoritesStore(store);
      final backend = _FakeMsrBackend()..failUris.add(Uri.parse(expiredAudio));
      final controller = MsrAudioController(
        repository: repo,
        initialBackend: backend,
      );
      addTearDown(controller.dispose);

      final catalog = await repo.loadCatalog();
      expect(catalog.albums.single.cid, '6647');
      expect(catalog.songs.single.cid, '048752');

      final track = MsrQueueTrack.fromSummary(
        catalog.songs.single,
        album: catalog.albums.single,
      );
      await controller.playTrack(track);
      await Future<void>.delayed(Duration.zero);

      // 首次过期链接失败后自动重换链并流式起播，且 _msr_audio 分区不落盘。
      expect(backend.loadedUris, [
        Uri.parse(expiredAudio),
        Uri.parse(freshAudio),
      ]);
      expect(controller.isPlaying, isTrue);
      expect(controller.isPlayingOfflineFile, isFalse);
      expect(await store.bucketSize(FileCache.msrAudioBucket), 0);
      expect(controller.lyrics.lines.length, 2);

      // 歌词随播放进度同步。
      backend.emitPosition(const Duration(seconds: 3));
      await Future<void>.delayed(Duration.zero);
      expect(controller.activeLyricIndex, 0);
      expect(controller.activeLyricText, 'Hello Rhodes Island');

      // 全应用音频互斥：外部音频起播自动暂停塞壬唱片。
      MediaAudioCoordinator.instance.notifyExternalAudioStarted();
      await Future<void>.delayed(Duration.zero);
      expect(controller.isPlaying, isFalse);
      expect(backend.pauseCalls, greaterThanOrEqualTo(1));

      // 用户主动离线缓存后，按稳定逻辑键落入 _msr_audio 分区；清空媒体缓存保留收藏记录。
      await favorites.toggleSong('048752');
      final cachedRecord = await repo.cacheSong(track);
      expect(cachedRecord.bytes, 5);
      expect(repo.isSongCached('048752'), isTrue);
      expect(
        cache.buckets[FileCache.msrAudioBucket]?.keys,
        contains(MsrRepository.offlineAudioKey('048752', '.wav')),
      );

      // 离线播放优先使用本地逻辑键 URI。
      backend.loadedUris.clear();
      await controller.playTrack(track);
      expect(controller.isPlayingOfflineFile, isTrue);
      expect(
        backend.loadedUris.single,
        MsrRepository.offlineAudioKey('048752', '.wav'),
      );

      // 全局清空媒体缓存会清理离线音频，同时保留衍生馆藏收藏。
      await store.clearCache();
      await repo.loadOfflineManifest(reload: true);
      expect(repo.isSongCached('048752'), isFalse);

      final reloadedFav = MediaFavoritesStore(store);
      await reloadedFav.load();
      expect(reloadedFav.isSongFavorited('048752'), isTrue);
    });
  });

  group('塞壬唱片页面与迷你播放条交互', () {
    testWidgets('专辑浏览、播放、迷你播放条与同步歌词点击跳转及摘录', (tester) async {
      final cache = MemoryCache();
      const audioUrl = 'https://res01.hycdn.cn/sig/1234/siren/audio/track.wav';
      const lyricUrl = 'https://web.hycdn.cn/siren/lyric/track.lrc';

      final client = MockClient((request) async {
        final url = request.url.toString();
        if (url == MsrRepository.albumsUri.toString()) {
          return _jsonResp({
            'code': 0,
            'data': [
              {
                'cid': '6647',
                'name': 'Operation Pyrite',
                'coverUrl': '',
                'artistes': ['塞壬唱片-MSR'],
              },
            ],
          });
        }
        if (url == MsrRepository.songsUri.toString()) {
          return _jsonResp({
            'code': 0,
            'data': {
              'list': [
                {
                  'cid': '1001',
                  'name': 'Burn Me to the Ground',
                  'albumCid': '6647',
                  'artists': ['塞壬唱片-MSR'],
                },
              ],
            },
          });
        }
        if (url == MsrRepository.albumDetailUri('6647').toString()) {
          return _jsonResp({
            'code': 0,
            'data': {
              'cid': '6647',
              'name': 'Operation Pyrite',
              'intro': '黄铁行动主题曲专辑。',
              'belong': 'arknights',
              'coverUrl': '',
              'coverDeUrl': '',
              'songs': [
                {
                  'cid': '1001',
                  'name': 'Burn Me to the Ground',
                  'artistes': ['塞壬唱片-MSR'],
                },
              ],
            },
          });
        }
        if (url == MsrRepository.songDetailUri('1001').toString()) {
          return _jsonResp({
            'code': 0,
            'data': {
              'cid': '1001',
              'name': 'Burn Me to the Ground',
              'albumCid': '6647',
              'sourceUrl': audioUrl,
              'lyricUrl': lyricUrl,
              'mvUrl': null,
              'mvCoverUrl': null,
              'artists': ['塞壬唱片-MSR'],
            },
          });
        }
        if (url == lyricUrl) {
          return http.Response.bytes(
            utf8.encode('[00:05.00]Burn me to the ground\n[00:12.00]Rise again'),
            200,
          );
        }
        return http.Response('not found', 404);
      });

      final store = AssetStore(client: client, cache: cache);
      addTearDown(store.close);
      final repo = MsrRepository(store);
      final favorites = MediaFavoritesStore(store);
      final collections = CollectionsStore(store);
      final backend = _FakeMsrBackend();
      final controller = MsrAudioController(
        repository: repo,
        initialBackend: backend,
        registerGlobalFocus: false,
      );
      addTearDown(controller.dispose);

      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Column(
                children: [
                  Expanded(
                    child: MsrMusicPage(
                      repository: repo,
                      audioController: controller,
                      store: store,
                      favorites: favorites,
                      collections: collections,
                    ),
                  ),
                  MsrMiniPlayer(
                    controller: controller,
                    store: store,
                    onOpenPlayer: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => MsrNowPlayingPage(
                          controller: controller,
                          repository: repo,
                          store: store,
                          favorites: favorites,
                          collections: collections,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 专辑卡片显示并可点入专辑详情播放全部。
      expect(find.byKey(const ValueKey('msr-album-card-6647')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('msr-album-card-6647')));
      await tester.pumpAndSettle();
      expect(find.text('黄铁行动主题曲专辑。'), findsOneWidget);

      await tester.tap(find.byKey(const Key('msr-album-play-all')));
      await tester.pumpAndSettle();

      // 迷你播放条出现并可点开完整播放页。
      expect(find.byKey(const Key('msr-mini-player')), findsOneWidget);
      await tester.tap(find.byKey(const Key('msr-mini-player')));
      await tester.pumpAndSettle();

      // 点击歌词直接 seek 跳转。
      expect(find.text('Burn me to the ground'), findsOneWidget);
      expect(find.text('Rise again'), findsOneWidget);
      await tester.tap(find.text('Rise again'));
      await tester.pump();
      expect(backend.lastSeek, const Duration(seconds: 12));
    });
  });
}

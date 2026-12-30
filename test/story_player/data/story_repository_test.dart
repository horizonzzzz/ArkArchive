import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/cache_control.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_player/data/story_repository.dart';

import '../../helpers/memory_cache.dart';

Uri _transientPrimaryUri(String path) =>
    Uri.parse('https://torappu.prts.wiki/gamedata/latest/story/$path.txt');

Uri _transientMirrorUri(String path) => Uri.parse(
  'https://cdn.jsdelivr.net/gh/yuanyan3060/ArknightsGameResource@main/'
  'gamedata/story/$path.txt',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final download in [false, true]) {
    test('旧映射缺少立绘时自动刷新（离线下载：$download）', () async {
      const entry = StoryEntry('新剧情', 'test/new-story');
      final tables = MediaCatalog.tableUris;
      final portrait = Uri.parse(
        'https://torappu.prts.wiki/assets/avg/characters/new.png',
      );
      final cache = MemoryCache();
      final requests = <Uri>[];
      var failRefresh = !download;
      final store = AssetStore(
        cache: cache,
        client: MockClient((request) async {
          final uri = request.url;
          requests.add(uri);
          if (uri.path.endsWith('new-story.txt')) {
            return http.Response(
              '[Character(name="new_char")]\n[name="A"]Hello',
              200,
            );
          }
          if (uri == tables[1]) {
            return http.Response(
              jsonEncode({
                'new_char': {
                  'array': [
                    {'image': 'new'},
                  ],
                  'size': {'x': 1, 'y': 1},
                  'pos': {'x': 0, 'y': 0},
                },
              }),
              200,
            );
          }
          if (uri == tables[2] && failRefresh) return http.Response('[]', 200);
          return http.Response('{}', 200);
        }),
      );
      addTearDown(store.close);
      for (final uri in tables) {
        await store.writeCache(uri, utf8.encode('{}'));
        await store.loadShared(uri);
      }
      await store.writeCache(StoryRepository.indexUri, utf8.encode('{}'));
      final repository = StoryRepository(store);
      if (download) {
        expect(await repository.cacheEntry(entry), isEmpty);
        expect(await repository.cachedStories(), contains(entry.path));
        expect(cache.storyData(entry.path), contains(portrait));
      } else {
        final document = await repository.loadEntry(entry);
        store.playbackScope = entry.path;
        expect((await repository.prepare(document)).warnings, hasLength(1));
        expect(requests, isNot(contains(tables[1])));
        store.playbackScope = null;

        expect((await repository.prepare(document)).warnings, hasLength(1));
        expect(utf8.decode((await store.readCache(tables[1]))!), '{}');
        expect(utf8.decode((await store.loadShared(tables[1]))), '{}');
        failRefresh = false;
        requests.clear();
        expect((await repository.prepare(document)).warnings, isEmpty);
        expect(requests, contains(portrait));
        requests.clear();
        expect((await repository.prepare(document)).warnings, isEmpty);
        expect(requests, isEmpty);
      }
      expect(
        utf8.decode((await store.readCache(tables[1]))!),
        contains('new_char'),
      );
    });
  }
  test('完整剧情缓存可在新实例断网后读取，失败不登记', () async {
    final cache = MemoryCache();
    final entry = StoryEntry('测试', 'test/story');
    var fail = false;
    final store = AssetStore(
      cache: cache,
      client: MockClient((request) async {
        if (fail && request.url.path.endsWith('story.txt')) {
          return http.Response('missing', 404);
        }
        if (request.url.path.endsWith('story.txt')) {
          return http.Response.bytes(utf8.encode('[name="甲"]对白'), 200);
        }
        return http.Response('{}', 200);
      }),
    );
    addTearDown(store.close);
    final repository = StoryRepository(store);
    expect(await repository.cacheEntry(entry), isEmpty);
    expect(await repository.cachedStories(), contains(entry.path));
    final offline = AssetStore(
      cache: cache,
      client: MockClient((_) async => throw http.ClientException('离线')),
    );
    addTearDown(offline.close);
    final offlineRepository = StoryRepository(offline);
    // 回看已缓存剧情：launcher 打开时会设置播放 scope，新下载素材归入该剧情目录。
    offline.playbackScope = entry.path;
    expect(
      (await offlineRepository.loadIndex()).every(
        (group) => group.entryType == 'GAMEPLAY',
      ),
      isTrue,
    );
    final document = await offlineRepository.loadEntry(entry);
    expect(document.script.commands.single.text, '对白');
    expect((await offlineRepository.prepare(document)).warnings, isEmpty);
    fail = true;
    final missing = StoryEntry('缺失', 'test/missing/story');
    await expectLater(
      repository.cacheEntry(missing),
      throwsA(isA<http.ClientException>()),
    );
    expect(await repository.cachedStories(), isNot(contains(missing.path)));
  });
  test('PRTS 剧情页可缓存并离线读取', () async {
    final cache = MemoryCache();
    const entry = StoryEntry('序章', 'https://prts.wiki/w/RO-BEG/NBT');
    final store = AssetStore(
      cache: cache,
      client: MockClient(
        (request) async => request.url.host == 'prts.wiki'
            ? http.Response(
                jsonEncode({
                  'parse': {
                    'text': {'*': '<pre id="datas_txt">[name="甲"]对白</pre>'},
                  },
                }),
                200,
                headers: {'content-type': 'text/html; charset=utf-8'},
              )
            : http.Response('{}', 200),
      ),
    );
    addTearDown(store.close);
    final repository = StoryRepository(store);
    expect(await repository.cacheEntry(entry), isEmpty);
    expect(await repository.cachedStories(), contains(entry.path));
    final offline = AssetStore(
      cache: cache,
      client: MockClient((_) async => throw http.ClientException('离线')),
    );
    addTearDown(offline.close);
    // 回看已缓存剧情：模拟 launcher 设置播放 scope，脚本从该剧情目录读取。
    offline.playbackScope = entry.path;
    final document = await StoryRepository(offline).loadEntry(entry);
    expect(document.title, '序章');
    expect(document.script.commands.single.text, '对白');
  });
  test('主源 404 的剧情脚本按序回退到解包仓库镜像加载', () async {
    final requests = <Uri>[];
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((request) async {
        requests.add(request.url);
        if (request.url.host == 'torappu.prts.wiki') {
          return http.Response('missing', 404);
        }
        expect(request.url.host, 'cdn.jsdelivr.net');
        return http.Response.bytes(utf8.encode('[name="甲"]对白'), 200);
      }),
    );
    addTearDown(store.close);
    final repository = StoryRepository(store);
    final document = await repository.loadEntry(
      const StoryEntry('向左向右', 'activities/act13mini/level_act13mini_st01'),
    );
    expect(document.script.commands.single.text, '对白');
    expect(requests, [
      Uri.parse(
        'https://torappu.prts.wiki/gamedata/latest/story/'
        'activities/act13mini/level_act13mini_st01.txt',
      ),
      Uri.parse(
        'https://cdn.jsdelivr.net/gh/yuanyan3060/ArknightsGameResource@main/'
        'gamedata/story/activities/act13mini/level_act13mini_st01.txt',
      ),
    ]);
  });
  test('所有源都缺脚本时保持主源报错并请求全部候选', () async {
    final requests = <Uri>[];
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((request) async {
        requests.add(request.url);
        return http.Response('missing', 404);
      }),
    );
    addTearDown(store.close);
    final repository = StoryRepository(store);
    await expectLater(
      repository.loadEntry(const StoryEntry('缺失', 'test/missing')),
      throwsA(
        isA<http.ClientException>().having(
          (error) => error.uri,
          'uri',
          Uri.parse(
            'https://torappu.prts.wiki/gamedata/latest/story/test/missing.txt',
          ),
        ),
      ),
    );
    expect(requests, hasLength(3));
    expect(requests.first.host, 'torappu.prts.wiki');
    expect(requests.last.host, 'raw.githubusercontent.com');
  });
  test('主源 404 的剧情缓存镜像脚本并支持离线回看', () async {
    final cache = MemoryCache();
    const entry = StoryEntry('测试', 'test/mirror');
    final online = AssetStore(
      cache: cache,
      client: MockClient((request) async {
        if (request.url.host == 'torappu.prts.wiki') {
          return request.url.path.endsWith('.txt')
              ? http.Response('missing', 404)
              : http.Response('{}', 200);
        }
        return http.Response.bytes(utf8.encode('[name="甲"]对白'), 200);
      }),
    );
    addTearDown(online.close);
    final repository = StoryRepository(online);
    expect(await repository.cacheEntry(entry), isEmpty);
    expect(await repository.cachedStories(), contains(entry.path));
    expect(
      cache.stories[entry.path]!.keys.where((uri) => uri.path.endsWith('.txt')),
      [
        Uri.parse(
          'https://cdn.jsdelivr.net/gh/yuanyan3060/ArknightsGameResource@main/'
          'gamedata/story/test/mirror.txt',
        ),
      ],
    );
    final offline = AssetStore(
      cache: cache,
      client: MockClient((_) async => throw http.ClientException('离线')),
    );
    addTearDown(offline.close);
    offline.playbackScope = entry.path;
    final document = await StoryRepository(offline).loadEntry(entry);
    expect(document.script.commands.single.text, '对白');
  });
  test('剧情下载不复用在线共享缓存或其他剧情的内存', () async {
    final cache = MemoryCache();
    final uri = Uri.parse('https://example.test/asset.png');
    var requests = 0;
    final store = AssetStore(
      cache: cache,
      client: MockClient((_) async => http.Response.bytes([++requests], 200)),
    );
    addTearDown(store.close);

    expect(await store.load(uri), [1]);
    for (final story in ['first', 'second']) {
      await store.runCacheDownload(() async {
        expect(await store.preload({uri}), isEmpty);
      }, story: story);
    }
    expect(requests, 3);
    expect(cache.data[uri], [1]);
    expect(cache.storyData('first')[uri], [2]);
    expect(cache.storyData('second')[uri], [3]);

    store.releaseMemory();
    await store.runCacheDownload(() async {
      expect(await store.preload({uri}), isEmpty);
    }, story: 'first');
    expect(requests, 3);
  });

  test('删除失败会报告错误，索引外目录可以重试删除', () async {
    final cache = FailingDeleteCache();
    final store = AssetStore(cache: cache);
    addTearDown(store.close);
    final repository = StoryRepository(store);
    const entry = StoryEntry('剧情', 'test/delete');
    final index = Uri.parse('https://local.invalid/offline-stories-v1');
    final asset = Uri.parse('https://example.test/asset.png');
    await cache.write(
      index,
      Uint8List.fromList(utf8.encode(jsonEncode([entry.path]))),
    );
    await cache.write(asset, Uint8List.fromList([1]), story: entry.path);

    await expectLater(repository.deleteCachedStory(entry), throwsStateError);
    expect(await repository.cachedStories(), isEmpty);
    expect(cache.storyData(entry.path), contains(asset));
    cache.failDeletion = false;
    await repository.deleteCachedStory(entry);
    expect(cache.stories.containsKey(entry.path), isFalse);
  });

  test('删除单幕整目录回收，其他剧情缓存各留各份不受影响', () async {
    final cache = MemoryCache();
    final store = AssetStore(
      cache: cache,
      client: MockClient((request) async {
        if (request.url.path.endsWith('.txt')) {
          final unique = request.url.path.contains('first')
              ? 'first'
              : 'second';
          return http.Response.bytes(
            utf8.encode(
              '[name="甲"]对白\n[background(image="shared")]\n[background(image="$unique")]',
            ),
            200,
          );
        }
        if (request.url.path.endsWith('.png')) {
          return http.Response.bytes([1, 2], 200);
        }
        return http.Response('{}', 200);
      }),
    );
    addTearDown(store.close);
    final repo = StoryRepository(store);
    const first = StoryEntry('第一幕', 'test/first');
    const second = StoryEntry('第二幕', 'test/second');
    const onlineEntry = StoryEntry('在线观看', 'test/online');
    final shared = Uri.parse(
      'https://torappu.prts.wiki/assets/avg/background/shared.png',
    );
    final firstOnly = Uri.parse(
      'https://torappu.prts.wiki/assets/avg/background/first.png',
    );
    final secondOnly = Uri.parse(
      'https://torappu.prts.wiki/assets/avg/background/second.png',
    );
    final online = await repo.prepare(await repo.loadEntry(onlineEntry));
    expect(online.warnings, isEmpty);
    expect(cache.data.keys, contains(shared));
    expect(cache.storyData(onlineEntry.path), isEmpty);
    expect(await repo.cachedStories(), isEmpty);

    for (final errors in await Future.wait([
      repo.cacheEntry(first),
      repo.cacheEntry(second),
    ])) {
      expect(errors, isEmpty);
    }

    // 共用素材不再共用：两个剧情目录各自保存一份。
    expect(cache.storyData(first.path).keys, containsAll([shared, firstOnly]));
    expect(
      cache.storyData(second.path).keys,
      containsAll([shared, secondOnly]),
    );
    await repo.deleteCachedStory(first);
    expect(cache.stories.containsKey(first.path), isFalse);
    expect(cache.storyData(second.path)[shared], isNotNull);
    expect(cache.storyData(second.path)[secondOnly], isNotNull);
    expect(await repo.cachedStories(), {second.path});
  });

  test('删除缓存剧情不影响正在下载的另一剧情', () async {
    final cache = MemoryCache();
    final started = Completer<void>();
    final release = Completer<void>();
    final store = AssetStore(
      cache: cache,
      client: MockClient((request) async {
        if (request.url.path.endsWith('second.png')) {
          started.complete();
          await release.future;
        }
        if (request.url.path.endsWith('.txt')) {
          final unique = request.url.path.contains('first')
              ? 'first'
              : 'second';
          return http.Response.bytes(
            utf8.encode(
              '[name="甲"]对白\n[background(image="shared")]\n[background(image="$unique")]',
            ),
            200,
          );
        }
        return request.url.path.endsWith('.png')
            ? http.Response.bytes([1], 200)
            : http.Response('{}', 200);
      }),
    );
    addTearDown(store.close);
    final repository = StoryRepository(store);
    const first = StoryEntry('第一幕', 'test/first');
    const second = StoryEntry('第二幕', 'test/second');
    // 与真实链路一致：缓存任务都带控制句柄，完成后释放下载内存，
    // 第二个剧情才会把共用素材下载进自己的独立目录。
    expect(
      await repository.cacheEntry(first, control: CacheControl()),
      isEmpty,
    );
    final operation = repository.cacheEntry(second, control: CacheControl());
    await started.future;
    // 各剧情目录独立，删除不再需要等待或保护其他任务。
    await repository.deleteCachedStory(first);
    expect(await repository.cachedStories(), isEmpty);
    release.complete();
    expect(await operation, isEmpty);
    expect(await repository.cachedStories(), {second.path});
    final shared = Uri.parse(
      'https://torappu.prts.wiki/assets/avg/background/shared.png',
    );
    expect(cache.storyData(second.path)[shared], isNotNull);
    store.playbackScope = second.path;
    final prepared = await repository.prepare(
      await repository.loadEntry(second),
    );
    expect(prepared.warnings, isEmpty);
  });

  test('取消缓存后不会提交离线记录', () async {
    final cache = MemoryCache();
    final control = CacheControl();
    final store = AssetStore(
      cache: cache,
      client: MockClient(
        (request) async => http.Response.bytes(
          utf8.encode(
            request.url.path.endsWith('.txt') ? '[name="甲"]对白' : '{}',
          ),
          200,
        ),
      ),
    );
    addTearDown(store.close);
    final repository = StoryRepository(store);
    const entry = StoryEntry('取消', 'test/cancel');
    await expectLater(
      repository.cacheEntry(
        entry,
        control: control,
        onProgress: (done, total) {
          if (done == total) control.cancel();
        },
      ),
      throwsA(isA<CacheCancelled>()),
    );
    expect(await repository.cachedStories(), isEmpty);
    expect(cache.stories.containsKey(entry.path), isFalse);
  });

  test('删除索引外条目不触碰任何缓存，删除后可重新缓存', () async {
    final cache = MemoryCache();
    final store = AssetStore(
      cache: cache,
      client: MockClient((request) async {
        if (request.url.path.endsWith('.txt')) {
          return http.Response.bytes(
            utf8.encode('[name="甲"]对白\n[background(image="shared")]'),
            200,
          );
        }
        if (request.url.path.endsWith('.png')) {
          return http.Response.bytes([1, 2], 200);
        }
        return http.Response('{}', 200);
      }),
    );
    addTearDown(store.close);
    final repository = StoryRepository(store);
    const entry = StoryEntry('新剧情', 'test/new');
    expect(await repository.cacheEntry(entry), isEmpty);
    final index = Uri.parse('https://local.invalid/offline-stories-v1');
    cache.data[index] = Uint8List.fromList(
      utf8.encode(jsonEncode([entry.path, 'test/old'])),
    );
    const orphan = StoryEntry('索引外', 'test/orphan');
    await repository.deleteCachedStory(orphan);
    expect(await repository.cachedStories(), {entry.path, 'test/old'});
    final shared = Uri.parse(
      'https://torappu.prts.wiki/assets/avg/background/shared.png',
    );
    expect(cache.storyData(entry.path)[shared], isNotNull);
    await repository.deleteCachedStory(entry);
    expect(await repository.cachedStories(), {'test/old'});
    expect(cache.stories.containsKey(entry.path), isFalse);
  });
  test('玩法目录在线更新并在断网时使用上次成功结果', () async {
    final cache = MemoryCache();
    var version = '旧结局';
    var offline = false;
    final store = AssetStore(
      cache: cache,
      client: MockClient((request) async {
        if (request.url == StoryRepository.gameplayIndexUri) {
          if (offline) throw http.ClientException('离线');
          return http.Response(
            jsonEncode({
              'parse': {
                'text': {
                  '*':
                      '<table><tr><th>活动剧情一览</th></tr><tr><th rowspan="1">集成战略</th><th>新主题</th><td><a href="/w/NEW/NBT">$version</a></td></tr></table>',
                },
              },
            }),
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          );
        }
        return http.Response('{}', 200);
      }),
    );
    addTearDown(store.close);
    final repository = StoryRepository(store);
    expect((await repository.loadIndex()).single.entries.single.title, '旧结局');
    version = '新结局';
    expect((await repository.loadIndex()).single.entries.single.title, '新结局');
    offline = true;
    expect((await repository.loadIndex()).single.entries.single.title, '新结局');
    await repository.clearCache();
    expect((await repository.loadIndex()).single.entries.single.title, '新结局');
  });
  test(
    'PRTS HTML 从 datas_txt 提取脚本；索引使用实际 storyTxt 且不按 storyCanShow 过滤',
    () async {
      final store = AssetStore(
        cache: MemoryCache(),
        client: MockClient((r) async {
          if (r.url == StoryRepository.gameplayIndexUri) {
            return http.Response(
              jsonEncode({
                'parse': {
                  'text': {
                    '*': '''<table><tr><th>活动剧情一览</th></tr>
              <tr><th rowspan="2">特殊</th><th>剧情</th><td><a href="/w/Test/END">多维合作</a></td></tr>
              <tr><th>危机合约</th><td><a href="/w/CC/NBT">危机合约</a></td></tr>
              <tr><th rowspan="2">集成战略</th><th>刻俄柏的灰蕈迷境</th><td><a href="/w/RO-BEG/NBT">序章</a></td></tr>
              <tr><th>新增主题</th><td><a href="/w/NEW/NBT">新结局</a></td></tr>
              <tr><th rowspan="1">生息演算</th><th>不包含</th><td><a href="/w/OTHER">其他</a></td></tr>
            </table>''',
                  },
                },
              }),
              200,
              headers: {'content-type': 'text/html; charset=utf-8'},
            );
          }
          if (r.url.path == '/api.php') {
            return http.Response(
              jsonEncode({
                'parse': {
                  'text': {'*': '<pre id="datas_txt">[name="甲"]对白</pre>'},
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (r.url.host == 'prts.wiki') {
            return http.Response(
              '<h1 id="firstHeading">测试剧情</h1><pre id="datas_txt">[name="甲"]对白</pre>',
              200,
              headers: {'content-type': 'text/html; charset=utf-8'},
            );
          }
          return http.Response(
            jsonEncode({
              'chapter': {
                'id': 'chapter-id',
                'name': '测试章节',
                'entryType': 'MAINLINE',
                'infoUnlockDatas': [
                  {
                    'storyCode': 'TEST',
                    'storyName': '测试',
                    'avgTag': '行动前',
                    'storyTxt': 'obt/test/story',
                    'storyCanShow': 1,
                  },
                  {
                    'storyCode': 'HIDDEN',
                    'storyName': '隐藏',
                    'storyTxt': 'obt/test/hidden',
                    'storyCanShow': 0,
                  },
                ],
              },
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      addTearDown(store.close);
      final repository = StoryRepository(store);
      final story = await repository.load(
        Uri.parse('https://prts.wiki/w/Test/END'),
      );
      expect(story.title, '测试剧情');
      expect(story.script.commands.single.text, '对白');
      final groups = await repository.loadIndex();
      expect(groups.first.name, '测试章节');
      expect(groups.first.id, 'chapter-id');
      // storyCanShow=0 的主线与干员密录同样进目录，否则整类剧情会被滤掉。
      expect(groups.first.entries.map((e) => e.path), [
        'obt/test/story',
        'obt/test/hidden',
      ]);
      expect(groups.first.entries.first.title, 'TEST 测试 行动前');
      expect(groups.first.entryType, 'MAINLINE');
      expect(groups.first.entries.first.code, 'TEST');
      expect(groups.first.entries.first.name, '测试');
      expect(groups.first.entries.first.tag, '行动前');
      final gameplay = groups
          .where((group) => group.entryType == 'GAMEPLAY')
          .toList();
      expect(gameplay.map((group) => group.name), [
        '特殊',
        '危机合约',
        '刻俄柏的灰蕈迷境',
        '新增主题',
      ]);
      final ro0 = gameplay.singleWhere((group) => group.id == 'rogue_0');
      expect(ro0.entries.single.path, 'https://prts.wiki/w/RO-BEG/NBT');
      expect(
        (await repository.loadEntry(ro0.entries.single))
            .script
            .commands
            .single
            .text,
        '对白',
      );
      expect(const StoryGroup('旧调用', []).entryType, 'NONE');
      expect(const StoryEntry('旧标题', 'old/path').name, isEmpty);
    },
  );

  test('玩法条目页面名先解码再请求 API，避免双重编码', () async {
    String? requestedPage;
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((r) async {
        if (r.url.path == '/api.php') {
          requestedPage = r.url.queryParameters['page'];
          if (requestedPage == '危机合约/剧情' || requestedPage == 'RO-BEG/NBT') {
            return http.Response(
              jsonEncode({
                'parse': {
                  'title': requestedPage,
                  'text': {'*': '<pre id="datas_txt">[name="甲"]对白</pre>'},
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          // MediaWiki 对非法标题（如双重编码产生的字面量“%E5%8D%B1…”）
          // 的真实响应是 HTTP 200 + error JSON，而不是非 2xx 状态码。
          return http.Response(
            jsonEncode({
              'error': {'code': 'invalidtitle', 'info': 'Bad title'},
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        fail('不应请求其他地址：${r.url}');
      }),
    );
    addTearDown(store.close);
    final repository = StoryRepository(store);
    // entry.path 是 _parseGameplayIndex 从 href 解析出的百分号编码形式。
    final document = await repository.loadEntry(
      StoryEntry(
        '危机合约',
        'https://prts.wiki/w/%E5%8D%B1%E6%9C%BA%E5%90%88%E7%BA%A6/%E5%89%A7%E6%83%85',
        name: '危机合约',
      ),
    );
    expect(requestedPage, '危机合约/剧情');
    expect(document.title, '危机合约');
    expect(document.script.commands.single.text, '对白');
    // ASCII 页面名解码后保持原样，既有缓存地址不变。
    requestedPage = null;
    await repository.loadEntry(
      const StoryEntry('序章', 'https://prts.wiki/w/RO-BEG/NBT', name: '序章'),
    );
    expect(requestedPage, 'RO-BEG/NBT');
  });

  test('旧离线索引从本地目录恢复元数据并保留未匹配路径', () async {
    final cache = MemoryCache();
    final store = AssetStore(cache: cache);
    addTearDown(store.close);
    final repo = StoryRepository(store);
    final index = Uri.parse('https://local.invalid/offline-stories-v1');
    await store.writeCache(
      index,
      Uint8List.fromList(
        utf8.encode(jsonEncode(['test/known', 'test/unknown'])),
      ),
    );
    await store.writeCache(
      StoryRepository.indexUri,
      Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'chapter': {
              'id': 'chapter',
              'name': '测试章节',
              'entryType': 'MAINLINE',
              'infoUnlockDatas': [
                {
                  'storyTxt': 'test/known',
                  'storyCode': 'A-1',
                  'storyName': '标题',
                },
              ],
            },
          }),
        ),
      ),
    );
    final groups = await repo.loadLocalIndex();
    await repo.restoreCachedMetadata(groups);
    final records = await repo.cachedStoryDetails();
    expect(records.first.entry.title, 'A-1 标题');
    expect(records.first.groupName, '测试章节');
    expect(records.last.entry.title, 'test/unknown');
    expect(await repo.cachedStories(), {'test/known', 'test/unknown'});
  });

  test('离线播放优先读取缓存的镜像脚本，不请求主源', () async {
    final cache = MemoryCache();
    var requests = 0;
    final store = AssetStore(
      cache: cache,
      client: MockClient((request) async {
        requests++;
        throw http.ClientException('离线');
      }),
    );
    addTearDown(store.close);
    const entry = StoryEntry('镜像剧情', 'test/mirror');
    final mirror = Uri.parse(
      'https://cdn.jsdelivr.net/gh/yuanyan3060/ArknightsGameResource@main/gamedata/story/test/mirror.txt',
    );
    await cache.write(
      mirror,
      Uint8List.fromList(utf8.encode('测试台词')),
      story: entry.path,
    );
    store.playbackScope = entry.path;
    final document = await StoryRepository(store).loadEntry(entry);
    expect(document.title, entry.title);
    expect(requests, 0);
  });
  group('loadRawScriptTransient', () {
    test('命中缓存不联网且保留/不污染播放作用域', () async {
      final cache = MemoryCache();
      const entry = StoryEntry('缓存剧情', 'test/transient/mirror');
      final mirror = _transientMirrorUri(entry.path);
      await cache.write(
        mirror,
        Uint8List.fromList(utf8.encode('[name="甲"]镜像缓存台词')),
        story: entry.path,
      );
      var requests = 0;
      final store = AssetStore(
        cache: cache,
        client: MockClient((request) async {
          requests++;
          return http.Response('missing', 404);
        }),
      );
      addTearDown(store.close);
      store.playbackScope = 'other/playing';
      final loaded = await StoryRepository(store).loadRawScriptTransient(entry);
      expect(loaded.source, RawScriptSource.storyCache);
      expect(loaded.uri, mirror);
      expect(loaded.document.script.commands.single.text, '镜像缓存台词');
      expect(requests, 0);
      expect(store.playbackScope, 'other/playing');

      final sharedCache = MemoryCache();
      const sharedEntry = StoryEntry('共享缓存', 'test/transient/shared');
      final primary = _transientPrimaryUri(sharedEntry.path);
      await sharedCache.write(
        primary,
        Uint8List.fromList(utf8.encode('[name="甲"]共享缓存台词')),
      );
      var sharedRequests = 0;
      final sharedStore = AssetStore(
        cache: sharedCache,
        client: MockClient((request) async {
          sharedRequests++;
          return http.Response('missing', 404);
        }),
      );
      addTearDown(sharedStore.close);
      final sharedLoaded = await StoryRepository(sharedStore)
          .loadRawScriptTransient(sharedEntry);
      expect(sharedLoaded.source, RawScriptSource.sharedCache);
      expect(sharedLoaded.uri, primary);
      expect(sharedLoaded.document.script.commands.single.text, '共享缓存台词');
      expect(sharedRequests, 0);
      expect(sharedStore.playbackScope, isNull);
    });

    test('缓存未命中下载，主源 404 回退镜像，且不污染任何缓存', () async {
      final cache = MemoryCache();
      const entry = StoryEntry('在线脚本', 'test/transient/download');
      final primary = _transientPrimaryUri(entry.path);
      final requests = <Uri>[];
      final store = AssetStore(
        cache: cache,
        client: MockClient((request) async {
          requests.add(request.url);
          return http.Response.bytes(utf8.encode('[name="甲"]在线台词'), 200);
        }),
      );
      addTearDown(store.close);
      final loaded = await StoryRepository(store).loadRawScriptTransient(entry);
      expect(loaded.source, RawScriptSource.downloaded);
      expect(loaded.uri, primary);
      expect(loaded.document.script.commands.single.text, '在线台词');
      expect(requests, [primary]);
      expect(await store.readCache(primary), isNull);
      expect(await store.readStoryCache(primary, entry.path), isNull);
      expect(store.peek(primary), isNull);
      expect(store.playbackScope, isNull);

      final fallbackCache = MemoryCache();
      const fallbackEntry = StoryEntry('镜像回退', 'test/transient/fallback');
      final fallbackPrimary = _transientPrimaryUri(fallbackEntry.path);
      final mirror = _transientMirrorUri(fallbackEntry.path);
      final fallbackRequests = <Uri>[];
      final fallbackStore = AssetStore(
        cache: fallbackCache,
        client: MockClient((request) async {
          fallbackRequests.add(request.url);
          if (request.url.host == 'torappu.prts.wiki') {
            return http.Response('missing', 404);
          }
          expect(request.url, mirror);
          return http.Response.bytes(utf8.encode('[name="甲"]镜像台词'), 200);
        }),
      );
      addTearDown(fallbackStore.close);
      final fallbackLoaded = await StoryRepository(fallbackStore)
          .loadRawScriptTransient(fallbackEntry);
      expect(fallbackLoaded.source, RawScriptSource.downloaded);
      expect(fallbackLoaded.uri, mirror);
      expect(fallbackLoaded.document.script.commands.single.text, '镜像台词');
      expect(fallbackRequests, [fallbackPrimary, mirror]);
      expect(await fallbackStore.readCache(mirror), isNull);
      expect(
        await fallbackStore.readStoryCache(mirror, fallbackEntry.path),
        isNull,
      );
      expect(fallbackStore.peek(mirror), isNull);
    });

    test('取消与总超时立即中止请求且不继续尝试镜像', () async {
      final cancelClient = AbortAwareClient();
      final cancelStore = AssetStore(
        cache: MemoryCache(),
        client: cancelClient,
      );
      addTearDown(cancelStore.close);
      final control = CacheControl();
      const entry = StoryEntry('取消瞬态', 'test/transient/cancel');
      final future = StoryRepository(cancelStore).loadRawScriptTransient(
        entry,
        control: control,
        timeout: const Duration(seconds: 5),
      );
      await cancelClient.started.future;
      final expectation = expectLater(future, throwsA(isA<CacheCancelled>()));
      control.cancel();
      await expectation;
      expect(cancelClient.aborted, isTrue);
      expect(cancelClient.requests, 1);

      final timeoutClient = AbortAwareClient();
      final timeoutStore = AssetStore(
        cache: MemoryCache(),
        client: timeoutClient,
      );
      addTearDown(timeoutStore.close);
      const timeoutEntry = StoryEntry('超时瞬态', 'test/transient/timeout');
      final timeoutPrimary = _transientPrimaryUri(timeoutEntry.path);
      final stopwatch = Stopwatch()..start();
      await expectLater(
        StoryRepository(timeoutStore).loadRawScriptTransient(
          timeoutEntry,
          timeout: const Duration(milliseconds: 100),
        ),
        throwsA(
          isA<TimeoutException>().having(
            (error) => error.message,
            'message',
            '加载超时：$timeoutPrimary',
          ),
        ),
      );
      expect(timeoutClient.aborted, isTrue);
      expect(timeoutClient.requests, 1);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));
    });
  });
}

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/data/playback_progress.dart';
import 'package:arknights_story_player/story_player/runtime/playback_checkpoint.dart';
import 'package:arknights_story_player/story_player/script.dart';

import '../../helpers/memory_cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('多篇剧情分别保存，完成一篇不影响其他断点，清理资源后均可恢复', () async {
    final cache = MemoryCache();
    final store = AssetStore(cache: cache);
    final restored = AssetStore(cache: cache);
    addTearDown(store.close);
    addTearDown(restored.close);
    final script = StoryScript.parse('第一句\n第二句');
    PlaybackProgress progress(String path, int cursor) => PlaybackProgress(
      path: path,
      scriptHash: PlaybackProgress.fingerprint(script),
      checkpoint: PlaybackCheckpoint(cursor: cursor, trace: [0]),
    );
    await store.setPlaybackProgress(progress('main/0-1', 1));
    await store.setPlaybackProgress(progress('activity/1-1', 2));
    expect(store.playbackProgresses, hasLength(2));
    await store.removePlaybackProgress('main/0-1');
    expect(store.getPlaybackProgress('main/0-1'), isNull);
    expect(store.getPlaybackProgress('activity/1-1')!.checkpoint.cursor, 2);
    await store.clearCache();
    await restored.loadSettings();
    expect(restored.playbackProgresses, hasLength(1));
    expect(restored.getPlaybackProgress('activity/1-1')!.checkpoint.cursor, 2);
  });

  test('看完记录按路径保存，清除缓存后保留，写入失败不更新内存', () async {
    final cache = MemoryCache();
    final store = AssetStore(cache: cache);
    final restored = AssetStore(cache: cache);
    final failing = AssetStore(cache: FailingCache());
    addTearDown(store.close);
    addTearDown(restored.close);
    addTearDown(failing.close);
    await Future.wait([
      store.markStoryCompleted('main/0-1'),
      store.markStoryCompleted('activity/1-1'),
    ]);
    await store.deleteStoryAssets('main/0-1');
    await store.clearCache();
    await restored.loadSettings();
    expect(restored.completedStories, {'main/0-1', 'activity/1-1'});
    await expectLater(failing.markStoryCompleted('main/0-1'), throwsStateError);
    expect(failing.completedStories, isEmpty);
  });
  test('迁移旧版单篇断点格式且保留原进度', () async {
    final cache = MemoryCache();
    final script = StoryScript.parse('正文');
    final old = PlaybackProgress(
      path: 'main/0-1',
      scriptHash: PlaybackProgress.fingerprint(script),
      checkpoint: PlaybackCheckpoint(cursor: 1, trace: [0]),
    );
    await cache.write(
      Uri.parse('https://local.invalid/story-playback-progress-v1'),
      Uint8List.fromList(utf8.encode(jsonEncode(old.toJson()))),
    );
    final store = AssetStore(cache: cache);
    addTearDown(store.close);
    await store.loadSettings();
    expect(store.getPlaybackProgress('main/0-1')!.toJson(), old.toJson());
    await store.setPlaybackProgress(
      PlaybackProgress(
        path: 'activity/1-1',
        scriptHash: old.scriptHash,
        checkpoint: PlaybackCheckpoint(cursor: 1, trace: [0]),
      ),
    );
    await store.loadSettings();
    expect(store.playbackProgresses, hasLength(2));
  });

  test('损坏记录不影响加载，保存失败不宣称已保存', () async {
    final cache = MemoryCache();
    await cache.write(
      Uri.parse('https://local.invalid/story-playback-progress-v1'),
      Uint8List.fromList(utf8.encode('{invalid')),
    );
    final store = AssetStore(cache: cache);
    final failing = AssetStore(cache: FailingCache());
    addTearDown(store.close);
    addTearDown(failing.close);
    await store.loadSettings();
    expect(store.playbackProgresses, isEmpty);
    final script = StoryScript.parse('正文');
    await expectLater(
      failing.setPlaybackProgress(
        PlaybackProgress(
          path: 'main/0-1',
          scriptHash: PlaybackProgress.fingerprint(script),
          checkpoint: PlaybackCheckpoint(cursor: 1, trace: [0]),
        ),
      ),
      throwsStateError,
    );
    expect(failing.playbackProgresses, isEmpty);
  });

  test('旧设置和无效主题字段回退暗色', () {
    expect(PlaybackSettings.fromJson({'master': .3}).lightTheme, isFalse);
    expect(
      PlaybackSettings.fromJson({'lightTheme': 'light'}).lightTheme,
      isFalse,
    );
    expect(PlaybackSettings.fromJson({'lightTheme': true}).lightTheme, isTrue);
  });
  test('播放设置保存、清理缓存后保留并恢复', () async {
    final cache = MemoryCache();
    final store = AssetStore(cache: cache);
    final restored = AssetStore(cache: cache);
    addTearDown(store.close);
    addTearDown(restored.close);
    const expected = PlaybackSettings(
      master: .3,
      bgm: .4,
      sfx: .5,
      autoDelay: 3,
      typingMs: 60,
      lightTheme: true,
    );
    await store.setPlaybackSettings(expected);
    await store.clearCache();
    await restored.loadSettings();
    expect(restored.playbackSettings.toJson(), expected.toJson());
  });

  test('作品素材上限在清理缓存并重启后保留，旧偏好和异常值回退到 1 GiB', () async {
    final cache = MemoryCache();
    final store = AssetStore(cache: cache);
    addTearDown(store.close);
    await store.setPlaybackSettings(
      store.playbackSettings.copyWith(editorAssetLimitMiB: 768),
    );
    await store.clearCache();
    final restored = AssetStore(cache: cache);
    addTearDown(restored.close);
    await restored.loadSettings();
    expect(restored.playbackSettings.editorAssetLimitMiB, 768);
    for (final raw in [null, 0, -1, 4097, '1024', 1.5]) {
      final settings = PlaybackSettings.fromJson({'editorAssetLimitMiB': ?raw});
      expect(settings.editorAssetLimitMiB, 1024);
    }
  });

  test('节点诊断绕过缓存并检查响应状态', () async {
    var calls = 0;
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((request) async {
        calls++;
        return http.Response('', request.url.path == '/ok' ? 200 : 503);
      }),
    );
    addTearDown(store.close);
    expect(await store.probe(Uri.parse('https://example.test/ok')), isTrue);
    expect(await store.probe(Uri.parse('https://example.test/fail')), isFalse);
    expect(calls, 2);
  });

  test('预加载合并重复请求，换实例断网仍可读取缓存；失败项可以重试', () async {
    final cache = MemoryCache();
    var calls = 0;
    final uri = Uri.parse('https://example.test/image.png');
    final store = AssetStore(
      cache: cache,
      client: MockClient((_) async {
        calls++;
        return http.Response.bytes([1, 2, 3], 200);
      }),
    );
    addTearDown(store.close);
    await Future.wait([store.load(uri), store.load(uri)]);
    expect(calls, 1);
    final offline = AssetStore(
      cache: cache,
      client: MockClient((_) async => throw StateError('离线')),
    );
    addTearDown(offline.close);
    expect(await offline.load(uri), [1, 2, 3]);
    var fail = true;
    final retry = AssetStore(
      cache: cache,
      client: MockClient(
        (_) async => http.Response.bytes([4], fail ? 404 : 200),
      ),
    );
    addTearDown(retry.close);
    final other = Uri.parse('https://example.test/missing.mp3');
    expect(await retry.preload({other}), hasLength(1));
    fail = false;
    expect(await retry.load(other), [4]);
  });

  test('并发上限与设置持久化生效，临时网络错误自动重试', () async {
    final cache = MemoryCache();
    var active = 0;
    var maximum = 0;
    final attempts = <Uri, int>{};
    final store = AssetStore(
      cache: cache,
      client: MockClient((request) async {
        active++;
        if (active > maximum) maximum = active;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        active--;
        final count = attempts.update(
          request.url,
          (n) => n + 1,
          ifAbsent: () => 1,
        );
        return http.Response.bytes([1], count == 1 ? 503 : 200);
      }),
    );
    addTearDown(store.close);
    await store.setConcurrency(2);
    final restored = AssetStore(cache: cache);
    addTearDown(restored.close);
    await restored.loadSettings();
    expect(restored.concurrency, 2);
    final urls = List.generate(
      5,
      (i) => Uri.parse('https://example.test/$i'),
    ).toSet();
    expect(await store.preload(urls), isEmpty);
    expect(maximum, lessThanOrEqualTo(2));
    expect(attempts.values, everyElement(2));
  });

  test('拒绝把错误页面作为素材缓存', () async {
    final cache = MemoryCache();
    final uri = Uri.parse('https://example.test/image.png');
    final store = AssetStore(
      cache: cache,
      client: MockClient(
        (_) async => http.Response(
          '<html>error</html>',
          200,
          headers: {'content-type': 'text/html'},
        ),
      ),
    );
    addTearDown(store.close);
    expect(await store.preload({uri}), hasLength(1));
    expect(cache.data[uri], isNull);
  });
  test('写入失败不影响当前播放，但不能报告已离线', () async {
    final store = AssetStore(
      cache: FailingCache(),
      client: MockClient((_) async => http.Response.bytes([1], 200)),
    );
    addTearDown(store.close);
    final uri = Uri.parse('https://example.test/file');
    expect(await store.load(uri), [1]);
    expect(await store.preload({uri}), hasLength(1));
  });
}

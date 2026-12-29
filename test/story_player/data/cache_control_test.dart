import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/cache_control.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';

import '../../helpers/memory_cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
      final settings = PlaybackSettings.fromJson({
        'editorAssetLimitMiB': ?raw,
      });
      expect(settings.editorAssetLimitMiB, 1024);
    }
  });

  test('暂停丢弃已中断资源结果，恢复后继续，删除时唤醒等待任务', () async {
    final firstStarted = Completer<void>();
    final firstResponse = Completer<http.Response>();
    final control = CacheControl();
    var requests = 0;
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((_) async {
        requests++;
        if (requests == 1) {
          firstStarted.complete();
          return firstResponse.future;
        }
        return http.Response('ok', 200);
      }),
    );
    addTearDown(store.close);
    final operation = store.runCacheDownload(
      () => store.preload({
        Uri.parse('https://example.test/one.txt'),
        Uri.parse('https://example.test/two.txt'),
      }),
      control: control,
    );
    await firstStarted.future;
    control.pause();
    firstResponse.complete(http.Response('ok', 200));
    await Future<void>.delayed(Duration.zero);
    expect(requests, 1);
    control.resume();
    expect(await operation, isEmpty);
    expect(requests, 3);
    control.pause();
    final waiting = control.checkpoint();
    control.cancel();
    await expectLater(waiting, throwsA(isA<CacheCancelled>()));
  });
  test('并发上限为一时，暂停的剧情不阻塞其他剧情', () async {
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((_) async => http.Response('ok', 200)),
    )..concurrency = 1;
    addTearDown(store.close);
    final paused = CacheControl()..pause();
    final active = CacheControl();
    final first = store.runCacheDownload(
      () => store.preload({Uri.parse('https://example.test/first.txt')}),
      control: paused,
    );
    final second = store.runCacheDownload(
      () => store.preload({Uri.parse('https://example.test/second.txt')}),
      control: active,
    );
    expect(await second, isEmpty);
    paused.resume();
    expect(await first, isEmpty);
  });
  test('暂停立即中止素材请求，取消后不继续请求', () async {
    final client = AbortAwareClient();
    final store = AssetStore(cache: MemoryCache(), client: client);
    addTearDown(store.close);
    final control = CacheControl();
    final operation = store.runCacheDownload(
      () => store.preload({Uri.parse('https://example.test/abort.txt')}),
      control: control,
    );
    await client.started.future;
    control.pause();
    await Future<void>.delayed(Duration.zero);
    expect(client.aborted, isTrue);
    final failure = expectLater(operation, throwsA(isA<CacheCancelled>()));
    control.cancel();
    await failure;
  });

  test('降档中断请求后恢复可成功，已完成素材不重下', () async {
    final client = AbortAwareClient();
    final cache = MemoryCache();
    final store = AssetStore(cache: cache, client: client);
    addTearDown(store.close);
    final uri = Uri.parse('https://example.test/resume.mp3');
    final control = CacheControl();
    final operation = store.runCacheDownload(
      () => store.preload({uri}),
      control: control,
    );
    await client.started.future;
    control.setScheduled(false);
    await Future<void>.delayed(Duration.zero);
    expect(client.aborted, isTrue);
    expect(cache.data[uri], isNull);
    control.setScheduled(true);
    expect(await operation, isEmpty);
    expect(cache.data[uri], [1, 2]);
    expect(client.requests, 2);
    expect(
      await store.runCacheDownload(
        () => store.preload({uri}),
        control: control,
      ),
      isEmpty,
    );
    expect(client.requests, 2);
  });

  test('同一资源的不同剧情请求不会因其中一个暂停一起挂起', () async {
    final client = AbortAwareClient();
    final store = AssetStore(cache: MemoryCache(), client: client);
    addTearDown(store.close);
    final uri = Uri.parse('https://example.test/shared.mp3');
    final first = CacheControl();
    final second = CacheControl();
    final pending = store.runCacheDownload(
      () => store.preload({uri}),
      control: first,
    );
    await client.started.future;
    first.pause();
    expect(
      await store.runCacheDownload(() => store.preload({uri}), control: second),
      isEmpty,
    );
    final cancelled = expectLater(pending, throwsA(isA<CacheCancelled>()));
    first.cancel();
    await cancelled;
    expect(second.cancelled, isFalse);
  });
  test('手动暂停与并发限流独立，取消会唤醒所有等待', () async {
    final control = CacheControl()
      ..pause()
      ..setScheduled(false);
    var finished = false;
    final waiting = control.checkpoint().then((_) => finished = true);
    control.setScheduled(true);
    await Future<void>.delayed(Duration.zero);
    expect(finished, isFalse);
    control.resume();
    await waiting;
    expect(finished, isTrue);
    control.setScheduled(false);
    final cancelled = expectLater(
      control.checkpoint(),
      throwsA(isA<CacheCancelled>()),
    );
    control.cancel();
    await cancelled;
  });
}

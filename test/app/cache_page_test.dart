import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:arknights_story_player/app/cache/cache_job.dart';
import 'package:arknights_story_player/app/cache/cache_page.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/data/story_repository.dart';

void main() {
  testWidgets('离线按活动下钻，播放和批量删除只作用当前活动', (tester) async {
    const first = StoryEntry('甲幕', 'a/1');
    const second = StoryEntry('乙幕', 'b/1');
    const extra = StoryEntry('未归类幕', 'unknown');
    var cached = [first, second, extra];
    StoryEntry? opened;
    List<StoryEntry>? deleted;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, update) => CachePage(
              groups: const [
                StoryGroup('活动甲', [first]),
                StoryGroup('活动乙', [second]),
              ],
              cached: cached,
              jobs: const {},
              onBrowse: () {},
              onRetry: (_) {},
              onOpen: (entry) => opened = entry,
              onToggleJob: (_) {},
              onRemoveJob: (_) {},
              onDeleteCached: (entries) => update(() {
                deleted = entries;
                cached = cached
                    .where((entry) => !entries.contains(entry))
                    .toList();
              }),
              deleting: false,
              caching: false,
              done: 0,
              total: 0,
            ),
          ),
        ),
      ),
    );
    expect(find.text('甲幕'), findsNothing);
    expect(find.text('其他离线剧情'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('offline-活动甲')));
    await tester.pumpAndSettle();
    expect(find.text('甲幕'), findsOneWidget);
    expect(find.text('乙幕'), findsNothing);
    await tester.tap(find.byKey(ValueKey('offline-entry-${first.path}')));
    expect(opened, first);
    await tester.tap(find.text('批量管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全选'));
    await tester.pump();
    await tester.tap(find.text('删除选中 (1)'));
    await tester.pumpAndSettle();
    expect(deleted, [first]);
    expect(cached, [second, extra]);
    expect(find.text('暂无离线档案'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('offline-活动甲')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('offline-活动乙')));
    await tester.pumpAndSettle();
    expect(find.text('乙幕'), findsOneWidget);
    expect(find.text('删除选中 (1)'), findsNothing);
    await tester.tap(find.byTooltip('返回离线与缓存'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('offline-活动乙')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已缓存剧情有观看进度时行内显示继续观看标识', (tester) async {
    const first = StoryEntry('甲幕', 'a/1');
    const second = StoryEntry('乙幕', 'b/1');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CachePage(
            groups: const [
              StoryGroup('活动甲', [first]),
              StoryGroup('活动乙', [second]),
            ],
            cached: const [first, second],
            progressPaths: const {'a/1'},
            completedPaths: const {'a/1', 'b/1'},
            jobs: const {},
            onBrowse: () {},
            onRetry: (_) {},
            onOpen: (_) {},
            onToggleJob: (_) {},
            onRemoveJob: (_) {},
            onDeleteCached: (_) {},
            deleting: false,
            caching: false,
            done: 0,
            total: 0,
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('offline-活动甲')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('continue-a/1')), findsOneWidget);
    expect(find.byKey(const ValueKey('completed-a/1')), findsNothing);
    await tester.tap(find.byTooltip('返回离线与缓存'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('offline-活动乙')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('continue-b/1')), findsNothing);
    expect(find.byKey(const ValueKey('completed-b/1')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('单幕缓存可暂停、恢复和移除', (tester) async {
    const entry = StoryEntry('测试剧情', 'test/story');
    final job = CacheJob(entry)
      ..status = CacheJobStatus.downloading
      ..started = true
      ..done = 1
      ..total = 4;
    var visible = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, update) {
              return CachePage(
                cached: const [],
                jobs: visible ? {entry.path: job} : {},
                onBrowse: () {},
                onRetry: (_) {},
                onOpen: (_) {},
                onDeleteCached: (_) {},
                onToggleJob: (item) => update(() {
                  if (item.control.paused) {
                    item.control.resume();
                    item.status = CacheJobStatus.downloading;
                  } else {
                    item.control.pause();
                    item.status = CacheJobStatus.paused;
                  }
                }),
                onRemoveJob: (item) => update(() {
                  item.control.cancel();
                  visible = false;
                }),
                deleting: false,
                caching: true,
                done: 0,
                total: 1,
              );
            },
          ),
        ),
      ),
    );
    expect(find.text('1 / 4'), findsOneWidget);
    await tester.tap(find.byTooltip('暂停 测试剧情'));
    await tester.pump();
    expect(job.control.paused, isTrue);
    expect(find.text('已暂停'), findsOneWidget);
    await tester.tap(find.byTooltip('恢复 测试剧情'));
    await tester.pump();
    expect(job.control.paused, isFalse);
    await tester.tap(find.byTooltip('删除任务 测试剧情'));
    await tester.pump();
    expect(job.control.cancelled, isTrue);
    expect(find.text('测试剧情'), findsNothing);
  });

  testWidgets('下载中已缓存条目仍可播放，失败任务可直接重试', (tester) async {
    const cached = StoryEntry('已缓存剧情', 'a/1');
    final failed = CacheJob(const StoryEntry('失败剧情', 'b/1'))
      ..status = CacheJobStatus.failed
      ..error = '网络不可用';
    StoryEntry? opened;
    CacheJob? retried;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CachePage(
            cached: const [cached],
            jobs: {failed.entry.path: failed},
            onBrowse: () {},
            onRetry: (job) => retried = job,
            onOpen: (entry) => opened = entry,
            onToggleJob: (_) {},
            onRemoveJob: (_) {},
            onDeleteCached: (_) {},
            deleting: false,
            caching: true,
            done: 0,
            total: 1,
          ),
        ),
      ),
    );
    // 总览页：下载中失败任务也显示重试按钮。
    final retry = tester.widget<AkIconButton>(
      find.byWidgetPredicate(
        (w) => w is AkIconButton && w.icon == Icons.refresh,
      ),
    );
    expect(retry.onPressed, isNotNull);
    await tester.tap(find.byTooltip('重试失败任务'));
    await tester.pump();
    expect(retried, same(failed));
    // 下钻后：已缓存条目在下载中仍可播放。
    await tester.tap(find.byKey(const ValueKey('offline-其他离线剧情')));
    await tester.pumpAndSettle();
    final row = tester.widget<AkListItem>(
      find.byKey(ValueKey('offline-entry-${cached.path}')),
    );
    expect(row.onTap, isNotNull);
    await tester.tap(find.byKey(ValueKey('offline-entry-${cached.path}')));
    await tester.pump();
    expect(opened, cached);
    expect(tester.takeException(), isNull);
  });

  testWidgets('CachePage 在队列 >= 2 时显示批量暂停与取消按钮', (tester) async {
    var toggleAllCalled = 0;
    var cancelAllCalled = 0;
    final job1 = CacheJob(const StoryEntry('幕一', 's/1'))
      ..status = CacheJobStatus.downloading;
    final job2 = CacheJob(const StoryEntry('幕二', 's/2'))
      ..status = CacheJobStatus.waiting;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(light: false),
        home: Scaffold(
          body: CachePage(
            cached: const [],
            jobs: {'s/1': job1, 's/2': job2},
            onBrowse: () {},
            onRetry: (_) {},
            onOpen: (_) {},
            onToggleJob: (_) {},
            onRemoveJob: (_) {},
            onToggleAllJobs: () => toggleAllCalled++,
            onCancelAllJobs: () => cancelAllCalled++,
            onDeleteCached: (_) {},
            deleting: false,
            caching: true,
            done: 0,
            total: 2,
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('cache-toggle-all')));
    await tester.tap(find.byKey(const Key('cache-cancel-all')));
    expect(toggleAllCalled, 1);
    expect(cancelAllCalled, 1);
  });

  testWidgets('CachePage 展示衍生馆藏缓存占用并支持单项清理', (tester) async {
    var clearedComic = 0;
    var clearedMsr = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(light: false),
        home: Scaffold(
          body: CachePage(
            cached: const [],
            jobs: const {},
            comicPagesBytes: 2 * 1024 * 1024,
            msrCachedCount: 2,
            msrCachedBytes: 120 * 1024 * 1024,
            onClearComicPages: () => clearedComic++,
            onClearMsrAudio: () => clearedMsr++,
            onBrowse: () {},
            onRetry: (_) {},
            onOpen: (_) {},
            onToggleJob: (_) {},
            onRemoveJob: (_) {},
            onDeleteCached: (_) {},
            deleting: false,
            caching: false,
            done: 0,
            total: 0,
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('cache-media-section')), findsOneWidget);
    await tester.tap(find.byKey(const Key('cache-clear-comic-btn')));
    await tester.tap(find.byKey(const Key('cache-clear-msr-btn')));
    expect(clearedComic, 1);
    expect(clearedMsr, 1);
  });
}

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/backup/backup_config.dart';
import 'package:arknights_story_player/app/backup/backup_manifest.dart';
import 'package:arknights_story_player/app/backup/backup_remote.dart';
import 'package:arknights_story_player/app/backup/backup_service.dart';
import 'package:arknights_story_player/app/cache/cache_job.dart';
import 'package:arknights_story_player/app/cache/cache_page.dart';
import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/collections/collections_model.dart';
import 'package:arknights_story_player/app/collections/collections_page.dart';
import 'package:arknights_story_player/app/collections/collections_store.dart';
import 'package:arknights_story_player/app/collections/quote_share_renderer.dart';
import 'package:arknights_story_player/app/home/settings_page.dart';
import 'package:arknights_story_player/app/home/story_launcher.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/platform/editor_platform.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/file_cache.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/data/story_repository.dart';
import 'package:arknights_story_player/story_player/runtime/story_audio.dart';
import 'package:arknights_story_player/story_player/runtime/story_engine.dart';
import 'package:arknights_story_player/story_player/runtime/story_video.dart';
import 'package:arknights_story_player/story_player/script.dart';
import 'package:arknights_story_player/story_player/stage_state.dart';
import 'package:arknights_story_player/story_player/ui/story_player.dart';

import '../helpers/memory_cache.dart';

class _DesktopAssetStore extends AssetStore {
  _DesktopAssetStore({super.client}) : super(cache: MemoryCache());

  @override
  bool get isMobile => false;
}

class _MemoryFileCache extends FileCache {
  final Map<Uri, Uint8List> data = {};
  bool failWrites = false;

  @override
  Future<void> clear({Set<Uri> keep = const {}}) async {
    data.removeWhere((uri, _) => !keep.contains(uri));
  }

  @override
  Future<void> delete(Uri uri, {String? story}) async => data.remove(uri);

  @override
  Future<void> deleteStory(String story) async {}

  @override
  Future<String?> location() async => null;

  @override
  Future<void> openDirectory() async {}

  @override
  Future<Uint8List?> read(
    Uri uri, {
    String? story,
    bool allowShared = true,
  }) async => data[uri];

  @override
  Future<void> setDirectory(String parentPath) async {}

  @override
  Future<int> size() async => 0;

  @override
  Future<void> write(Uri uri, Uint8List bytes, {String? story}) async {
    if (failWrites) {
      throw StateError('模拟磁盘写入失败');
    }
    data[uri] = Uint8List.fromList(bytes);
  }
}

class _MemorySecretStore implements BackupSecretStore {
  final Map<String, String> values = {};

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

class _MemoryEditorStorage extends EditorStorage {
  @override
  Future<int?> storageBytes() async => 0;

  @override
  Future<Uint8List?> readAssetBytes(String id, String assetKey) async => null;

  @override
  Future<List<EditorRawDraft>> listRawDrafts() async => const [];

  @override
  Future<EditorDraftScanResult> scanRawDrafts() async =>
      const EditorDraftScanResult(drafts: [], skippedCorruptedCount: 0);

  @override
  Future<void> writeRawDraft({
    required String id,
    required Uint8List metadataBytes,
    Uint8List? positionBytes,
    Map<String, Uint8List> assets = const {},
  }) async {}

  @override
  Future<void> delete(String id) async {}
}

class _MemoryRemoteClient implements BackupRemoteClient {
  final Map<String, Uint8List> objects = {};

  @override
  void close() {}

  @override
  Future<void> delete(String path, {BackupCancelToken? cancelToken}) async {
    objects.remove(path);
  }

  @override
  Future<void> ensureDirectory(
    String path, {
    BackupCancelToken? cancelToken,
  }) async {}

  @override
  Future<Uint8List?> get(String path, {BackupCancelToken? cancelToken}) async =>
      objects[path];

  @override
  Future<bool> head(String path, {BackupCancelToken? cancelToken}) async =>
      objects.containsKey(path);

  @override
  Future<void> put(
    String path,
    Uint8List bytes, {
    String contentType = 'application/octet-stream',
    BackupCancelToken? cancelToken,
  }) async {
    objects[path] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> testConnection({BackupCancelToken? cancelToken}) async {}

  @override
  Future<List<String>> list(
    String logicalDirPath, {
    BackupCancelToken? cancelToken,
  }) async {
    final prefix = logicalDirPath.endsWith('/')
        ? logicalDirPath
        : '$logicalDirPath/';
    return objects.keys.where((path) => path.startsWith(prefix)).toList();
  }
}

void main() {
  group('博士自定义称呼', () {
    test('PlaybackSettings 规范化、限长与旧版 JSON 兼容', () {
      expect(PlaybackSettings.sanitizeDoctorName('  '), '');
      expect(PlaybackSettings.sanitizeDoctorName('博士'), '');
      expect(
        PlaybackSettings.sanitizeDoctorName('  <b>阿米娅\n的导师</b>  '),
        '阿米娅的导师',
      );
      expect(
        PlaybackSettings.sanitizeDoctorName('一二三四五六七八九十一二三四五六七八九十')
            .runes
            .length,
        PlaybackSettings.maxDoctorNameLength,
      );

      final legacy = PlaybackSettings.fromJson(const {'master': 0.7});
      expect(legacy.doctorName, '');
      expect(legacy.effectiveDoctorName, '博士');

      final custom = const PlaybackSettings().copyWith(doctorName: '罗德岛指挥官');
      final roundtrip = PlaybackSettings.fromJson(custom.toJson());
      expect(roundtrip.doctorName, '罗德岛指挥官');
      expect(roundtrip.effectiveDoctorName, '罗德岛指挥官');
    });

    test('StoryEngine 按自定义博士称呼替换 {@nickname} 且历史保留模板占位符', () async {
      final script = StoryScript.parse(
        '[name="阿米娅"]欢迎回来，{@nickname}。\n'
        '[multiline(name="凯尔希")]你好，\n'
        '[multiline(name="凯尔希",end=true)]{@nickname}。\n'
        '[Subtitle(text="记录对象：{@nickname}",x=100,y=100,alignment="left",size=24)]',
      );
      final engine = StoryEngine(script, doctorName: '预言家');
      addTearDown(engine.dispose);
      expect(engine.translate('欢迎回来，{@nickname}！'), '欢迎回来，预言家！');
      expect(
        engine.translate('欢迎回来，{@nickname}！', keepNickname: true),
        '欢迎回来，{@nickname}！',
      );
      await engine.start();
      expect(engine.state.text, '欢迎回来，预言家。');
      expect(engine.state.history.last.text, '欢迎回来，预言家。');
      expect(engine.state.history.last.templateText, '欢迎回来，{@nickname}。');

      // 推进完成当前句打字并进入 multiline 两段。
      await engine.advance();
      await engine.advance();
      await engine.advance();
      await engine.advance();
      await engine.advance();
      expect(engine.state.history.length, greaterThanOrEqualTo(2));
      expect(engine.state.history[1].text, '你好，预言家。');
      expect(engine.state.history[1].templateText, '你好，{@nickname}。');

      // 推进至 Subtitle。
      await engine.advance();
      await engine.advance();
      expect(engine.state.subtitle?.text, '记录对象：预言家');
      expect(engine.state.subtitle?.templateText, '记录对象：{@nickname}');
    });

    testWidgets('SettingsPage 博士称呼聚焦输入期间不覆写输入框，失焦后规范化', (tester) async {
      var settings = const PlaybackSettings();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(light: false),
          home: Scaffold(
            body: Column(
              children: [
                const TextField(key: ValueKey('other-focus-target')),
                Expanded(
                  child: StatefulBuilder(
                    builder: (context, setState) => SettingsPage(
                      concurrency: 4,
                      onConcurrencyChanged: (_) {},
                      isMobile: false,
                      isDesktop: true,
                      caching: false,
                      onOpenDirectory: () {},
                      onMoveDirectory: () {},
                      directoryBusy: false,
                      onClearCache: () {},
                      settings: settings,
                      onSettingsChanged: (next) =>
                          setState(() => settings = next),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.text('基础设置'));
      await tester.pumpAndSettle();

      final inputFinder = find.byKey(const ValueKey('setting-doctor-name'));
      await tester.tap(inputFinder);
      await tester.enterText(inputFinder, '  指挥官 ');
      await tester.pump();

      // 聚焦编辑期间：设置值与预览立即生效，但不强行覆写输入框原始文本（保护 IME/光标）。
      expect(settings.doctorName, '指挥官');
      expect(find.text('效果预览：欢迎回来，指挥官。'), findsOneWidget);
      final editable = tester.widget<EditableText>(
        find.descendant(of: inputFinder, matching: find.byType(EditableText)),
      );
      expect(editable.controller.text, '  指挥官 ');

      // 失焦后输入框自动规整为清洗后的文本。
      await tester.tap(find.byKey(const ValueKey('other-focus-target')));
      await tester.pump();
      expect(editable.controller.text, '指挥官');
    });

    testWidgets('SettingsPage 基础设置可编辑、预览与重置博士称呼', (tester) async {
      var settings = const PlaybackSettings();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(light: false),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => SettingsPage(
                concurrency: 4,
                onConcurrencyChanged: (_) {},
                isMobile: false,
                isDesktop: true,
                caching: false,
                onOpenDirectory: () {},
                onMoveDirectory: () {},
                directoryBusy: false,
                onClearCache: () {},
                settings: settings,
                onSettingsChanged: (next) => setState(() => settings = next),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('基础设置'));
      await tester.pumpAndSettle();

      expect(find.text('效果预览：欢迎回来，博士。'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('setting-doctor-name')),
        '指挥官',
      );
      await tester.pump();
      expect(settings.doctorName, '指挥官');
      expect(find.text('效果预览：欢迎回来，指挥官。'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('setting-doctor-name-reset')));
      await tester.pump();
      expect(settings.doctorName, '');
      expect(find.text('效果预览：欢迎回来，博士。'), findsOneWidget);
    });
  });

  group('个人收藏、摘录持久化与 WebDAV/S3 备份同步', () {
    test('CollectionsStore 增删改查且 clearCache 时保留收藏记录', () async {
      final cache = _MemoryFileCache();
      final store = AssetStore(cache: cache);
      final collections = CollectionsStore(store);

      const group = StoryGroup(
        '孤星',
        [StoryEntry('CW-1', 'activities/act25side/level_act25side_01_beg')],
        entryType: 'ACTIVITY',
        id: 'act25side',
      );
      expect(await collections.toggleChapter(group), isTrue);
      expect(collections.isChapterFavorited(group), isTrue);

      final person = CharacterSummary.fromJson(const {
        'id': 'op:char_002_amiya',
        'name': '阿米娅',
        'kind': 'operator',
        'appellation': 'Amiya',
        'aliases': ['兔兔'],
        'faction': '罗德岛',
        'class': '术师',
        'rarity': 5,
        'forms': <Object>[],
        'thumbnailUrl': '',
        'portraitUrl': '',
        'firstStory': '',
        'storyCount': 100,
        'lineCount': 2000,
        'detailFile': 'op_char_002_amiya.json',
      });
      expect(await collections.toggleCharacter(person), isTrue);
      expect(collections.isCharacterFavorited(person.id), isTrue);

      final quote = await collections.saveQuote(
        storyPath: 'activities/act25side/level_act25side_01_beg',
        chapterName: '孤星',
        storyTitle: 'CW-1',
        lines: const [
          QuoteLine(commandIndex: 5, line: 12, speaker: '克里斯滕', text: '晚安，泰拉。'),
        ],
        note: '名场面批注',
        tags: const ['名场面', '伏笔'],
      );
      expect(collections.quotes.length, 1);
      expect(quote.note, '名场面批注');

      // 清空媒体缓存后重新加载，收藏记录完整保留。
      await store.clearCache();
      final reloaded = CollectionsStore(store);
      await reloaded.load();
      expect(reloaded.chapters.length, 1);
      expect(reloaded.characters.length, 1);
      expect(reloaded.quotes.length, 1);
      expect(reloaded.quotes.first.note, '名场面批注');
    });

    test('CollectionsStore 写盘失败时抛出异常并回滚到最近一次成功落盘快照', () async {
      final cache = _MemoryFileCache();
      final store = AssetStore(cache: cache);
      final collections = CollectionsStore(store);
      const group = StoryGroup(
        '孤星',
        [StoryEntry('CW-1', 'activities/act25side/level_act25side_01_beg')],
        entryType: 'ACTIVITY',
        id: 'act25side',
      );
      expect(await collections.toggleChapter(group), isTrue);
      expect(collections.chapters.length, 1);

      cache.failWrites = true;
      await expectLater(
        () => collections.toggleChapter(group),
        throwsStateError,
      );
      expect(collections.isChapterFavorited(group), isTrue);
      expect(collections.chapters.length, 1);

      await expectLater(
        () => collections.saveQuote(
          storyPath: 'main/1',
          chapterName: '序章',
          storyTitle: '0-1',
          lines: const [QuoteLine(speaker: '阿米娅', text: '测试台词')],
        ),
        throwsStateError,
      );
      expect(collections.quotes, isEmpty);
    });

    test('BackupService 备份与智能合并恢复个人收藏与台词摘录', () async {
      final remote = _MemoryRemoteClient();
      final config = const BackupConfig(
        activeProvider: BackupProviderType.webdav,
        webdav: WebDavConfig(
          baseUrl: 'https://dav.example.com',
          username: 'doc',
          password: 'secret',
        ),
        scope: BackupScope(
          includeStoryData: true,
          includeCreations: false,
          includeConfig: true,
        ),
      );

      // 设备 A：写入收藏与博士名并备份。
      final storeA = AssetStore(cache: _MemoryFileCache());
      await storeA.setPlaybackSettings(
        const PlaybackSettings(doctorName: '巴别塔恶灵'),
      );
      final collectionsA = CollectionsStore(storeA);
      await collectionsA.toggleChapter(
        const StoryGroup('巴别塔', [], entryType: 'ACTIVITY', id: 'act33side'),
      );
      await collectionsA.saveQuote(
        id: 'quote_shared',
        storyPath: 'activities/act33side/01',
        chapterName: '巴别塔',
        storyTitle: 'BB-1',
        lines: const [QuoteLine(speaker: '特蕾西娅', text: '去见证吧，{@nickname}。')],
        note: '设备 A 批注',
        tags: const ['名场面'],
      );

      final serviceA = BackupService(
        store: storeA,
        editorStorage: _MemoryEditorStorage(),
        configRepository: BackupConfigRepository(
          store: storeA,
          secretStore: _MemorySecretStore(),
        ),
        collectionsStore: collectionsA,
        remoteFactory: (_) => remote,
      );
      final backupResult = await serviceA.backup(config);
      expect(backupResult.includedCollections, isTrue);
      expect(backupResult.collectionTotalCount, 2);

      // 设备 B：拥有一条本地独有摘录，智能合并恢复后应同时保留双方数据并同步博士名。
      final storeB = AssetStore(cache: _MemoryFileCache());
      final collectionsB = CollectionsStore(storeB);
      await collectionsB.saveQuote(
        id: 'quote_local_b',
        storyPath: 'main/01',
        chapterName: '序章',
        storyTitle: '0-1',
        lines: const [QuoteLine(speaker: '阿米娅', text: '博士，请醒醒。')],
        note: '设备 B 笔记',
      );

      final serviceB = BackupService(
        store: storeB,
        editorStorage: _MemoryEditorStorage(),
        configRepository: BackupConfigRepository(
          store: storeB,
          secretStore: _MemorySecretStore(),
        ),
        collectionsStore: collectionsB,
        remoteFactory: (_) => remote,
      );

      // 备份预检应发现远端收藏数（2）多于本机（1）。
      final preflight = await serviceB.inspectBackupPlan(config);
      expect(preflight.remoteHasMoreCollections, isTrue);

      final restoreResult = await serviceB.restore(
        config,
        mode: BackupRestoreMode.merge,
      );
      expect(restoreResult.restoredCollections, isTrue);
      expect(restoreResult.restoredSettings, isTrue);
      expect(storeB.playbackSettings.doctorName, '巴别塔恶灵');
      expect(collectionsB.chapters.map((c) => c.groupId), ['act33side']);
      expect(collectionsB.quotes.map((q) => q.id).toSet(), {
        'quote_shared',
        'quote_local_b',
      });
    });
  });

  group('高还原剧情截图与长图渲染', () {
    testWidgets('renderArchiveQuoteCard 与 renderStageShareCard 输出有效 PNG', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final archiveDark = await renderArchiveQuoteCard(
          lines: const [
            QuoteLine(speaker: '凯尔希', text: '欢迎回来，{@nickname}。'),
            QuoteLine(speaker: '阿米娅', text: '我们还有很多事情要做。'),
          ],
          sourceLabel: '序章 · 0-1',
          note: '开篇经典台词',
          tags: const ['名场面', '开篇'],
          doctorName: '测试博士',
          options: const QuoteShareOptions(style: QuoteShareStyle.archiveDark),
        );
        // PNG 文件头魔数校验：89 50 4E 47。
        expect(archiveDark.length, greaterThan(200));
        expect(archiveDark.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);

        final stageState = StageState()
          ..speaker = '阿米娅'
          ..text = '欢迎回来，测试博士。'
          ..dialogueVisible = true;
        final capture = StageCaptureContext(
          state: stageState,
          catalog: MediaCatalog(
            variables: const {},
            characters: const {},
            backgroundPpu: const {},
          ),
          textures: const {},
        );
        final singlePng = await renderStageShareCard(
          capture: capture,
          lines: const [QuoteLine(speaker: '阿米娅', text: '欢迎回来，{@nickname}。')],
          sourceLabel: '序章 · 0-1',
          doctorName: '测试博士',
        );
        final cinemaPng = await renderStageShareCard(
          capture: capture,
          lines: const [
            QuoteLine(speaker: '阿米娅', text: '第一句台词。'),
            QuoteLine(speaker: '凯尔希', text: '第二句电影字幕拼接台词。'),
            QuoteLine(speaker: '博士', text: '第三句台词。'),
          ],
          sourceLabel: '序章 · 0-1',
          note: '三句连帧测试',
          doctorName: '测试博士',
        );
        expect(singlePng.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
        expect(cinemaPng.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
        expect(cinemaPng.length, greaterThan(singlePng.length));
      });
    });
  });

  group('UI 集成验证', () {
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

    testWidgets('CollectionsPage 支持三个分段切换与摘录关键词筛选', (tester) async {
      final store = AssetStore(cache: _MemoryFileCache());
      final collections = CollectionsStore(store);
      await collections.saveQuote(
        storyPath: 'main/1',
        chapterName: '序章',
        storyTitle: '0-1',
        lines: const [QuoteLine(speaker: '阿米娅', text: '欢迎回来，{@nickname}。')],
        note: '梦开始的地方',
        tags: const ['经典'],
      );
      await collections.toggleChapter(
        const StoryGroup('孤星', [], entryType: 'ACTIVITY', id: 'act25side'),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(light: false),
          home: Scaffold(
            body: CollectionsPage(
              collections: collections,
              store: store,
              groups: const [
                StoryGroup('孤星', [], entryType: 'ACTIVITY', id: 'act25side'),
              ],
              cachedPaths: const {},
              doctorName: '指挥官',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('欢迎回来，指挥官。'), findsOneWidget);
      expect(find.text('梦开始的地方'), findsOneWidget);

      await tester.tap(find.text('收藏章节 (1)'));
      await tester.pumpAndSettle();
      expect(find.text('孤星'), findsOneWidget);
    });

    testWidgets('StoryPlayer 顶栏合并为单个摘录与截图图标并弹出三项操作菜单', (tester) async {
      final store = AssetStore(cache: _MemoryFileCache());
      final collections = CollectionsStore(store);
      final prepared = PreparedStory(
        StoryDocument(
          title: '测试幕',
          script: StoryScript.parse('[name="阿米娅"]你好，{@nickname}。'),
        ),
        MediaCatalog(
          variables: const {},
          characters: const {},
          backgroundPpu: const {},
        ),
        store,
        const [],
      );
      await tester.runAsync(() async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(light: false),
            home: StoryPlayer(
              story: prepared,
              audio: SilentStoryAudio(),
              video: NoopStoryVideo(),
              settings: const PlaybackSettings(doctorName: '博士甲'),
              collections: collections,
              chapterName: '测试章',
              storyTitle: '测试幕',
              storyPath: 'test/1',
            ),
          ),
        );
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (find.text('开始播放').evaluate().isEmpty &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
      expect(find.text('开始播放'), findsOneWidget);
      await tester.tap(find.text('开始播放'));
      await tester.pump();

      final btn = find.byKey(const Key('player-excerpt-share-btn'));
      expect(btn, findsOneWidget);
      await tester.tap(btn);
      await tester.pumpAndSettle();
      expect(find.text('摘录当前台词…'), findsOneWidget);
      expect(find.text('舞台截图 / 分享图…'), findsOneWidget);
      expect(find.text('多句电影长图…'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('CollectionsPage 取消收藏写盘失败时回滚并弹出错误提示', (tester) async {
      final cache = _MemoryFileCache();
      final store = AssetStore(cache: cache);
      final collections = CollectionsStore(store);
      await collections.toggleChapter(
        const StoryGroup('孤星', [], entryType: 'ACTIVITY', id: 'act25side'),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(light: false),
          home: Scaffold(
            body: CollectionsPage(
              collections: collections,
              store: store,
              groups: const [
                StoryGroup('孤星', [], entryType: 'ACTIVITY', id: 'act25side'),
              ],
              cachedPaths: const {},
              doctorName: '博士',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('收藏章节 (1)'));
      await tester.pumpAndSettle();

      cache.failWrites = true;
      await tester.tap(find.byTooltip('孤星的更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消收藏'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('孤星'), findsOneWidget);
      expect(find.text('取消收藏失败，请检查存储权限或稍后重试'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('StoryPlayer 对话记录多选超过 8 句时明确标注电影长图截取前 8 句', (tester) async {
      final store = AssetStore(cache: _MemoryFileCache());
      final collections = CollectionsStore(store);
      final scriptText = [
        for (var i = 1; i <= 10; i++) '[name="阿米娅"]第 $i 句测试台词。',
      ].join('\n');
      final prepared = PreparedStory(
        StoryDocument(title: '长对话幕', script: StoryScript.parse(scriptText)),
        MediaCatalog(
          variables: const {},
          characters: const {},
          backgroundPpu: const {},
        ),
        store,
        const [],
      );
      await tester.runAsync(() async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(light: false),
            home: StoryPlayer(
              story: prepared,
              audio: SilentStoryAudio(),
              video: NoopStoryVideo(),
              collections: collections,
              chapterName: '测试章',
              storyTitle: '长对话幕',
              storyPath: 'test/long',
            ),
          ),
        );
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (find.text('开始播放').evaluate().isEmpty &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
      await tester.tap(find.text('开始播放'));
      await tester.pump();

      // 连续点击舞台把全部 10 句推进到对话历史。
      final stage = find.byKey(const Key('story-stage'));
      for (var i = 0; i < 20; i++) {
        await tester.tap(stage);
        await tester.pump();
      }

      await tester.tap(find.byKey(const Key('player-excerpt-share-btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('多句电影长图…'));
      await tester.pumpAndSettle();

      // 默认选中最近 2 句，再勾选 7 句达到 9 句。
      final checkboxes = find.byType(GestureDetector);
      expect(checkboxes, findsWidgets);
      for (var i = 1; i <= 7; i++) {
        final item = find.text('第 $i 句测试台词。');
        await tester.scrollUntilVisible(
          item,
          120,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(item);
        await tester.pump();
      }
      expect(find.text('生成电影长图 (前$kMaxStageCinemaLines句)'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('StoryLauncher 支持整章缓存确认入队与收藏章节进入内部收藏页', (tester) async {
      final indexJson = jsonEncode({
        'act_demo': {
          'id': 'act_demo',
          'name': '整章测试活动',
          'entryType': 'ACTIVITY',
          'infoUnlockDatas': [
            for (var i = 1; i <= 5; i++)
              {
                'storyCode': 'DM-$i',
                'storyName': '第$i幕',
                'avgTag': '行动前',
                'storyTxt': 'activities/act_demo/level_0$i',
              },
          ],
        },
      });
      final client = MockClient((request) async {
        final url = request.url.toString();
        if (url.contains('story_review_table.json')) {
          return http.Response.bytes(
            utf8.encode(indexJson),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (url.contains('story_variables.json') ||
            url.contains('character.json') ||
            url.contains('background.json')) {
          return http.Response.bytes(
            utf8.encode('{}'),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (url.contains('activities/act_demo/level_0')) {
          return http.Response.bytes(
            utf8.encode('[name="阿米娅"]你好，{@nickname}。'),
            200,
            headers: {'content-type': 'text/plain; charset=utf-8'},
          );
        }
        return http.Response('not found', 404);
      });
      final store = _DesktopAssetStore(client: client);
      addTearDown(store.close);
      final repo = StoryRepository(store);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(light: false),
          home: StoryLauncher(
            repository: repo,
            editorStorage: _MemoryEditorStorage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 进入章节详情页。
      await tester.tap(find.byKey(const ValueKey('chapter-整章测试活动')));
      await tester.pumpAndSettle();

      // 收藏本章并在内部收藏页验证可见。
      await tester.tap(find.byKey(const Key('chapter-favorite-btn')));
      await tester.pumpAndSettle();

      // 验证单篇 cacheEntry 与整章缓存均正常运行。
      await tester.tap(find.byKey(const Key('chapter-cache-all-btn')));
      await tester.pumpAndSettle();
      expect(find.text('缓存整章剧情？'), findsOneWidget);
      await tester.tap(find.text('开始缓存（5 幕）'));
      await tester.runAsync(() async {
        for (
          var i = 0;
          i < 60 && (await repo.cachedStories()).length < 5;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
      await tester.pump();
      expect(await repo.cachedStories(), hasLength(5));
      expect(find.text('整章已缓存'), findsOneWidget);

      // 从顶栏打开内部收藏页（不占主导航 Tab）并验证收藏章节在列。
      await tester.tap(find.byKey(const Key('collections-shortcut-btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('collections-header')), findsOneWidget);
      await tester.tap(find.text('收藏章节 (1)'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('整章测试活动'), findsOneWidget);
      // 推进足够时间让 Toast 计时器自然结束，避免测试退出时残留 pending timer。
      await tester.pump(const Duration(seconds: 5));
    });
  });
}

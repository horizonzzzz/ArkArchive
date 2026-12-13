import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:arknights_story_player/app/cache/cache_page.dart';
import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/character/character_archive_page.dart';
import 'package:arknights_story_player/app/character/character_archive_paths.dart';
import 'package:arknights_story_player/app/character/character_detail_page.dart';
import 'package:arknights_story_player/app/collections/collections_model.dart';
import 'package:arknights_story_player/app/collections/collections_page.dart';
import 'package:arknights_story_player/app/collections/collections_store.dart';
import 'package:arknights_story_player/app/home/story_launcher.dart';
import 'package:arknights_story_player/app/story_index/story_fulltext_panel.dart';
import 'package:arknights_story_player/app/story_index/story_index_format.dart';
import 'package:arknights_story_player/app/story_index/story_line_replay.dart';
import 'package:arknights_story_player/app/story_index/story_search_engine.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_player/data/playback_progress.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/data/story_repository.dart';
import 'package:arknights_story_player/story_player/reader/script_avatar_resolver.dart';
import 'package:arknights_story_player/story_player/reader/script_reader_document.dart';
import 'package:arknights_story_player/story_player/reader/script_reader_view.dart';
import 'package:arknights_story_player/story_player/runtime/playback_checkpoint.dart';
import 'package:arknights_story_player/story_player/runtime/story_audio.dart';
import 'package:arknights_story_player/story_player/runtime/story_video.dart';
import 'package:arknights_story_player/story_player/script.dart';
import 'package:arknights_story_player/story_player/ui/story_player.dart';
import 'package:arknights_story_player/story_player/ui/story_stage.dart';

import '../helpers/memory_cache.dart';

class _FakeCharacterRepository extends CharacterRepository {
  _FakeCharacterRepository(this.index, this.details);
  final CharacterIndex index;
  final Map<String, CharacterDetail> details;

  @override
  Future<CharacterIndex> loadIndex({bool reload = false}) async => index;

  @override
  Future<CharacterDetail> loadDetail(
    CharacterSummary person, {
    bool reload = false,
  }) async => details[person.id]!;
}

class _TestIndexReader implements StoryIndexReader {
  _TestIndexReader(this.metaGz, this.bucketsGz, this.chunksGz);
  final Uint8List metaGz;
  final Map<int, Uint8List> bucketsGz;
  final Map<int, Uint8List> chunksGz;

  @override
  Future<Uint8List> readMetaCompressed() async => metaGz;

  @override
  Future<Uint8List> readPostingBucketCompressed(int bucketId) async =>
      bucketsGz[bucketId]!;

  @override
  Future<Uint8List> readChunkCompressed(int chunkId) async =>
      chunksGz[chunkId]!;
}

class _FakeLauncherRepository extends StoryRepository {
  _FakeLauncherRepository(super.store, this.groups);
  final List<StoryGroup> groups;
  final Set<String> cachedSet = {};

  @override
  Future<List<StoryGroup>> loadLocalIndex() async => groups;

  @override
  Future<List<StoryGroup>> loadIndex() async => groups;

  @override
  Future<List<StoryGroup>> refreshIndex() async => groups;

  @override
  Future<Set<String>> cachedStories() async => {...cachedSet};

  @override
  Future<List<CachedStory>> cachedStoryDetails() async => [
    for (final group in groups)
      for (final entry in group.entries)
        if (cachedSet.contains(entry.path))
          CachedStory(
            entry,
            groupName: group.name,
            groupId: group.id,
            entryType: group.entryType,
          ),
  ];

  @override
  Future<void> deleteCachedStory(StoryEntry entry) async {
    cachedSet.remove(entry.path);
  }
}

PreparedStory _makePreparedStory(AssetStore store, String scriptText) =>
    PreparedStory(
      StoryDocument(title: '测试幕', script: StoryScript.parse(scriptText)),
      MediaCatalog(
        variables: const {},
        characters: const {},
        backgroundPpu: const {},
      ),
      store,
      const [],
    );

Future<StorySearchEngine> _buildTestSearchEngine() async {
  const bucketCount = 4;
  final meta = StoryIndexMeta(
    version: storyIndexFormatVersion,
    bucketCount: bucketCount,
    storiesPerChunk: 24,
    stories: const [
      IndexedStoryMeta(
        storyId: 0,
        path: 'obt/main/level_main_01_beg',
        chapter: '第一章',
        groupType: 'MAINLINE',
        code: '1-1',
        name: '孤岛',
        tag: '行动前',
        scriptHash: 'hash1',
        chunkId: 0,
        lineCount: 3,
      ),
    ],
    speakers: const [
      SpeakerEntry(id: 0, rawName: '阿米娅', personId: 'op:char_002_amiya'),
      SpeakerEntry(id: 1, rawName: '凯尔希', personId: 'op:char_003_kalts'),
    ],
    personStories: const {
      'op:char_002_amiya': [0],
      'op:char_003_kalts': [0],
    },
  );
  const blocks = [
    IndexedStoryBlock(
      storyId: 0,
      lines: [
        IndexedLine(
          commandIndex: 0,
          line: 1,
          type: StoryLineType.dialogue,
          speakerId: 0,
          text: '上一句上下文台词',
        ),
        IndexedLine(
          commandIndex: 1,
          line: 2,
          type: StoryLineType.dialogue,
          speakerId: 1,
          text: '源石技艺正在共振',
        ),
        IndexedLine(
          commandIndex: 2,
          line: 3,
          type: StoryLineType.dialogue,
          speakerId: 0,
          text: '下一句上下文台词',
        ),
      ],
    ),
  ];
  final buckets = <int, Map<String, List<int>>>{
    for (var b = 0; b < bucketCount; b++) b: <String, List<int>>{},
  };
  for (final block in blocks) {
    final tokens = <String>{};
    for (final line in block.lines) {
      tokens.addAll(tokenizeForIndex(line.text));
    }
    for (final token in tokens) {
      final b = postingBucketOf(token, bucketCount);
      buckets[b]!.putIfAbsent(token, () => []).add(block.storyId);
    }
  }
  final reader = _TestIndexReader(
    Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(meta.toJson())))),
    {
      for (final entry in buckets.entries)
        entry.key: Uint8List.fromList(
          gzip.encode(encodePostingBucket(entry.value)),
        ),
    },
    {0: Uint8List.fromList(gzip.encode(encodeStoryChunk(blocks)))},
  );
  return StorySearchEngine.open(reader);
}

void main() {
  group('第三阶段双端右键与长按菜单回归', () {
    testWidgets('剧本阅读模式右键台词可按说话人幕内搜索并从此播放', (tester) async {
      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      final collections = CollectionsStore(store);
      ScriptJumpTarget? jumped;
      final story = _makePreparedStory(
        store,
        '[name="阿米娅"]欢迎回来，博士。\n[name="凯尔希"]请保持冷静。',
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: ScriptReaderView(
            story: story,
            settings: const PlaybackSettings(),
            onSettingsChanged: (_) {},
            onClose: () {},
            onJumpToTheater: (target) async => jumped = target,
            avatarResolver: ScriptAvatarResolver.empty,
            collections: collections,
            chapterName: '序章',
            storyTitle: '苏醒',
            storyPath: 'obt/main/0',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tapAt(
        tester.getCenter(find.text('欢迎回来，博士。')),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.text('从此播放'), findsOneWidget);
      expect(find.text('收藏到摘录本…'), findsOneWidget);
      expect(find.text('生成分享图…'), findsOneWidget);
      expect(find.text('幕内搜索「阿米娅」'), findsOneWidget);

      await tester.tap(find.text('幕内搜索「阿米娅」'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reader-search-input')), findsOneWidget);
      expect(find.text('1 / 1'), findsOneWidget);

      await tester.tapAt(
        tester.getCenter(find.text('请保持冷静。')),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('从此播放'));
      await tester.pumpAndSettle();
      expect(jumped, isNotNull);
      expect(jumped!.commandIndex, 1);
    });

    testWidgets('播放器舞台右键可呼出 HUD 控制菜单且不与长按快进冲突，对话记录行支持右键进入多选', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      final collections = CollectionsStore(store);
      final story = _makePreparedStory(
        store,
        '[name="阿米娅"]第一句台词。\n[name="凯尔希"]第二句台词。\n[name="阿米娅"]第三句台词。',
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(light: true),
          home: StoryPlayer(
            story: story,
            audio: SilentStoryAudio(),
            video: NoopStoryVideo(),
            collections: collections,
            chapterName: '测试章',
            storyTitle: '测试幕',
            storyPath: 'test/player',
          ),
        ),
      );
      await tester.runAsync(() async {
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (find.text('开始播放').evaluate().isEmpty &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });

      await tester.tap(find.text('开始播放'));
      await tester.pump();
      final engine = tester.widget<StoryStage>(find.byType(StoryStage)).engine;
      await engine.advance();
      await engine.advance();
      await tester.pump();

      // 长按舞台仍触发快进，不误弹右键菜单。
      final stageCenter = tester.getCenter(
        find.byKey(const Key('story-stage')),
      );
      final gesture = await tester.startGesture(stageCenter);
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      expect(find.byKey(const Key('fast-forward-speed-panel')), findsOneWidget);
      expect(find.text('剧场控制'), findsNothing);
      await gesture.up();
      await tester.pump();

      // 桌面右键舞台打开深色 HUD 菜单，可执行暂停。
      await tester.tapAt(stageCenter, buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      expect(find.text('剧场控制'), findsOneWidget);
      final pauseText = tester.widget<Text>(find.text('暂停播放'));
      expect(pauseText.style?.color, AkSemantic.hudOverlay.fg);
      await tester.tap(find.text('暂停播放'));
      await tester.pumpAndSettle();
      expect(engine.paused, isTrue);

      // 再次右键进入对话记录，并右键单条记录进入多选。
      await tester.tapAt(stageCenter, buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('查看对话记录'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('dialogue-history-list')), findsOneWidget);

      await tester.tapAt(
        tester.getCenter(find.byKey(const ValueKey('history-row-context-0'))),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.text('多选并选中此句'), findsOneWidget);
      await tester.tap(find.text('多选并选中此句'));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 句'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('收藏摘录页精简卡片底栏按钮，并通过右键菜单编辑/删除与管理收藏章节', (tester) async {
      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      final collections = CollectionsStore(store);
      final quote = await collections.saveQuote(
        storyPath: 'obt/main/0',
        chapterName: '序章',
        storyTitle: '苏醒',
        lines: const [
          QuoteLine(
            commandIndex: 0,
            line: 1,
            type: 'dialogue',
            speaker: '阿米娅',
            text: '博士，抓紧我的手。',
          ),
        ],
        tags: const ['名台词'],
      );
      await collections.toggleChapter(
        const StoryGroup('孤星', [], entryType: 'ACTIVITY', id: 'act25side'),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: CollectionsPage(
              collections: collections,
              store: store,
              groups: const [
                StoryGroup('孤星', [], entryType: 'ACTIVITY', id: 'act25side'),
              ],
              cachedPaths: const {},
              doctorName: '博士',
              onReplayQuote: (_) async {},
              onOpenChapter: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 精简后摘录卡底栏只保留「回放」与「分享图」，不平铺「编辑」「复制」「删除」。
      expect(find.widgetWithText(AkButton, '回放'), findsOneWidget);
      expect(find.widgetWithText(AkButton, '分享图'), findsOneWidget);
      expect(find.widgetWithText(AkButton, '编辑'), findsNothing);
      expect(find.widgetWithText(AkButton, '复制'), findsNothing);
      expect(find.widgetWithText(AkButton, '删除'), findsNothing);

      // 右键摘录出处栏可执行删除。
      await tester.tapAt(
        tester.getCenter(
          find.byKey(ValueKey('quote-header-context-${quote.id}')),
        ),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.text('编辑批注与标签…'), findsOneWidget);
      expect(find.text('删除摘录'), findsOneWidget);
      await tester.tap(find.text('删除摘录'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AkButton, '删除'));
      await tester.pumpAndSettle();
      expect(collections.quotes, isEmpty);

      // 收藏章节行不再展示常驻「取消收藏」按钮，可通过右键取消收藏。
      await tester.tap(find.text('收藏章节 (1)'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('取消收藏'), findsNothing);
      await tester.tapAt(
        tester.getCenter(find.text('孤星')),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消收藏'));
      await tester.pumpAndSettle();
      expect(collections.chapters, isEmpty);
    });

    testWidgets('离线缓存页支持右键一键删除整章缓存、切换剧本阅读与直入多选管理', (tester) async {
      const first = StoryEntry('甲幕', 'a/1');
      const second = StoryEntry('乙幕', 'b/1');
      List<StoryEntry>? deleted;
      StoryEntry? openedEntry;
      StoryOpenMode? openedMode;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: CachePage(
              groups: const [
                StoryGroup('活动甲', [first]),
                StoryGroup('活动乙', [second]),
              ],
              cached: const [first, second],
              jobs: const {},
              onBrowse: () {},
              onRetry: (_) {},
              onOpen: (entry) => openedEntry = entry,
              onOpenWithMode: (entry, mode) {
                openedEntry = entry;
                openedMode = mode;
              },
              onToggleJob: (_) {},
              onRemoveJob: (_) {},
              onDeleteCached: (entries) => deleted = entries,
              deleting: false,
              caching: false,
              done: 0,
              total: 0,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 右键分组一键删除整章缓存。
      await tester.tapAt(
        tester.getCenter(find.byKey(const ValueKey('offline-活动乙'))),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除本章全部缓存（1 幕）'));
      await tester.pumpAndSettle();
      expect(deleted, [second]);

      // 下钻后右键幕次行支持剧本阅读与直入多选管理。
      await tester.tap(find.byKey(const ValueKey('offline-活动甲')));
      await tester.pumpAndSettle();
      await tester.tapAt(
        tester.getCenter(find.byKey(const ValueKey('offline-entry-a/1'))),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('剧本阅读'));
      await tester.pumpAndSettle();
      expect(openedEntry, first);
      expect(openedMode, StoryOpenMode.script);

      await tester.tapAt(
        tester.getCenter(find.byKey(const ValueKey('offline-entry-a/1'))),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('多选管理'));
      await tester.pumpAndSettle();
      expect(find.text('删除选中 (1)'), findsOneWidget);
    });

    testWidgets('全文检索命中行支持右键按说话人筛选，上下文抽屉支持右键任意相邻句回放', (tester) async {
      final engine = await _buildTestSearchEngine();
      StoryLineReplayTarget? replayed;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: StoryFulltextPanel(
              query: '源石',
              engine: engine,
              onQuerySuggestionTap: (_) {},
              onReplay: (target) async => replayed = target,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 右键命中行按说话人筛选。
      await tester.tapAt(
        tester.getCenter(
          find.byKey(const ValueKey('fulltext-hit-context-0-1')),
        ),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.text('从此处回放'), findsOneWidget);
      expect(find.text('按说话人「凯尔希」筛选'), findsOneWidget);
      await tester.tap(find.text('按说话人「凯尔希」筛选'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<AkInput>(find.byKey(const Key('fulltext-speaker-filter')))
            .controller
            ?.text,
        '凯尔希',
      );

      // 打开上下文抽屉，右键相邻第 0 句触发「从这一句回放」。
      await tester.tap(find.byKey(const ValueKey('fulltext-hit-context-0-1')));
      await tester.pumpAndSettle();
      await tester.tapAt(
        tester.getCenter(find.byKey(const ValueKey('context-line-menu-0'))),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('从这一句回放'));
      await tester.pumpAndSettle();
      expect(replayed, isNotNull);
      expect(replayed!.commandIndex, 0);
      expect(replayed!.rawSpeaker, '阿米娅');
    });

    testWidgets('人物档案卡片右键可快捷收藏与按同阵营筛选，详情出场片段支持右键回放', (tester) async {
      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      final collections = CollectionsStore(store);
      final index = CharacterIndex.fromJson({
        'schema': 1,
        'version': 'test',
        'coverage': {'complete': true},
        'stories': {
          'obt/main/0': {
            'chapter': '序章',
            'code': '0-1',
            'name': '黑暗时代',
            'tag': '行动前',
            'scriptHash': 'h0',
            'order': 1,
          },
        },
        'people': [
          {
            'id': 'op:char_002_amiya',
            'kind': 'operator',
            'name': '阿米娅',
            'faction': '罗德岛',
            'storyCount': 1,
            'lineCount': 2,
            'firstStory': 'obt/main/0',
            'detailFile': characterDetailFilename('op:char_002_amiya'),
            'forms': [
              {
                'id': 'char_002_amiya',
                'name': '阿米娅',
                'profession': '术师',
                'rarity': 5,
              },
            ],
          },
          {
            'id': 'op:char_010_chen',
            'kind': 'operator',
            'name': '陈',
            'faction': '龙门',
            'storyCount': 1,
            'lineCount': 1,
            'firstStory': 'obt/main/0',
            'detailFile': characterDetailFilename('op:char_010_chen'),
            'forms': [
              {
                'id': 'char_010_chen',
                'name': '陈',
                'profession': '近卫',
                'rarity': 6,
              },
            ],
          },
        ],
      });
      final details = {
        'op:char_002_amiya': CharacterDetail.fromJson({
          'id': 'op:char_002_amiya',
          'profile': const [],
          'artCandidates': const [],
          'appearances': [
            {
              'story': 'obt/main/0',
              'lineCount': 1,
              'snippets': [
                {
                  'commandIndex': 3,
                  'line': 4,
                  'speaker': '阿米娅',
                  'text': '博士，你终于醒了。',
                },
              ],
            },
          ],
        }),
      };
      final repo = _FakeCharacterRepository(index, details);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: CharacterArchivePage(
              store: store,
              collections: collections,
              repository: repo,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 右键阿米娅卡片直接收藏，无需进入详情页。
      await tester.tapAt(
        tester.getCenter(
          find.byKey(
            const ValueKey('character-card-context-op:char_002_amiya'),
          ),
        ),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('收藏人物'));
      await tester.pumpAndSettle();
      expect(collections.isCharacterFavorited('op:char_002_amiya'), isTrue);

      // 右键按同阵营筛选，列表仅保留罗德岛人物。
      await tester.tapAt(
        tester.getCenter(
          find.byKey(
            const ValueKey('character-card-context-op:char_002_amiya'),
          ),
        ),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('按阵营「罗德岛」筛选'));
      await tester.pumpAndSettle();
      expect(find.text('阿米娅'), findsOneWidget);
      expect(find.text('陈'), findsNothing);

      // 详情页出场片段右键触发回放。
      CharacterSnippet? replayedSnippet;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: CharacterDetailPage(
            person: index.people.first,
            index: index,
            repository: repo,
            store: store,
            collections: collections,
            onReplay: (story, snippet) async => replayedSnippet = snippet,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('出场'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('序章'));
      await tester.pumpAndSettle();
      await tester.tapAt(
        tester.getCenter(find.text('阿米娅').last),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('回放此处').last);
      await tester.pumpAndSettle();
      expect(replayedSnippet?.commandIndex, 3);
    });

    testWidgets('剧情馆章节卡与幕次行支持右键菜单（清除进度与删除单幕缓存）', (tester) async {
      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      const entry = StoryEntry(
        '0-1 黑暗时代 行动前',
        'obt/main/0',
        code: '0-1',
        name: '黑暗时代',
        tag: '行动前',
      );
      const group = StoryGroup(
        '序章',
        [entry],
        id: 'main_0',
        entryType: 'MAINLINE',
      );
      final repo = _FakeLauncherRepository(store, const [group])
        ..cachedSet.add(entry.path);
      await store.setPlaybackProgress(
        PlaybackProgress(
          path: entry.path,
          scriptHash: PlaybackProgress.fingerprint(StoryScript.parse('测试正文')),
          checkpoint: PlaybackCheckpoint(cursor: 1, trace: const [0]),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: StoryLauncher(repository: repo),
        ),
      );
      await tester.pumpAndSettle();

      // 右键章节卡片进入章节。
      await tester.tapAt(
        tester.getCenter(find.byKey(const ValueKey('chapter-序章'))),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.text('删除本章缓存（1 幕）'), findsOneWidget);
      await tester.tap(find.text('进入章节'));
      await tester.pumpAndSettle();

      // 幕次行不再有重复的独立播放按钮，且右键可清除观看进度。
      expect(find.byTooltip('播放 ${entry.title}'), findsNothing);
      expect(find.byKey(ValueKey('continue-${entry.path}')), findsOneWidget);
      await tester.tapAt(
        tester.getCenter(find.byKey(ValueKey(entry.path))),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.text('剧场播放'), findsOneWidget);
      expect(find.text('剧本阅读'), findsOneWidget);
      expect(find.text('删除此幕缓存'), findsOneWidget);
      await tester.tap(find.text('清除观看进度'));
      await tester.pumpAndSettle();
      expect(store.getPlaybackProgress(entry.path), isNull);
      expect(find.byKey(ValueKey('continue-${entry.path}')), findsNothing);
    });
  });
}

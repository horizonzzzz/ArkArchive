import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/story_index/story_fulltext_panel.dart';
import 'package:arknights_story_player/app/story_index/story_index_format.dart';
import 'package:arknights_story_player/app/story_index/story_line_replay.dart';
import 'package:arknights_story_player/app/story_index/story_search_engine.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';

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

Future<StorySearchEngine> _createTestEngine() {
  const bucketCount = 4;
  final meta = StoryIndexMeta(
    version: storyIndexFormatVersion,
    bucketCount: bucketCount,
    storiesPerChunk: 24,
    stories: const [
      IndexedStoryMeta(
        storyId: 0,
        path: 'activities/act_bb/level_bb_01_beg',
        groupType: 'ACTIVITY',
        chapter: '巴别塔',
        code: 'BB-1',
        name: '回响',
        tag: '行动前',
        scriptHash: 'hash-bb1',
        chunkId: 0,
        lineCount: 3,
      ),
    ],
    speakers: const [
      SpeakerEntry(id: 0, rawName: '凯尔希', personId: 'op:char_003_kalts'),
      SpeakerEntry(id: 1, rawName: '特蕾西娅', personId: 'npc:theresia'),
    ],
    personStories: const {
      'op:char_003_kalts': [0],
      'npc:theresia': [0],
    },
  );
  final blocks = const [
    IndexedStoryBlock(
      storyId: 0,
      lines: [
        IndexedLine(
          commandIndex: 0,
          line: 1,
          type: StoryLineType.dialogue,
          speakerId: 1,
          text: '欢迎回到卡兹戴尔。',
        ),
        IndexedLine(
          commandIndex: 2,
          line: 4,
          type: StoryLineType.dialogue,
          speakerId: 0,
          text: '巴别塔的使命远未结束。',
        ),
        IndexedLine(
          commandIndex: 4,
          line: 6,
          type: StoryLineType.narration,
          speakerId: -1,
          text: '夜风掠过高塔。',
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
  testWidgets('StoryFulltextPanel 展示引导、检索结果、上下文抽屉并触发回放', (tester) async {
    StoryLineReplayTarget? replayed;
    var query = '';
    late StateSetter outerSetState;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(light: true),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              outerSetState = setState;
              return StoryFulltextPanel(
                query: query,
                engineLoader: _createTestEngine,
                onQuerySuggestionTap: (value) => setState(() => query = value),
                onReplay: (target) async => replayed = target,
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 空输入时展示引导与已索引幕数
    expect(find.text('全量剧情台词检索'), findsOneWidget);
    expect(find.text('已索引 1 幕'), findsOneWidget);

    // 点击示例词触发检索
    await tester.tap(find.text('巴别塔'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(find.text('BB-1 回响 行动前'), findsOneWidget);
    expect(find.text('命中 1 句'), findsOneWidget);
    expect(find.text('凯尔希'), findsOneWidget);
    // 内联 ±1 句上下文直接渲染在命中行附近
    expect(find.text('…特蕾西娅：欢迎回到卡兹戴尔。'), findsOneWidget);
    expect(find.text('…夜风掠过高塔。'), findsOneWidget);

    // 点击命中句弹出上下文抽屉
    await tester.tap(find.text('第 4 行'));
    await tester.pumpAndSettle();

    expect(find.text('欢迎回到卡兹戴尔。'), findsOneWidget);
    expect(find.text('夜风掠过高塔。'), findsOneWidget);
    expect(find.byKey(const Key('context-replay-here')), findsOneWidget);

    // 点击「从此处回放」回调正确的定位信息
    await tester.tap(find.byKey(const Key('context-replay-here')));
    await tester.pumpAndSettle();

    expect(replayed, isNotNull);
    expect(replayed!.storyPath, 'activities/act_bb/level_bb_01_beg');
    expect(replayed!.commandIndex, 2);
    expect(replayed!.rawSpeaker, '凯尔希');

    // 单字无筛选显示提示
    outerSetState(() => query = '风');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.textContaining('至少 2 个汉字'), findsOneWidget);
  });

  testWidgets('StoryFulltextPanel 支持人物限定直接列出全部台词并可取消限定', (tester) async {
    String? personId = 'op:char_003_kalts';
    String? personName = '凯尔希';

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(light: true),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              return StoryFulltextPanel(
                query: '',
                personId: personId,
                personName: personName,
                onClearPerson: () => setState(() {
                  personId = null;
                  personName = null;
                }),
                engineLoader: _createTestEngine,
                onQuerySuggestionTap: (_) {},
                onReplay: (_) async {},
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('限定人物：凯尔希'), findsOneWidget);
    expect(find.text('按剧情顺序'), findsOneWidget);
    expect(find.text('BB-1 回响 行动前'), findsOneWidget);
    expect(find.text('命中 1 句'), findsOneWidget);

    await tester.tap(find.byKey(const Key('fulltext-clear-person')));
    await tester.pumpAndSettle();

    expect(find.text('限定人物：凯尔希'), findsNothing);
    expect(find.text('按相关度'), findsOneWidget);
    expect(find.text('全量剧情台词检索'), findsOneWidget);
  });

  test('StorySearchEngine.search 支持取消令牌提前中断', () async {
    final engine = await _createTestEngine();
    final token = StorySearchCancelToken()..cancel();
    final result = await engine.search(
      const StorySearchQuery(rawQuery: '巴别塔'),
      cancelToken: token,
    );
    expect(result.cancelled, isTrue);
    expect(result.groups, isEmpty);
  });

  testWidgets('StoryFulltextPanel 本地切片翻页零重搜，并展示幕内截断提示与窄屏折叠筛选', (tester) async {
    const storyCount = 35;
    const bucketCount = 4;
    var chunkReads = 0;

    final stories = <IndexedStoryMeta>[
      for (var i = 0; i < storyCount; i++)
        IndexedStoryMeta(
          storyId: i,
          path: 'main/story_$i',
          groupType: 'MAINLINE',
          chapter: '第 $i 章',
          code: 'M-$i',
          name: '测试幕 $i',
          tag: '',
          scriptHash: 'hash-$i',
          chunkId: 0,
          lineCount: i == 0 ? 25 : 1,
        ),
    ];
    final blocks = <IndexedStoryBlock>[
      for (var i = 0; i < storyCount; i++)
        IndexedStoryBlock(
          storyId: i,
          lines: [
            for (var j = 0; j < (i == 0 ? 25 : 1); j++)
              IndexedLine(
                commandIndex: j,
                line: j + 1,
                type: StoryLineType.dialogue,
                speakerId: 0,
                text: '源石技艺测试句 $i-$j',
              ),
          ],
        ),
    ];
    final meta = StoryIndexMeta(
      version: storyIndexFormatVersion,
      bucketCount: bucketCount,
      storiesPerChunk: 40,
      stories: stories,
      speakers: const [
        SpeakerEntry(id: 0, rawName: '凯尔希', personId: 'op:char_003_kalts'),
      ],
      personStories: {
        'op:char_003_kalts': [for (var i = 0; i < storyCount; i++) i],
      },
    );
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
    final countingReader = _CountingIndexReader(
      Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(meta.toJson())))),
      {
        for (final entry in buckets.entries)
          entry.key: Uint8List.fromList(
            gzip.encode(encodePostingBucket(entry.value)),
          ),
      },
      {0: Uint8List.fromList(gzip.encode(encodeStoryChunk(blocks)))},
      onChunkRead: () => chunkReads++,
    );

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(light: true),
        home: Scaffold(
          body: StoryFulltextPanel(
            query: '源石技艺',
            engineLoader: () => StorySearchEngine.open(countingReader),
            onQuerySuggestionTap: (_) {},
            onReplay: (_) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 窄屏默认折叠筛选栏，点击筛选按钮展开
    expect(find.byKey(const Key('fulltext-filter-toggle')), findsOneWidget);
    expect(find.byKey(const Key('fulltext-speaker-filter')), findsNothing);
    await tester.tap(find.byKey(const Key('fulltext-filter-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fulltext-speaker-filter')), findsOneWidget);
    await tester.tap(find.byKey(const Key('fulltext-filter-toggle')));
    await tester.pumpAndSettle();

    // 展开第 0 幕（25 句命中，上限 20 句）应看到截断提示
    await tester.tap(find.text('展开本幕其余 17 条命中'));
    await tester.pumpAndSettle();
    expect(find.text('仅显示前 20 句命中（本幕共 25 句）'), findsOneWidget);

    // 滚动到底部，点击加载更多幕次（本地切片，不触发额外 chunk 读取）
    final readsBeforeLoadMore = chunkReads;
    await tester.scrollUntilVisible(
      find.byKey(const Key('fulltext-load-more')),
      500,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('加载更多幕次（已显示 30 / 35）'), findsOneWidget);
    await tester.tap(find.byKey(const Key('fulltext-load-more')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fulltext-load-more')), findsNothing);
    expect(chunkReads, readsBeforeLoadMore);
  });
}

class _CountingIndexReader extends _TestIndexReader {
  _CountingIndexReader(
    super.metaGz,
    super.bucketsGz,
    super.chunksGz, {
    required this.onChunkRead,
  });

  final VoidCallback onChunkRead;

  @override
  Future<Uint8List> readChunkCompressed(int chunkId) {
    onChunkRead();
    return super.readChunkCompressed(chunkId);
  }
}

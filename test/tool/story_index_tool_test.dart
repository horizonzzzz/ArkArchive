import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:arknights_story_player/app/story_index/story_index_format.dart';
import 'package:arknights_story_player/app/story_index/story_line_replay.dart';
import 'package:arknights_story_player/app/story_index/story_search_engine.dart';
import 'package:arknights_story_player/story_player/data/story_repository.dart';
import 'package:arknights_story_player/story_player/script.dart';

import '../../tool/story_index/build.dart';

class _MemoryStoryIndexReader implements StoryIndexReader {
  _MemoryStoryIndexReader({
    required this.metaGz,
    required this.bucketsGz,
    required this.chunksGz,
  });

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

void main() {
  test('cleanStoryText 去除富文本标签并规范化空白', () {
    expect(
      cleanStoryText('  <color=#FF0000>源石</color>\\n  <i>技艺</i>  '),
      '源石 技艺',
    );
    expect(cleanStoryText(''), '');
  });

  test('normalizeForSearch 保持纯中文零修改并转换全角与大写', () {
    const plain = '罗德岛制药公司';
    expect(identical(normalizeForSearch(plain), plain), isTrue);
    expect(normalizeForSearch('ＰＲＴＳ　Alpha-1'), 'prts alpha-1');
  });

  test('tokenizeForIndex 正确切分 CJK Bigram 与 ASCII 词元', () {
    expect(
      tokenizeForIndex('巴别塔的PRTS与W'),
      equals({'巴别', '别塔', '塔的', 'prts', 'w'}),
    );
    expect(tokenizeForIndex('死'), isEmpty);
  });

  test('ParsedTerms 解析普通词、双引号短语与排除词', () {
    final parsed = ParsedTerms.parse('凯尔希 "我不能死在这里" -源石技艺');
    expect(parsed.includes, ['凯尔希', '我不能死在这里']);
    expect(parsed.excludes, ['源石技艺']);
  });

  test('文本分片与倒排桶二进制编解码往返一致', () {
    final blocks = [
      const IndexedStoryBlock(
        storyId: 3,
        lines: [
          IndexedLine(
            commandIndex: 2,
            line: 5,
            type: StoryLineType.dialogue,
            speakerId: 1,
            text: '欢迎回到罗德岛。',
          ),
          IndexedLine(
            commandIndex: 6,
            line: 10,
            type: StoryLineType.narration,
            speakerId: -1,
            text: '走廊陷入沉默。',
          ),
        ],
      ),
    ];
    final decodedBlocks = decodeStoryChunk(encodeStoryChunk(blocks));
    expect(decodedBlocks.keys, [3]);
    final lines = decodedBlocks[3]!.lines;
    expect(lines.length, 2);
    expect(lines[0].commandIndex, 2);
    expect(lines[0].line, 5);
    expect(lines[0].type, StoryLineType.dialogue);
    expect(lines[0].speakerId, 1);
    expect(lines[0].text, '欢迎回到罗德岛。');
    expect(lines[1].commandIndex, 6);
    expect(lines[1].line, 10);
    expect(lines[1].type, StoryLineType.narration);
    expect(lines[1].speakerId, -1);

    final postings = {
      '巴别': [0, 3, 15, 200],
      'prts': [1, 2],
    };
    final decodedPostings = decodePostingBucket(encodePostingBucket(postings));
    expect(decodedPostings, postings);
  });

  test('extractIndexableLines 提取对白、旁白、选项、字幕与贴纸', () {
    final script = StoryScript.parse('''
// 注释
[name="阿米娅"]博士，你醒了。
走廊一片漆黑。
[Decision(options="我是谁？;这里是哪里？", values="1;2")]
[Subtitle(text="<i>切尔诺伯格</i>")]
[Sticker(text="紧急状态")]
''');
    final lines = extractIndexableLines(script);
    expect(lines.length, 6);
    expect(lines[0].type, StoryLineType.dialogue);
    expect(lines[0].speaker, '阿米娅');
    expect(lines[1].type, StoryLineType.narration);
    expect(lines[2].type, StoryLineType.decision);
    expect(lines[2].text, '我是谁？');
    expect(lines[3].type, StoryLineType.decision);
    expect(lines[3].text, '这里是哪里？');
    expect(lines[4].type, StoryLineType.subtitle);
    expect(lines[4].text, '切尔诺伯格');
    expect(lines[5].type, StoryLineType.sticker);
    expect(lines[5].text, '紧急状态');
  });

  test('StorySearchEngine 端到端检索支持短语、排除、人物筛选与单字兜底', () async {
    const bucketCount = 4;
    final speakers = [
      const SpeakerEntry(id: 0, rawName: '阿米娅', personId: 'op:char_002_amiya'),
      const SpeakerEntry(id: 1, rawName: '凯尔希', personId: 'op:char_003_kalts'),
    ];
    final stories = [
      const IndexedStoryMeta(
        storyId: 0,
        path: 'obt/main/level_main_00-01_beg',
        groupType: 'MAINLINE',
        chapter: '黑暗时代·上',
        code: '0-1',
        name: '坍塌',
        tag: '行动前',
        scriptHash: 'h0',
        chunkId: 0,
        lineCount: 3,
      ),
      const IndexedStoryMeta(
        storyId: 1,
        path: 'activities/act1/level_act1_01_beg',
        groupType: 'ACTIVITY',
        chapter: '巴别塔',
        code: 'BB-1',
        name: '回响',
        tag: '行动前',
        scriptHash: 'h1',
        chunkId: 0,
        lineCount: 2,
      ),
    ];

    final blocks = [
      const IndexedStoryBlock(
        storyId: 0,
        lines: [
          IndexedLine(
            commandIndex: 0,
            line: 1,
            type: StoryLineType.dialogue,
            speakerId: 0,
            text: '博士，抓紧我的手！',
          ),
          IndexedLine(
            commandIndex: 1,
            line: 2,
            type: StoryLineType.dialogue,
            speakerId: 1,
            text: '源石技艺正在失控。',
          ),
          IndexedLine(
            commandIndex: 2,
            line: 3,
            type: StoryLineType.decision,
            speakerId: -1,
            text: '同意撤离',
          ),
        ],
      ),
      const IndexedStoryBlock(
        storyId: 1,
        lines: [
          IndexedLine(
            commandIndex: 0,
            line: 1,
            type: StoryLineType.dialogue,
            speakerId: 1,
            text: '巴别塔的源石研究绝不能停止。',
          ),
          IndexedLine(
            commandIndex: 1,
            line: 2,
            type: StoryLineType.narration,
            speakerId: -1,
            text: '远处的钟声响起。',
          ),
        ],
      ),
    ];

    final postingsByBucket = <int, Map<String, List<int>>>{
      for (var b = 0; b < bucketCount; b++) b: <String, List<int>>{},
    };
    for (final block in blocks) {
      final tokens = <String>{};
      for (final line in block.lines) {
        tokens.addAll(tokenizeForIndex(line.text));
      }
      for (final token in tokens) {
        final b = postingBucketOf(token, bucketCount);
        postingsByBucket[b]!.putIfAbsent(token, () => []).add(block.storyId);
      }
    }

    final meta = StoryIndexMeta(
      version: storyIndexFormatVersion,
      bucketCount: bucketCount,
      storiesPerChunk: 24,
      stories: stories,
      speakers: speakers,
      personStories: const {
        'op:char_002_amiya': [0],
        'op:char_003_kalts': [0, 1],
      },
    );

    final reader = _MemoryStoryIndexReader(
      metaGz: Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(meta.toJson())))),
      bucketsGz: {
        for (final entry in postingsByBucket.entries)
          entry.key: Uint8List.fromList(gzip.encode(encodePostingBucket(entry.value))),
      },
      chunksGz: {
        0: Uint8List.fromList(gzip.encode(encodeStoryChunk(blocks))),
      },
    );

    final engine = await StorySearchEngine.open(reader);

    // 1. 排除词测试：搜「源石 -源石技艺」只命中 story 1
    final excluded = await engine.search(
      const StorySearchQuery(rawQuery: '源石 -源石技艺'),
    );
    expect(excluded.groups.length, 1);
    expect(excluded.groups.first.story.storyId, 1);
    expect(excluded.groups.first.hits.first.rawSpeaker, '凯尔希');
    expect(excluded.groups.first.hits.first.contextAfter.length, 1);

    // 2. 人物筛选 + 关键词：阿米娅只命中 story 0
    final byPerson = await engine.search(
      const StorySearchQuery(rawQuery: '博士', personId: 'op:char_002_amiya'),
    );
    expect(byPerson.groups.length, 1);
    expect(byPerson.groups.first.story.storyId, 0);

    // 3. 文本类型筛选：仅选项
    final decisions = await engine.search(
      const StorySearchQuery(
        rawQuery: '撤离',
        lineTypes: {StoryLineType.decision},
      ),
    );
    expect(decisions.groups.length, 1);
    expect(decisions.groups.first.hits.first.line.type, StoryLineType.decision);

    // 4. 单字无筛选返回提示；指定人物后允许单字检索
    final singleCharNoFilter = await engine.search(
      const StorySearchQuery(rawQuery: '手'),
    );
    expect(singleCharNoFilter.groups, isEmpty);
    expect(singleCharNoFilter.diagnostics.notice, isNotNull);

    final singleCharWithPerson = await engine.search(
      const StorySearchQuery(rawQuery: '手', personId: 'op:char_002_amiya'),
    );
    expect(singleCharWithPerson.groups.length, 1);
    expect(singleCharWithPerson.groups.first.hits.first.line.text, contains('手'));
  });

  test('locateStoryLineReplay 支持对白、选项、字幕与脚本变化重定位', () {
    final script = StoryScript.parse('''
[name="阿米娅"]<color=#fff>博士</color>，准备好了吗？
[Decision(options="准备好了;再等一下", values="1;2")]
[Subtitle(text="<i>切尔诺伯格</i>")]
''');
    final doc = StoryDocument(
      title: '测试',
      script: script,
      sourceHash: 'hash-v1',
    );

    // 1. 哈希一致直接定位对白（清洗富文本后比对）
    final dialogueLoc = locateStoryLineReplay(
      doc,
      const StoryLineReplayTarget(
        storyPath: 'p',
        storyTitle: 't',
        scriptHash: 'hash-v1',
        commandIndex: 0,
        line: 1,
        type: StoryLineType.dialogue,
        rawSpeaker: '阿米娅',
        text: '博士，准备好了吗？',
      ),
    );
    expect(dialogueLoc.commandIndex, 0);

    // 2. 选项定位
    final decisionLoc = locateStoryLineReplay(
      doc,
      const StoryLineReplayTarget(
        storyPath: 'p',
        storyTitle: 't',
        scriptHash: 'hash-v1',
        commandIndex: 1,
        line: 2,
        type: StoryLineType.decision,
        rawSpeaker: '',
        text: '再等一下',
      ),
    );
    expect(decisionLoc.commandIndex, 1);

    // 3. 哈希变化但内容唯一，自动重定位字幕
    final relocated = locateStoryLineReplay(
      doc,
      const StoryLineReplayTarget(
        storyPath: 'p',
        storyTitle: 't',
        scriptHash: 'old-hash',
        commandIndex: 99,
        line: 99,
        type: StoryLineType.subtitle,
        rawSpeaker: '',
        text: '切尔诺伯格',
      ),
    );
    expect(relocated.commandIndex, 2);
    expect(relocated.notice, contains('重新定位'));
  });
}

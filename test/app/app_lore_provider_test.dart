import 'dart:io';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/character/character_archive_paths.dart';
import 'package:arknights_story_player/app/story_index/app_lore_provider.dart';
import 'package:arknights_story_player/app/story_index/story_index_format.dart';
import 'package:arknights_story_player/app/story_index/story_search_engine.dart';
import 'package:arknights_story_player/story_editor/agent/editor_lore_provider.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/story_repository.dart';

import '../helpers/memory_cache.dart';

const _script0 = '''
[background(image="bg_room")]
[playmusic(key="bgm_theme")]
[charslot(slot="l", name="char_002_amiya")]
[charslot(slot="r", name="char_003_kalts", focus="l")]
[blocker(a=0.5, r=0.2, g=0.4, b=0.6)]
[cameraeffect(effect="Grayscale", keep=true, amount=1)]
[emojieffect(name="x")]
[name="阿米娅"]欢迎回到罗德岛。
[character(name="旧立绘", name2="旧立绘二", focus=1)]
[name="凯尔希"]巴别塔的使命远未结束。
[name=""]夜风掠过高塔。
[emojieffect(name="x")]
''';

const _script1 = '''
[name="凯尔希"]其他台词。
[name="阿米娅"]重复台词。
[name="凯尔希"]唯一台词。
[name="阿米娅"]重复台词。
[delay(time=0)]
''';

const _path0 = 'main/one';
const _path1 = 'activities/act_bb/level_bb_02_end';

class _MemoryIndexReader implements StoryIndexReader {
  _MemoryIndexReader(this._metaGz, this._bucketsGz, this._chunksGz);

  final Uint8List _metaGz;
  final Map<int, Uint8List> _bucketsGz;
  final Map<int, Uint8List> _chunksGz;

  @override
  Future<Uint8List> readMetaCompressed() async => _metaGz;

  @override
  Future<Uint8List> readPostingBucketCompressed(int bucketId) async =>
      _bucketsGz[bucketId]!;

  @override
  Future<Uint8List> readChunkCompressed(int chunkId) async =>
      _chunksGz[chunkId]!;
}

Future<StorySearchEngine> _buildEngine() async {
  const bucketCount = 4;
  final meta = StoryIndexMeta(
    version: storyIndexFormatVersion,
    bucketCount: bucketCount,
    storiesPerChunk: 24,
    stories: [
      IndexedStoryMeta(
        storyId: 0,
        path: _path0,
        groupType: 'MAIN',
        chapter: '测试篇章',
        code: '0-1',
        name: '初见',
        tag: '行动前',
        scriptHash: sha256.convert(utf8.encode(_script0)).toString(),
        chunkId: 0,
        lineCount: 3,
      ),
      const IndexedStoryMeta(
        storyId: 1,
        path: _path1,
        groupType: 'ACTIVITY',
        chapter: '巴别塔',
        code: 'BB-2',
        name: '回响',
        tag: '行动后',
        scriptHash: 'stale-hash',
        chunkId: 0,
        lineCount: 4,
      ),
    ],
    speakers: const [
      SpeakerEntry(id: 0, rawName: '阿米娅', personId: 'op:char_002_amiya'),
      SpeakerEntry(id: 1, rawName: '凯尔希', personId: 'op:char_003_kalts'),
    ],
    personStories: const {
      'op:char_002_amiya': [0],
      'op:char_003_kalts': [0, 1],
    },
  );
  final blocks = [
    const IndexedStoryBlock(
      storyId: 0,
      lines: [
        IndexedLine(
          commandIndex: 7,
          line: 8,
          type: StoryLineType.dialogue,
          speakerId: 0,
          text: '欢迎回到罗德岛。',
        ),
        IndexedLine(
          commandIndex: 9,
          line: 10,
          type: StoryLineType.dialogue,
          speakerId: 1,
          text: '巴别塔的使命远未结束。',
        ),
        IndexedLine(
          commandIndex: 10,
          line: 11,
          type: StoryLineType.narration,
          speakerId: -1,
          text: '夜风掠过高塔。',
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
          text: '其他台词。',
        ),
        IndexedLine(
          commandIndex: 0,
          line: 2,
          type: StoryLineType.dialogue,
          speakerId: 0,
          text: '重复台词。',
        ),
        IndexedLine(
          commandIndex: 1,
          line: 3,
          type: StoryLineType.dialogue,
          speakerId: 1,
          text: '唯一台词。',
        ),
        IndexedLine(
          commandIndex: 1,
          line: 99,
          type: StoryLineType.dialogue,
          speakerId: 0,
          text: '重复台词。',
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
      buckets[postingBucketOf(token, bucketCount)]!
          .putIfAbsent(token, () => [])
          .add(block.storyId);
    }
  }
  final reader = _MemoryIndexReader(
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

Map<String, String> _characterFiles() {
  final amiyaFile = characterDetailFilename('op:char_002_amiya');
  final friendFile = characterDetailFilename('npc:friend');
  final index = {
    'schema': 1,
    'version': 'fixture-v1',
    'generatedAt': '2026-11-10T00:00:00Z',
    'coverage': {'complete': true},
    'people': [
      {
        'id': 'op:char_002_amiya',
        'name': '阿米娅',
        'kind': 'operator',
        'appellation': '罗德岛的领导者',
        'aliases': ['奇美拉', '阿米娅A', '阿米娅B', '阿米娅C', '阿米娅D', '阿米娅E', '阿米娅F'],
        'faction': '罗德岛',
        'class': '术师',
        'rarity': 5,
        'forms': [
          {'id': 'amiya_1', 'label': '阿米娅', 'class': '术师', 'rarity': 5},
          {'id': 'amiya_2', 'label': '阿米娅·新', 'class': '医疗', 'rarity': 6},
        ],
        'thumbnailUrl': 'https://example.invalid/thumb.png',
        'portraitUrl': 'https://example.invalid/portrait.png',
        'firstStory': _path0,
        'storyCount': 2,
        'lineCount': 20,
        'detailFile': amiyaFile,
      },
      {
        'id': 'npc:friend',
        'name': '友人',
        'kind': 'npc',
        'appellation': '',
        'aliases': <String>[],
        'faction': '罗德岛',
        'class': '',
        'rarity': 0,
        'forms': <Map<String, Object?>>[],
        'firstStory': _path0,
        'storyCount': 1,
        'lineCount': 4,
        'detailFile': friendFile,
      },
    ],
    'stories': {
      _path0: {
        'chapter': '测试篇章',
        'code': '0-1',
        'name': '初见',
        'tag': '行动前',
        'scriptHash': 'hash',
        'order': 0,
      },
      _path1: {
        'chapter': '巴别塔',
        'code': 'BB-2',
        'name': '回响',
        'tag': '行动后',
        'scriptHash': 'stale-hash',
        'order': 1,
      },
    },
  };
  final amiyaDetail = {
    'id': 'op:char_002_amiya',
    'profile': [
      {
        'title': '基础档案',
        'text': '档案正文一',
        'formId': 'amiya_1',
        'formIds': ['amiya_1'],
      },
      {'title': '晋升记录', 'text': '档案正文二'},
    ],
    'artCandidates': [
      {
        'url': 'https://example.invalid/art.png',
        'kind': 'elite2',
        'formId': 'amiya_1',
        'verified': true,
      },
    ],
    'appearances': [
      {
        'story': _path0,
        'lineCount': 20,
        'snippets': [
          {'commandIndex': 3, 'line': 5, 'speaker': '阿米娅', 'text': '剧情秘密对白'},
        ],
      },
      {
        'story': _path1,
        'lineCount': 12,
        'snippets': [
          {'commandIndex': 2, 'line': 4, 'speaker': '凯尔希', 'text': '回响尾声'},
        ],
      },
      {'story': _path0, 'lineCount': 7, 'snippets': <Map<String, Object?>>[]},
    ],
  };
  final friendDetail = {
    'id': 'npc:friend',
    'profile': <Map<String, Object?>>[],
    'artCandidates': <Map<String, Object?>>[],
    'appearances': <Map<String, Object?>>[],
  };
  return {
    'assets/characters/index.json': jsonEncode(index),
    'assets/characters/details/$amiyaFile': jsonEncode(amiyaDetail),
    'assets/characters/details/$friendFile': jsonEncode(friendDetail),
  };
}

class _FakeCharacterBundle extends CachingAssetBundle {
  _FakeCharacterBundle() : _files = _characterFiles();

  final Map<String, String> _files;
  int loads = 0;

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    loads++;
    final value = _files[key];
    if (value == null) throw StateError('缺少测试资源：$key');
    return value;
  }

  @override
  Future<ByteData> load(String key) async {
    final text = await loadString(key);
    return ByteData.sublistView(Uint8List.fromList(utf8.encode(text)));
  }
}

CharacterRepository _characters() {
  return CharacterRepository(bundle: _FakeCharacterBundle());
}

StoryRepository _stubRepository() {
  final store = AssetStore(
    client: MockClient((_) async => http.Response('', 404)),
    cache: MemoryCache(),
  );
  return StoryRepository(store);
}

AppLoreProvider _makeProvider({
  required Future<StorySearchEngine> Function() engineLoader,
  CharacterRepository? characters,
  StoryRepository? stories,
  int maxCachedRawScripts = 8,
  Duration rawDownloadTimeout = const Duration(seconds: 15),
}) {
  return AppLoreProvider(
    storyEngineLoader: engineLoader,
    characterRepository: characters ?? _characters(),
    storyRepository: stories ?? _stubRepository(),
    maxCachedRawScripts: maxCachedRawScripts,
    rawDownloadTimeout: rawDownloadTimeout,
  );
}

Matcher _loreError(String code) {
  return isA<LoreProviderException>().having((e) => e.code, 'code', code);
}

void main() {
  late StorySearchEngine engine;

  setUpAll(() async {
    engine = await _buildEngine();
  });

  group('AppLoreProvider search', () {
    test('all 范围同时返回剧情与台词并带快照元数据', () async {
      final provider = _makeProvider(engineLoader: () async => engine);
      final result = await provider.search(
        const LoreSearchRequest(scope: LoreSearchScope.all, query: '巴别塔'),
      );

      expect(result.source, 'local_bundle');
      expect(result.snapshot.storyCount, 2);
      expect(result.snapshot.characterCount, 2);
      expect(result.snapshot.characterArchiveVersion, 'fixture-v1');
      expect(
        result.snapshot.characterArchiveGeneratedAt,
        '2026-11-10T00:00:00.000Z',
      );
      expect(result.characters, isEmpty);
      expect(result.stories.map((s) => s.storyPath), [_path1]);
      expect(result.stories.single.chapter, '巴别塔');
      expect(result.stories.single.code, 'BB-2');
      expect(result.stories.single.name, '回响');
      expect(result.stories.single.tag, '行动后');
      expect(result.stories.single.groupType, 'ACTIVITY');
      expect(result.dialogues, hasLength(1));

      final group = result.dialogues.single;
      expect(group.storyPath, _path0);
      expect(group.chapter, '测试篇章');
      expect(group.title, '0-1 初见 行动前');
      expect(group.totalHitsInStory, 1);
      final hit = group.hits.single;
      expect(hit.type, 'dialogue');
      expect(hit.speaker, '凯尔希');
      expect(hit.personId, 'op:char_003_kalts');
      expect(hit.text, '巴别塔的使命远未结束。');
      expect(hit.lineIndex, 1);
      expect(hit.commandIndex, 9);
      expect(hit.line, 10);
      expect(hit.contextBefore, ['阿米娅：欢迎回到罗德岛。']);
      expect(hit.contextAfter, ['夜风掠过高塔。']);
      expect(result.truncated, isFalse);
    });

    test('dialogue 支持 AND、短语、排除词、说话人与人物过滤', () async {
      final provider = _makeProvider(engineLoader: () async => engine);

      final andResult = await provider.search(
        const LoreSearchRequest(
          scope: LoreSearchScope.dialogue,
          query: '欢迎 罗德岛',
        ),
      );
      expect(andResult.dialogues.single.hits.single.text, '欢迎回到罗德岛。');
      expect(andResult.dialogues.single.hits.single.speaker, '阿米娅');

      final phraseResult = await provider.search(
        const LoreSearchRequest(
          scope: LoreSearchScope.dialogue,
          query: '"巴别塔的使命"',
        ),
      );
      expect(phraseResult.dialogues.single.hits.single.text, '巴别塔的使命远未结束。');

      final excluded = await provider.search(
        const LoreSearchRequest(
          scope: LoreSearchScope.dialogue,
          query: '巴别塔 -使命',
        ),
      );
      expect(excluded.dialogues, isEmpty);

      final byPerson = await provider.search(
        const LoreSearchRequest(
          scope: LoreSearchScope.dialogue,
          query: '唯一',
          personId: 'op:char_003_kalts',
        ),
      );
      expect(byPerson.dialogues.single.storyPath, _path1);
      expect(byPerson.dialogues.single.hits.single.speaker, '凯尔希');

      final bySpeaker = await provider.search(
        const LoreSearchRequest(
          scope: LoreSearchScope.dialogue,
          query: '欢迎',
          speaker: '阿米',
        ),
      );
      expect(bySpeaker.dialogues.single.hits.single.text, '欢迎回到罗德岛。');

      final wrongSpeaker = await provider.search(
        const LoreSearchRequest(
          scope: LoreSearchScope.dialogue,
          query: '欢迎',
          speaker: '凯尔希',
        ),
      );
      expect(wrongSpeaker.dialogues, isEmpty);

      final noPersonDialogue = await provider.search(
        const LoreSearchRequest(
          scope: LoreSearchScope.dialogue,
          query: '唯一',
          personId: 'op:char_002_amiya',
        ),
      );
      expect(noPersonDialogue.dialogues, isEmpty);
      expect(
        noPersonDialogue.notices.any((notice) => notice.contains('speaker')),
        isTrue,
      );
    });

    test('dialogue 单字提示、lineTypes 过滤与非法类型', () async {
      final provider = _makeProvider(engineLoader: () async => engine);

      final single = await provider.search(
        const LoreSearchRequest(scope: LoreSearchScope.dialogue, query: '风'),
      );
      expect(single.dialogues, isEmpty);
      expect(
        single.notices.any((notice) => notice.contains('至少 2 个汉字')),
        isTrue,
      );

      final narration = await provider.search(
        const LoreSearchRequest(
          scope: LoreSearchScope.dialogue,
          query: '夜风',
          lineTypes: ['narration'],
        ),
      );
      final hit = narration.dialogues.single.hits.single;
      expect(hit.type, 'narration');
      expect(hit.speaker, '');
      expect(hit.personId, isNull);
      expect(hit.text, '夜风掠过高塔。');
      expect(hit.contextBefore, ['凯尔希：巴别塔的使命远未结束。']);
      expect(hit.contextAfter, isEmpty);

      await expectLater(
        provider.search(
          const LoreSearchRequest(
            scope: LoreSearchScope.dialogue,
            query: '巴别塔',
            lineTypes: ['unknown'],
          ),
        ),
        throwsA(_loreError('INVALID_OPERATION')),
      );
    });

    test('story 按章节、幕名、分类与人物过滤并截断', () async {
      final provider = _makeProvider(engineLoader: () async => engine);

      Future<List<String>> paths(LoreSearchRequest request) async {
        final result = await provider.search(request);
        return result.stories.map((story) => story.storyPath).toList();
      }

      expect(
        await paths(
          const LoreSearchRequest(scope: LoreSearchScope.story, query: '巴别塔'),
        ),
        [_path1],
      );
      expect(
        await paths(
          const LoreSearchRequest(scope: LoreSearchScope.story, query: '初见'),
        ),
        [_path0],
      );
      expect(
        await paths(
          const LoreSearchRequest(scope: LoreSearchScope.story, query: '测试篇章'),
        ),
        [_path0],
      );
      expect(
        await paths(
          const LoreSearchRequest(scope: LoreSearchScope.story, query: '0-1'),
        ),
        [_path0],
      );
      expect(
        await paths(
          const LoreSearchRequest(scope: LoreSearchScope.story, query: '行动后'),
        ),
        [_path1],
      );
      expect(
        await paths(
          const LoreSearchRequest(
            scope: LoreSearchScope.story,
            groupType: 'MAIN',
          ),
        ),
        [_path0],
      );
      expect(
        await paths(
          const LoreSearchRequest(
            scope: LoreSearchScope.story,
            groupType: 'ACTIVITY',
          ),
        ),
        [_path1],
      );
      expect(
        await paths(
          const LoreSearchRequest(
            scope: LoreSearchScope.story,
            personId: 'op:char_002_amiya',
          ),
        ),
        [_path0],
      );
      expect(
        await paths(
          const LoreSearchRequest(
            scope: LoreSearchScope.story,
            personId: 'op:char_003_kalts',
          ),
        ),
        [_path0, _path1],
      );

      final limited = await provider.search(
        const LoreSearchRequest(scope: LoreSearchScope.story, limit: 1),
      );
      expect(limited.stories, hasLength(1));
      expect(limited.truncated, isTrue);
    });

    test('character 返回别名、形态与 int rarity 并支持截断', () async {
      final provider = _makeProvider(engineLoader: () async => engine);

      final byName = await provider.search(
        const LoreSearchRequest(scope: LoreSearchScope.character, query: '阿米娅'),
      );
      expect(byName.characters, hasLength(1));
      final hit = byName.characters.single;
      expect(hit.personId, 'op:char_002_amiya');
      expect(hit.name, '阿米娅');
      expect(hit.rarity, isA<int>());
      expect(hit.rarity, 5);
      expect(hit.aliases, hasLength(6));
      expect(hit.aliases.first, '奇美拉');
      expect(hit.forms, [
        {'id': 'amiya_1', 'name': '阿米娅'},
        {'id': 'amiya_2', 'name': '阿米娅·新'},
      ]);

      final byAlias = await provider.search(
        const LoreSearchRequest(scope: LoreSearchScope.character, query: '奇美拉'),
      );
      expect(byAlias.characters.single.personId, 'op:char_002_amiya');

      final byId = await provider.search(
        const LoreSearchRequest(
          scope: LoreSearchScope.character,
          query: '阿米娅',
          personId: 'npc:friend',
        ),
      );
      expect(byId.characters.single.personId, 'npc:friend');

      final limited = await provider.search(
        const LoreSearchRequest(scope: LoreSearchScope.character, limit: 1),
      );
      expect(limited.characters, hasLength(1));
      expect(limited.truncated, isTrue);
    });

    test('懒加载：仅剧情索引失败时仍可查人物档案', () async {
      var loaderCalls = 0;
      final bundle = _FakeCharacterBundle();
      final provider = AppLoreProvider(
        storyEngineLoader: () async {
          loaderCalls++;
          throw StateError('索引损坏');
        },
        characterRepository: CharacterRepository(bundle: bundle),
        storyRepository: _stubRepository(),
      );

      expect(loaderCalls, 0);
      expect(bundle.loads, 0);

      final character = await provider.search(
        const LoreSearchRequest(scope: LoreSearchScope.character, query: '阿米娅'),
      );
      expect(character.characters.single.personId, 'op:char_002_amiya');
      expect(character.snapshot.storyCount, 0);
      expect(character.snapshot.characterCount, 2);
      expect(loaderCalls, 1);
      expect(bundle.loads, greaterThan(0));

      await expectLater(
        provider.search(
          const LoreSearchRequest(scope: LoreSearchScope.story, query: '初见'),
        ),
        throwsA(_loreError('LORE_INDEX_UNAVAILABLE')),
      );
    });
  });

  group('AppLoreProvider readStory text', () {
    test('顺序分页与 anchorLineIndex 窗口', () async {
      var requests = 0;
      final store = AssetStore(
        client: MockClient((_) async {
          requests++;
          return http.Response('', 404);
        }),
        cache: MemoryCache(),
      );
      addTearDown(store.close);
      final provider = _makeProvider(
        engineLoader: () async => engine,
        stories: StoryRepository(store),
      );

      final page1 = await provider.readStory(
        const LoreStoryReadRequest(storyPath: _path0, startIndex: 0, limit: 2),
      );
      expect(page1.view, LoreStoryReadView.text);
      expect(page1.totalLines, 3);
      expect(page1.startIndex, 0);
      expect(page1.lines.map((line) => line.lineIndex), [0, 1]);
      expect(page1.lines[0].commandIndex, 7);
      expect(page1.lines[0].line, 8);
      expect(page1.lines[0].type, 'dialogue');
      expect(page1.lines[0].speaker, '阿米娅');
      expect(page1.lines[0].personId, 'op:char_002_amiya');
      expect(page1.lines[0].text, '欢迎回到罗德岛。');
      expect(page1.lines[1].speaker, '凯尔希');
      expect(page1.nextStartIndex, 2);
      expect(page1.truncated, isTrue);

      final page2 = await provider.readStory(
        const LoreStoryReadRequest(storyPath: _path0, startIndex: 2, limit: 2),
      );
      expect(page2.lines.map((line) => line.lineIndex), [2]);
      expect(page2.lines.single.type, 'narration');
      expect(page2.lines.single.speaker, '');
      expect(page2.lines.single.text, '夜风掠过高塔。');
      expect(page2.nextStartIndex, isNull);
      expect(page2.truncated, isFalse);

      final anchored = await provider.readStory(
        const LoreStoryReadRequest(
          storyPath: _path0,
          anchorLineIndex: 1,
          before: 1,
          after: 0,
          limit: 10,
        ),
      );
      expect(anchored.startIndex, 0);
      expect(anchored.lines.map((line) => line.lineIndex), [0, 1]);
      expect(anchored.nextStartIndex, 2);
      expect(anchored.truncated, isTrue);
      expect(requests, 0);
    });
  });

  group('AppLoreProvider readStory raw', () {
    test('精确锚点、舞台基线、兼容性标签与内存 LRU', () async {
      final cache = MemoryCache();
      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        return http.Response.bytes(utf8.encode(_script0), 200);
      });
      final store = AssetStore(client: client, cache: cache);
      addTearDown(store.close);
      store.playbackScope = 'other/playing';
      final provider = _makeProvider(
        engineLoader: () async => engine,
        stories: StoryRepository(store),
      );

      const request = LoreStoryReadRequest(
        storyPath: _path0,
        view: LoreStoryReadView.raw,
        anchorCommandIndex: 9,
        before: 2,
        after: 40,
        limit: 10,
      );
      final first = await provider.readStory(request);
      expect(first.view, LoreStoryReadView.raw);
      expect(first.rawAvailable, isTrue);
      expect(first.rawSource, LoreRawScriptSource.downloaded);
      expect(first.anchorStatus, LoreRawAnchorStatus.exact);
      expect(first.totalCommands, 12);
      expect(first.startCommandIndex, 7);
      expect(first.endCommandIndex, 11);
      expect(first.rawLines, [
        '[7|L8] [name="阿米娅"]欢迎回到罗德岛。',
        '[8|L9] [character(name="旧立绘", name2="旧立绘二", focus=1)]',
        '[9|L10] [name="凯尔希"]巴别塔的使命远未结束。',
        '[10|L11] [name=""]夜风掠过高塔。',
        '[11|L12] [emojieffect(name="x")]',
      ]);
      expect(first.stageBeforeWindow, {
        'background': 'bg_room',
        'music': 'bgm_theme',
        'characters': {
          'l': {'name': 'char_002_amiya', 'focus': true},
          'r': {'name': 'char_003_kalts', 'focus': false},
        },
        'blocker': {'alpha': 0.5, 'color': '#336699'},
        'cameraEffect': {'effect': 'Grayscale', 'amount': 1.0},
      });
      expect(first.unsupportedTagsInWindow, ['emojieffect']);
      expect(first.legacyTagsInWindow, ['character']);
      expect(first.notices, hasLength(1));
      expect(first.notices.single, contains('command_catalog'));
      expect(first.nextCommandIndex, isNull);
      expect(first.truncated, isFalse);
      expect(store.playbackScope, 'other/playing');
      expect(cache.data, isEmpty);
      expect(cache.stories, isEmpty);
      expect(requests, hasLength(1));

      final second = await provider.readStory(request);
      expect(second.rawSource, LoreRawScriptSource.memory);
      expect(second.rawLines, first.rawLines);
      expect(requests, hasLength(1));
    });

    test('无锚点时按 startCommandIndex 顺序切窗', () async {
      final store = AssetStore(
        client: MockClient(
          (_) async => http.Response.bytes(utf8.encode(_script0), 200),
        ),
        cache: MemoryCache(),
      );
      addTearDown(store.close);
      final provider = _makeProvider(
        engineLoader: () async => engine,
        stories: StoryRepository(store),
      );

      final result = await provider.readStory(
        const LoreStoryReadRequest(
          storyPath: _path0,
          view: LoreStoryReadView.raw,
          startCommandIndex: 0,
          limit: 3,
        ),
      );
      expect(result.anchorStatus, isNull);
      expect(result.stageBeforeWindow, isNull);
      expect(result.startCommandIndex, 0);
      expect(result.endCommandIndex, 2);
      expect(result.rawLines, [
        '[0|L1] [background(image="bg_room")]',
        '[1|L2] [playmusic(key="bgm_theme")]',
        '[2|L3] [charslot(slot="l", name="char_002_amiya")]',
      ]);
      expect(result.unsupportedTagsInWindow, isEmpty);
      expect(result.legacyTagsInWindow, isEmpty);
      expect(result.notices, isEmpty);
      expect(result.nextCommandIndex, 3);
      expect(result.truncated, isTrue);
    });

    test('哈希不一致时走重定位并在无法消歧时近似回退', () async {
      final store = AssetStore(
        client: MockClient(
          (_) async => http.Response.bytes(utf8.encode(_script1), 200),
        ),
        cache: MemoryCache(),
      );
      addTearDown(store.close);
      final provider = _makeProvider(
        engineLoader: () async => engine,
        stories: StoryRepository(store),
      );

      final relocated = await provider.readStory(
        const LoreStoryReadRequest(
          storyPath: _path1,
          view: LoreStoryReadView.raw,
          anchorLineIndex: 2,
          before: 1,
          after: 1,
          limit: 10,
        ),
      );
      expect(relocated.rawAvailable, isTrue);
      expect(relocated.anchorStatus, LoreRawAnchorStatus.relocated);
      expect(relocated.totalCommands, 5);
      expect(relocated.startCommandIndex, 1);
      expect(relocated.endCommandIndex, 3);
      expect(relocated.rawLines, [
        '[1|L2] [name="阿米娅"]重复台词。',
        '[2|L3] [name="凯尔希"]唯一台词。',
        '[3|L4] [name="阿米娅"]重复台词。',
      ]);
      expect(relocated.stageBeforeWindow, isNull);
      expect(relocated.notices, isEmpty);
      expect(relocated.nextCommandIndex, 4);
      expect(relocated.truncated, isTrue);

      final approximate = await provider.readStory(
        const LoreStoryReadRequest(
          storyPath: _path1,
          view: LoreStoryReadView.raw,
          anchorLineIndex: 3,
          before: 0,
          after: 0,
          limit: 10,
        ),
      );
      expect(approximate.anchorStatus, LoreRawAnchorStatus.approximate);
      expect(approximate.startCommandIndex, 1);
      expect(approximate.endCommandIndex, 1);
      expect(approximate.rawLines, ['[1|L2] [name="阿米娅"]重复台词。']);
      expect(
        approximate.notices.any((notice) => notice.contains('无法唯一定位')),
        isTrue,
      );
    });

    test('白名单拦截未知路径、穿越与外部 URL 且不触网', () async {
      var requests = 0;
      final cache = MemoryCache();
      final store = AssetStore(
        client: MockClient((_) async {
          requests++;
          return http.Response('blocked', 200);
        }),
        cache: cache,
      );
      addTearDown(store.close);
      final provider = _makeProvider(
        engineLoader: () async => engine,
        stories: StoryRepository(store),
      );

      for (final path in [
        'unknown/path',
        '../secret',
        'main/one/../../x',
        'https://example.com/story.txt',
        'http://example.com/a',
      ]) {
        await expectLater(
          provider.readStory(
            LoreStoryReadRequest(storyPath: path, view: LoreStoryReadView.raw),
          ),
          throwsA(
            isA<LoreProviderException>()
                .having((e) => e.code, 'code', 'STORY_NOT_FOUND')
                .having((e) => e.message, 'message', '未在随包剧情目录中找到：$path'),
          ),
        );
      }
      expect(requests, 0);
      expect(cache.data, isEmpty);
      expect(cache.stories, isEmpty);
    });

    test('命中剧情缓存且不改动 playbackScope', () async {
      final cache = MemoryCache();
      final primary = Uri.parse(
        'https://torappu.prts.wiki/gamedata/latest/story/main/one.txt',
      );
      await cache.write(
        primary,
        Uint8List.fromList(utf8.encode(_script0)),
        story: _path0,
      );
      var requests = 0;
      final store = AssetStore(
        client: MockClient((_) async {
          requests++;
          return http.Response('', 500);
        }),
        cache: cache,
      );
      addTearDown(store.close);
      store.playbackScope = 'sentinel/story';
      final provider = _makeProvider(
        engineLoader: () async => engine,
        stories: StoryRepository(store),
      );

      final result = await provider.readStory(
        const LoreStoryReadRequest(
          storyPath: _path0,
          view: LoreStoryReadView.raw,
        ),
      );
      expect(result.rawAvailable, isTrue);
      expect(result.rawSource, LoreRawScriptSource.storyCache);
      expect(result.anchorStatus, isNull);
      expect(requests, 0);
      expect(store.playbackScope, 'sentinel/story');
      expect(cache.data, isEmpty);
      expect(cache.stories.keys, [_path0]);
      expect(cache.storyData(_path0).keys, [primary]);
    });

    test('命中共享缓存且不写入磁盘', () async {
      final cache = MemoryCache();
      final primary = Uri.parse(
        'https://torappu.prts.wiki/gamedata/latest/story/main/one.txt',
      );
      await cache.write(primary, Uint8List.fromList(utf8.encode(_script0)));
      var requests = 0;
      final store = AssetStore(
        client: MockClient((_) async {
          requests++;
          return http.Response('', 500);
        }),
        cache: cache,
      );
      addTearDown(store.close);
      final provider = _makeProvider(
        engineLoader: () async => engine,
        stories: StoryRepository(store),
      );

      final result = await provider.readStory(
        const LoreStoryReadRequest(
          storyPath: _path0,
          view: LoreStoryReadView.raw,
        ),
      );
      expect(result.rawAvailable, isTrue);
      expect(result.rawSource, LoreRawScriptSource.sharedCache);
      expect(requests, 0);
      expect(store.playbackScope, isNull);
      expect(cache.data.keys, [primary]);
      expect(cache.stories, isEmpty);
    });

    test('瞬态下载不写磁盘缓存与共享内存', () async {
      final cache = MemoryCache();
      final primary = Uri.parse(
        'https://torappu.prts.wiki/gamedata/latest/story/main/one.txt',
      );
      var requests = 0;
      final store = AssetStore(
        client: MockClient((_) async {
          requests++;
          return http.Response.bytes(utf8.encode(_script0), 200);
        }),
        cache: cache,
      );
      addTearDown(store.close);
      final provider = _makeProvider(
        engineLoader: () async => engine,
        stories: StoryRepository(store),
      );

      final result = await provider.readStory(
        const LoreStoryReadRequest(
          storyPath: _path0,
          view: LoreStoryReadView.raw,
        ),
      );
      expect(result.rawAvailable, isTrue);
      expect(result.rawSource, LoreRawScriptSource.downloaded);
      expect(requests, 1);
      expect(store.playbackScope, isNull);
      expect(store.peek(primary), isNull);
      expect(cache.data, isEmpty);
      expect(cache.stories, isEmpty);
    });

    test('网络异常降级为索引文本', () async {
      final cache = MemoryCache();
      var requests = 0;
      final store = AssetStore(
        client: MockClient((_) async {
          requests++;
          return http.Response('not found', 404);
        }),
        cache: cache,
      );
      addTearDown(store.close);
      final provider = _makeProvider(
        engineLoader: () async => engine,
        stories: StoryRepository(store),
      );

      final result = await provider.readStory(
        const LoreStoryReadRequest(
          storyPath: _path0,
          view: LoreStoryReadView.raw,
          anchorCommandIndex: 9,
          before: 0,
          after: 0,
          limit: 2,
        ),
      );
      expect(result.view, LoreStoryReadView.raw);
      expect(result.rawAvailable, isFalse);
      expect(result.fallbackView, LoreStoryReadView.text);
      expect(result.rawError, '网络请求失败，无法读取原始脚本。');
      expect(result.rawSource, isNull);
      expect(result.rawLines, isEmpty);
      expect(result.lines.map((line) => line.lineIndex), [1]);
      expect(result.lines.single.text, '巴别塔的使命远未结束。');
      expect(result.totalLines, 3);
      expect(result.startIndex, 1);
      expect(result.nextStartIndex, 2);
      expect(result.truncated, isTrue);
      expect(result.notices, isNotEmpty);
      expect(requests, 3);
    });

    test('超时降级为索引文本', () async {
      final client = AbortAwareClient();
      final store = AssetStore(client: client, cache: MemoryCache());
      addTearDown(store.close);
      final provider = _makeProvider(
        engineLoader: () async => engine,
        stories: StoryRepository(store),
        rawDownloadTimeout: const Duration(milliseconds: 80),
      );

      final result = await provider.readStory(
        const LoreStoryReadRequest(
          storyPath: _path0,
          view: LoreStoryReadView.raw,
          limit: 2,
        ),
      );
      expect(result.rawAvailable, isFalse);
      expect(result.rawError, contains('超时'));
      expect(result.fallbackView, LoreStoryReadView.text);
      expect(result.lines, hasLength(2));
      expect(result.lines.first.text, '欢迎回到罗德岛。');
      expect(result.nextStartIndex, 2);
      expect(result.truncated, isTrue);
      expect(client.aborted, isTrue);
      expect(client.requests, 1);
    });

    test('取消在途下载抛 CANCELLED，预取消检索也抛 CANCELLED', () async {
      final client = AbortAwareClient();
      final store = AssetStore(client: client, cache: MemoryCache());
      addTearDown(store.close);
      final provider = _makeProvider(
        engineLoader: () async => engine,
        stories: StoryRepository(store),
      );

      final token = LoreCancelToken();
      final future = provider.readStory(
        const LoreStoryReadRequest(
          storyPath: _path0,
          view: LoreStoryReadView.raw,
        ),
        cancelToken: token,
      );
      await client.started.future;
      final expectation = expectLater(
        future,
        throwsA(
          isA<LoreProviderException>()
              .having((e) => e.code, 'code', 'CANCELLED')
              .having((e) => e.message, 'message', '原始脚本读取已取消。'),
        ),
      );
      token.cancel();
      await expectation;
      expect(client.aborted, isTrue);
      expect(client.requests, 1);

      final preCancelled = LoreCancelToken()..cancel();
      await expectLater(
        provider.search(
          const LoreSearchRequest(scope: LoreSearchScope.dialogue, query: '欢迎'),
          cancelToken: preCancelled,
        ),
        throwsA(_loreError('CANCELLED')),
      );
    });
  });

  group('AppLoreProvider readCharacter', () {
    test('all/profile/appearances 分页且不输出图片 URL', () async {
      final provider = _makeProvider(engineLoader: () async => engine);

      final all = await provider.readCharacter(
        const LoreCharacterReadRequest(personId: 'op:char_002_amiya'),
      );
      expect(all.personId, 'op:char_002_amiya');
      expect(all.name, '阿米娅');
      expect(all.rarity, 5);
      expect(all.aliases, contains('奇美拉'));
      expect(all.forms.first, {'id': 'amiya_1', 'name': '阿米娅'});
      expect(all.profile, hasLength(2));
      expect(all.profile[0].title, '基础档案');
      expect(all.profile[0].text, '档案正文一');
      expect(all.profile[0].formId, 'amiya_1');
      expect(all.profile[0].formIds, ['amiya_1']);
      expect(all.profile[1].formId, isNull);
      expect(all.profile[1].formIds, isEmpty);
      expect(all.appearances, hasLength(3));
      expect(all.nextCursor, isNull);
      expect(all.truncated, isFalse);
      final firstAppearance = all.appearances.first;
      expect(firstAppearance.storyPath, _path0);
      expect(firstAppearance.chapter, '测试篇章');
      expect(firstAppearance.title, '0-1 · 初见 · 行动前');
      expect(firstAppearance.lineCount, 20);
      expect(firstAppearance.snippets, [
        {'commandIndex': 3, 'line': 5, 'speaker': '阿米娅', 'text': '剧情秘密对白'},
      ]);
      expect(all.appearances[1].chapter, '巴别塔');
      expect(all.appearances[1].title, 'BB-2 · 回响 · 行动后');

      final serialized = jsonEncode(all.toJson());
      expect(serialized.contains('http'), isFalse);
      expect(serialized.contains('art.png'), isFalse);

      final profileOnly = await provider.readCharacter(
        const LoreCharacterReadRequest(
          personId: 'op:char_002_amiya',
          section: LoreCharacterSection.profile,
        ),
      );
      expect(profileOnly.profile, hasLength(2));
      expect(profileOnly.appearances, isEmpty);
      expect(profileOnly.nextCursor, isNull);
      expect(profileOnly.truncated, isFalse);

      final page1 = await provider.readCharacter(
        const LoreCharacterReadRequest(
          personId: 'op:char_002_amiya',
          section: LoreCharacterSection.appearances,
          cursor: 0,
          limit: 2,
        ),
      );
      expect(page1.profile, isEmpty);
      expect(page1.appearances.map((item) => item.storyPath), [_path0, _path1]);
      expect(page1.nextCursor, 2);
      expect(page1.truncated, isTrue);

      final page2 = await provider.readCharacter(
        const LoreCharacterReadRequest(
          personId: 'op:char_002_amiya',
          section: LoreCharacterSection.appearances,
          cursor: 2,
          limit: 2,
        ),
      );
      expect(page2.appearances, hasLength(1));
      expect(page2.appearances.single.storyPath, _path0);
      expect(page2.appearances.single.lineCount, 7);
      expect(page2.nextCursor, isNull);
      expect(page2.truncated, isFalse);
    });

    test('未知人物抛出 CHARACTER_NOT_FOUND', () async {
      final provider = _makeProvider(engineLoader: () async => engine);
      await expectLater(
        provider.readCharacter(
          const LoreCharacterReadRequest(personId: 'npc:nobody'),
        ),
        throwsA(_loreError('CHARACTER_NOT_FOUND')),
      );
    });

    test('scope=all 仅传 chapter 时不返回无关人物列表', () async {
      final provider = _makeProvider(engineLoader: () async => engine);
      final result = await provider.search(
        const LoreSearchRequest(scope: LoreSearchScope.all, chapter: '测试篇章'),
      );
      expect(result.stories, isNotEmpty);
      expect(result.characters, isEmpty);
    });

    test('readStory raw 锚点窗口不受默认 limit 截断且非台词锚点降级输出 lines', () async {
      final offlineStore = AssetStore(
        cache: MemoryCache(),
        client: MockClient((_) async => throw http.ClientException('offline')),
      );
      addTearDown(offlineStore.close);
      final offlineProvider = _makeProvider(
        engineLoader: () async => engine,
        stories: StoryRepository(offlineStore),
      );
      final fallback = await offlineProvider.readStory(
        const LoreStoryReadRequest(
          storyPath: _path0,
          view: LoreStoryReadView.raw,
          anchorCommandIndex: 1,
          before: 0,
          after: 2,
        ),
      );
      expect(fallback.rawAvailable, isFalse);
      expect(fallback.fallbackView, LoreStoryReadView.text);
      expect(fallback.lines, isNotEmpty);
      expect(fallback.toJson()['lines'], isA<List<Object?>>());

      final onlineStore = AssetStore(
        cache: MemoryCache(),
        client: MockClient(
          (_) async => http.Response.bytes(utf8.encode(_script0), 200),
        ),
      );
      addTearDown(onlineStore.close);
      final onlineProvider = _makeProvider(
        engineLoader: () async => engine,
        stories: StoryRepository(onlineStore),
      );
      final anchored = await onlineProvider.readStory(
        const LoreStoryReadRequest(
          storyPath: _path0,
          view: LoreStoryReadView.raw,
          anchorCommandIndex: 8,
          before: 6,
          after: 4,
          limit: 5,
        ),
      );
      expect(anchored.rawAvailable, isTrue);
      expect(anchored.startCommandIndex, 2);
      expect(anchored.endCommandIndex, greaterThanOrEqualTo(8));
    });
  });
}

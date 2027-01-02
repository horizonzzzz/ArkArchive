import 'dart:convert';
import 'dart:io' show gzip;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/character/character_archive_paths.dart';
import 'package:arknights_story_player/app/comic/terra_repository.dart';
import 'package:arknights_story_player/app/lore_extra/lore_extra_format.dart';
import 'package:arknights_story_player/app/lore_extra/lore_extra_search.dart';
import 'package:arknights_story_player/app/lore_extra/roguelike_archive_data.dart';
import 'package:arknights_story_player/app/lore_extra/roguelike_archive_page.dart';
import 'package:arknights_story_player/app/music/msr_repository.dart';
import 'package:arknights_story_player/app/story_index/app_lore_provider.dart';
import 'package:arknights_story_player/app/story_index/story_fulltext_panel.dart';
import 'package:arknights_story_player/app/story_index/story_index_format.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/tools/story_editor_tool_executor.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/story_repository.dart';

import '../helpers/memory_cache.dart';
import '../helpers/story_index_fixtures.dart';

class _MemoryBundle extends CachingAssetBundle {
  _MemoryBundle(this.strings, this.bytes);

  final Map<String, String> strings;
  final Map<String, Uint8List> bytes;

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    final value = strings[key];
    if (value == null) throw FlutterError('missing string asset: $key');
    return value;
  }

  @override
  Future<ByteData> load(String key) async {
    final data = bytes[key];
    if (data == null) throw FlutterError('missing binary asset: $key');
    return ByteData.sublistView(data);
  }
}

LoreExtraSearchEngine _createExtraEngine() {
  final index = LoreExtraSearchIndex.build(const [
    LoreExtraDoc(
      docId: 0,
      source: LoreExtraSourceType.module,
      personId: 'op:char_003_kalts',
      personName: '凯尔希',
      formId: 'char_003_kalts',
      subType: 'ADVANCED',
      entryId: 'uniequip_002_kalts',
      title: 'Mon2tr',
      subtitle: 'PHY-X',
      text: '流沙盘旋于顶，凯尔希行走在失落的文明荒墟之上。',
    ),
    LoreExtraDoc(
      docId: 1,
      source: LoreExtraSourceType.voice,
      personId: 'op:char_002_amiya',
      personName: '阿米娅',
      formId: 'char_002_amiya',
      subType: 'daily',
      entryId: 'CN_001',
      title: '任命助理',
      text: '博士，您工作辛苦了，请保持全神贯注。',
    ),
    LoreExtraDoc(
      docId: 2,
      source: LoreExtraSourceType.skin,
      personId: 'op:char_002_amiya',
      personName: '阿米娅',
      formId: 'char_002_amiya',
      subType: 'skin',
      entryId: 'char_002_amiya@winter#1',
      title: '报童',
      subtitle: '忒斯特收藏/I',
      text: '伦蒂尼姆的天空总是灰色的。',
    ),
    LoreExtraDoc(
      docId: 3,
      source: LoreExtraSourceType.roguelike,
      topicId: 'rogue_1',
      topicName: '傀影与猩红孤钻',
      subType: 'relic',
      entryId: 'rogue_1_relic_r01',
      title: '热水壶',
      subtitle: '001',
      text: '罗德岛办公室里的同款热水壶，适合煮速食面。',
    ),
  ]);
  return LoreExtraSearchEngine(
    LoreExtraSearchIndex.decodeCompressed(index.encodeCompressed()),
  );
}

_MemoryBundle _createRoguelikeBundle() {
  final indexJson = jsonEncode({
    'schema': 1,
    'topics': [
      {
        'id': 'rogue_1',
        'name': '傀影与猩红孤钻',
        'lineText': '迷失在雾气森林的古堡。',
        'relicCount': 1,
        'squadCount': 1,
        'endingCount': 1,
        'file': 'rogue_1.json.gz',
      },
      {
        'id': 'rogue_2',
        'name': '水月与深蓝之树',
        'lineText': '海风从肩旁吹过。',
        'relicCount': 1,
        'squadCount': 0,
        'endingCount': 0,
        'file': 'rogue_2.json.gz',
      },
    ],
  });
  final rogue1Gz = Uint8List.fromList(
    gzip.encode(
      utf8.encode(
        jsonEncode({
          'id': 'rogue_1',
          'name': '傀影与猩红孤钻',
          'lineText': '迷失在雾气森林的古堡。',
          'relics': [
            {
              'id': 'rogue_1_relic_r01',
              'orderId': '001',
              'name': '热水壶',
              'description': '罗德岛办公室里的同款热水壶。',
              'usage': '目标生命+2，希望+1',
              'rarity': 'NORMAL',
              'iconId': 'rogue_1_relic_r01',
              'iconUrl':
                  'https://torappu.prts.wiki/assets/roguelike_topic_itempic/rogue_1_relic_r01.png',
              'verified': true,
            },
          ],
          'squads': [
            {
              'id': 'month_team_1',
              'name': '卡兹戴尔联谊会',
              'year': '2022',
              'month': '01',
              'description': '友谊和对生活的热爱。',
              'members': [
                {
                  'charId': 'char_311_mudrok',
                  'personId': 'op:char_311_mudrok',
                  'name': '泥岩',
                },
              ],
              'chats': [
                {
                  'floor': 1,
                  'desc': '古堡入口',
                  'lines': [
                    {
                      'kind': 'dialogue',
                      'speaker': '泥岩',
                      'personId': 'op:char_311_mudrok',
                      'text': '我了解了。',
                    },
                  ],
                },
              ],
            },
          ],
          'endings': [
            {
              'id': 'ro_ending_1',
              'name': '舞会终场',
              'description': '戏剧落幕，演员自舞台上走下。',
              'entries': [
                {'id': 'eb_1', 'title': '幕间记录', 'text': '猩红剧团的余响。'},
              ],
            },
          ],
        }),
      ),
    ),
  );
  final rogue2Gz = Uint8List.fromList(
    gzip.encode(
      utf8.encode(
        jsonEncode({
          'id': 'rogue_2',
          'name': '水月与深蓝之树',
          'lineText': '海风从肩旁吹过。',
          'relics': [
            {
              'id': 'rogue_2_relic_1',
              'orderId': '001',
              'name': '深蓝之种',
              'description': '来自伊比利亚海岸的样本。',
              'usage': '攻击速度+10',
              'rarity': 'RARE',
            },
          ],
          'squads': [],
          'endings': [],
        }),
      ),
    ),
  );
  return _MemoryBundle(
    {'assets/lore_extra/roguelike/index.json': indexJson},
    {
      'assets/lore_extra/roguelike/rogue_1.json.gz': rogue1Gz,
      'assets/lore_extra/roguelike/rogue_2.json.gz': rogue2Gz,
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LoreExtraSearchEngine', () {
    test('支持多词 AND、短语、排除词以及按来源和人物过滤', () {
      final engine = _createExtraEngine();
      final byKeyword = engine.search(
        const LoreExtraSearchQuery(rawQuery: '热水壶 速食面'),
      );
      expect(byKeyword.hits.single.doc.source, LoreExtraSourceType.roguelike);

      final excluded = engine.search(
        const LoreExtraSearchQuery(rawQuery: '热水壶 -速食面'),
      );
      expect(excluded.hits, isEmpty);

      final byPerson = engine.search(
        const LoreExtraSearchQuery(personId: 'op:char_002_amiya'),
      );
      expect(
        byPerson.hits.map((h) => h.doc.source).toSet(),
        {LoreExtraSourceType.voice, LoreExtraSourceType.skin},
      );

      final onlyModule = engine.search(
        const LoreExtraSearchQuery(
          rawQuery: '文明',
          sourceTypes: {LoreExtraSourceType.module},
        ),
      );
      expect(onlyModule.hits.single.doc.entryId, 'uniequip_002_kalts');
    });

    test('支持小队多成员 personId 倒排、异格形态名检索与 formId 过滤', () {
      final index = LoreExtraSearchIndex.build(const [
        LoreExtraDoc(
          docId: 0,
          source: LoreExtraSourceType.voice,
          personId: 'op:char_010_chen',
          personName: '陈',
          formId: 'char_010_chen',
          subType: 'daily',
          entryId: 'CN_001',
          title: '任命助理',
          text: '龙门近卫局的常规汇报。',
        ),
        LoreExtraDoc(
          docId: 1,
          source: LoreExtraSourceType.voice,
          personId: 'op:char_010_chen',
          personName: '陈',
          formId: 'char_1013_chen2',
          formName: '假日威龙陈',
          subType: 'daily',
          entryId: 'CN_001',
          title: '任命助理',
          text: '多索雷斯的阳光很耀眼。',
        ),
        LoreExtraDoc(
          docId: 2,
          source: LoreExtraSourceType.roguelike,
          personId: 'op:char_311_mudrok',
          personName: '泥岩 / 华法琳 / 红豆',
          personIds: [
            'op:char_311_mudrok',
            'op:char_171_bldsk',
            'op:char_220_grani',
          ],
          topicId: 'rogue_1',
          topicName: '傀影与猩红孤钻',
          subType: 'squad',
          entryId: 'month_team_1',
          title: '卡兹戴尔联谊会',
          text: '泥岩：我了解了。',
        ),
      ]);
      final engine = LoreExtraSearchEngine(
        LoreExtraSearchIndex.decodeCompressed(index.encodeCompressed()),
      );

      final alterHits = engine.search(
        const LoreExtraSearchQuery(
          rawQuery: '假日威龙陈',
          sourceTypes: {LoreExtraSourceType.voice},
        ),
      );
      expect(alterHits.hits.single.doc.formId, 'char_1013_chen2');

      final byForm = engine.search(
        const LoreExtraSearchQuery(
          personId: 'op:char_010_chen',
          formId: 'char_1013_chen2',
        ),
      );
      expect(byForm.hits.single.doc.text, contains('多索雷斯'));

      for (final pid in [
        'op:char_311_mudrok',
        'op:char_171_bldsk',
        'op:char_220_grani',
      ]) {
        final squadHits = engine.search(
          LoreExtraSearchQuery(
            personId: pid,
            sourceTypes: const {LoreExtraSourceType.roguelike},
          ),
        );
        expect(squadHits.hits.single.doc.entryId, 'month_team_1');
        expect(squadHits.hits.single.doc.personName, '泥岩 / 华法琳 / 红豆');
      }
    });
  });

  group('RoguelikeArchivePage', () {
    testWidgets('展示收藏品、月度小队谈话跳转人物、结局记录及主题切换', (tester) async {
      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      final repo = RoguelikeRepository(bundle: _createRoguelikeBundle());
      String? openedCharacter;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: RoguelikeArchivePage(
            repository: repo,
            store: store,
            initialTopicId: 'rogue_1',
            onOpenCharacter: (id) => openedCharacter = id,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 收藏品正文与数值效果
      expect(find.text('热水壶'), findsOneWidget);
      expect(find.text('罗德岛办公室里的同款热水壶。'), findsOneWidget);
      expect(find.text('目标生命+2，希望+1'), findsOneWidget);

      // 切换到月度小队谈话并点击干员芯片跳转
      await tester.tap(find.byKey(const Key('roguelike-tab-squads')));
      await tester.pumpAndSettle();
      expect(find.text('卡兹戴尔联谊会'), findsOneWidget);
      expect(find.text('泥岩：我了解了。'), findsOneWidget);
      await tester.tap(find.widgetWithText(AkChip, '泥岩'));
      await tester.pumpAndSettle();
      expect(openedCharacter, 'op:char_311_mudrok');

      // 切换到结局记录
      await tester.tap(find.byKey(const Key('roguelike-tab-endings')));
      await tester.pumpAndSettle();
      expect(find.text('舞会终场'), findsOneWidget);
      expect(find.text('戏剧落幕，演员自舞台上走下。'), findsOneWidget);

      // 切换主题到水月与深蓝之树
      await tester.tap(find.byKey(const Key('roguelike-topic-select')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('水月与深蓝之树').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('roguelike-tab-relics')));
      await tester.pumpAndSettle();
      expect(find.text('深蓝之种'), findsOneWidget);
    });

    testWidgets('嵌入式集成战略模式复用 AkPageHeader 单层 Tab 与侧栏二级子菜单', (tester) async {
      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      final repo = RoguelikeRepository(bundle: _createRoguelikeBundle());
      String selectedSub = 'stories';

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              body: Row(
                children: [
                  AkSideNav(
                    destinations: const [
                      AkNavDestination(
                        icon: Icons.library_books_outlined,
                        label: '剧情馆',
                        subItems: [
                          AkNavSubItem(
                            key: Key('test-sub-stories'),
                            id: 'stories',
                            label: '剧情目录',
                          ),
                          AkNavSubItem(
                            key: Key('test-sub-roguelike'),
                            id: 'roguelike',
                            label: '集成战略',
                          ),
                        ],
                      ),
                    ],
                    selectedIndex: 0,
                    selectedSubId: selectedSub,
                    onSelected: (_) {},
                    onSubSelected: (id) => setState(() => selectedSub = id),
                  ),
                  Expanded(
                    child: selectedSub == 'roguelike'
                        ? RoguelikeArchivePage(
                            embedded: true,
                            repository: repo,
                            store: store,
                            initialTopicId: 'rogue_1',
                            headerTitleWidget: const Text('集成战略频道头'),
                          )
                        : const Center(child: Text('剧情目录区')),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('剧情目录区'), findsOneWidget);

      await tester.tap(find.byKey(const Key('test-sub-roguelike')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('roguelike-header')), findsOneWidget);
      expect(find.text('集成战略频道头'), findsOneWidget);
      expect(find.text('热水壶'), findsOneWidget);
    });
  });

  group('统一全文检索联邦查询', () {
    testWidgets('StoryFulltextPanel 支持按来源芯片筛选扩展档案并回调直达', (tester) async {
      final storyEngine = await openTestStorySearchEngine(
        meta: const StoryIndexMeta(
          version: storyIndexFormatVersion,
          bucketCount: 4,
          storiesPerChunk: 24,
          stories: [
            IndexedStoryMeta(
              storyId: 0,
              path: 'main/01',
              groupType: 'MAINLINE',
              chapter: '序章',
              code: '0-1',
              name: '苏醒',
              tag: '',
              scriptHash: 'h0',
              chunkId: 0,
              lineCount: 1,
            ),
          ],
          speakers: [
            SpeakerEntry(id: 0, rawName: '阿米娅', personId: 'op:char_002_amiya'),
          ],
        ),
        blocks: const [
          IndexedStoryBlock(
            storyId: 0,
            lines: [
              IndexedLine(
                commandIndex: 0,
                line: 1,
                type: StoryLineType.dialogue,
                speakerId: 0,
                text: '博士，准备出发。',
              ),
            ],
          ),
        ],
      );
      final extraEngine = _createExtraEngine();
      LoreExtraHit? opened;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: StoryFulltextPanel(
              query: '博士',
              engine: storyEngine,
              extraEngine: extraEngine,
              onQuerySuggestionTap: (_) {},
              onReplay: (_) async {},
              onOpenExtraHit: (hit) => opened = hit,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 全部来源同时显示 AVG 剧情命中和扩展档案命中
      expect(find.text('0-1 苏醒'), findsOneWidget);
      expect(find.text('扩展档案命中'), findsOneWidget);
      expect(find.text('任命助理'), findsOneWidget);

      // 切到干员语音来源，仅展示扩展命中
      await tester.tap(find.byKey(const ValueKey('fulltext-source-voice')));
      await tester.pumpAndSettle();
      expect(find.text('0-1 苏醒'), findsNothing);
      expect(find.text('任命助理'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('fulltext-extra-voice-CN_001')),
      );
      await tester.pumpAndSettle();
      expect(opened?.doc.entryId, 'CN_001');
    });
  });

  group('AppLoreProvider 与 Agent 工具扩展契约', () {
    test('lore_search 支持 sourceTypes，lore_read 支持模组/语音/时装与肉鸽读取', () async {
      final storyEngine = await openTestStorySearchEngine(
        meta: const StoryIndexMeta(
          version: storyIndexFormatVersion,
          bucketCount: 4,
          storiesPerChunk: 24,
          stories: [
            IndexedStoryMeta(
              storyId: 0,
              path: 'main/01',
              groupType: 'MAINLINE',
              chapter: '序章',
              code: '0-1',
              name: '苏醒',
              tag: '',
              scriptHash: 'h0',
              chunkId: 0,
              lineCount: 1,
            ),
          ],
          speakers: [
            SpeakerEntry(id: 0, rawName: '阿米娅', personId: 'op:char_002_amiya'),
          ],
        ),
        blocks: const [
          IndexedStoryBlock(
            storyId: 0,
            lines: [
              IndexedLine(
                commandIndex: 0,
                line: 1,
                type: StoryLineType.dialogue,
                speakerId: 0,
                text: '博士，你好。',
              ),
            ],
          ),
        ],
      );

      final charBundle = _MemoryBundle({
        'assets/characters/index.json': jsonEncode({
          'schema': 1,
          'version': 'v1',
          'generatedAt': '2026-12-01T00:00:00Z',
          'coverage': {'complete': true},
          'people': [
            {
              'id': 'op:char_002_amiya',
              'name': '阿米娅',
              'kind': 'operator',
              'appellation': 'Amiya',
              'aliases': [],
              'class': '术师',
              'rarity': 5,
              'faction': '罗德岛',
              'forms': [
                {
                  'id': 'char_002_amiya',
                  'label': '阿米娅',
                  'class': '术师',
                  'rarity': 5,
                },
              ],
              'storyCount': 1,
              'lineCount': 1,
              'detailFile': characterDetailFilename('op:char_002_amiya'),
            },
          ],
          'stories': {},
        }),
        'assets/characters/details/op_char_002_amiya.json': jsonEncode({
          'id': 'op:char_002_amiya',
          'profile': [
            {'formId': 'char_002_amiya', 'title': '基础档案', 'text': '档案正文'},
          ],
          'artCandidates': [
            {
              'formId': 'char_002_amiya',
              'kind': 'skin',
              'skinId': 'char_002_amiya@winter#1',
              'title': '报童',
              'brand': '忒斯特收藏/I',
              'description': '伦蒂尼姆的天空总是灰色的。',
              'url': 'https://torappu.prts.wiki/assets/char_arts/demo.png',
              'verified': true,
            },
          ],
          'appearances': [],
          'modules': [
            {
              'id': 'uniequip_002_amiya',
              'formId': 'char_002_amiya',
              'name': 'DWDB-221E',
              'type': 'ADVANCED',
              'code': 'CCR-Y',
              'desc': '模组正文内容',
            },
          ],
          'voiceLangs': {
            'char_002_amiya': [
              {
                'lang': 'CN_MANDARIN',
                'label': '中文-普通话',
                'group': 'CN_MANDARIN',
                'wordKey': 'char_002_amiya',
                'cv': ['陶典'],
              },
            ],
          },
          'voices': [
            {
              'id': 'CN_001',
              'formId': 'char_002_amiya',
              'title': '任命助理',
              'text': '博士，您工作辛苦了。',
              'category': 'daily',
              'index': 1,
            },
          ],
        }),
      }, const {});

      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      final provider = AppLoreProvider(
        storyEngineLoader: () async => storyEngine,
        characterRepository: CharacterRepository(bundle: charBundle),
        storyRepository: StoryRepository(store),
        extraSearchEngineLoader: () async => _createExtraEngine(),
        roguelikeRepository: RoguelikeRepository(
          bundle: _createRoguelikeBundle(),
        ),
      );

      // 1. lore_search 按 sourceTypes 检索肉鸽与模组
      final searchRes = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_search',
        arguments: {
          'query': '热水壶',
          'sourceTypes': ['roguelike'],
        },
      );
      expect(searchRes.isError, isFalse);
      final extraHits = searchRes.payload['extraHits'] as List;
      expect(extraHits.single['entryId'], 'rogue_1_relic_r01');

      // 2. lore_read(target=character, section=all) 不展开大段模组/语音正文，只附 extraCounts
      final allRes = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_read',
        arguments: {'target': 'character', 'personId': 'op:char_002_amiya'},
      );
      expect(allRes.isError, isFalse);
      expect(allRes.payload['modules'], isNull);
      expect(allRes.payload['voices'], isNull);
      expect(allRes.payload['extraCounts'], {
        'modules': 1,
        'voices': 1,
        'skins': 1,
      });

      // 3. 按需读取 modules / voices / skins
      final modRes = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_read',
        arguments: {
          'target': 'character',
          'personId': 'op:char_002_amiya',
          'section': 'modules',
          'formId': 'char_002_amiya',
        },
      );
      expect((modRes.payload['modules'] as List).single['name'], 'DWDB-221E');

      final voiceRes = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_read',
        arguments: {
          'target': 'character',
          'personId': 'op:char_002_amiya',
          'section': 'voices',
        },
      );
      expect((voiceRes.payload['voices'] as List).single['id'], 'CN_001');
      expect(
        ((voiceRes.payload['voiceLangs'] as List).single['cv'] as List),
        ['陶典'],
      );

      final skinRes = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_read',
        arguments: {
          'target': 'character',
          'personId': 'op:char_002_amiya',
          'section': 'skins',
        },
      );
      expect((skinRes.payload['skins'] as List).single['title'], '报童');

      // 4. lore_read(target=roguelike)
      final rlListRes = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_read',
        arguments: {'target': 'roguelike'},
      );
      expect((rlListRes.payload['topics'] as List).length, 2);

      final rlRelicRes = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_read',
        arguments: {
          'target': 'roguelike',
          'topicId': 'rogue_1',
          'section': 'relics',
          'entryId': 'rogue_1_relic_r01',
        },
      );
      expect((rlRelicRes.payload['items'] as List).single['name'], '热水壶');

      // 5. 搜索结果自带 readArgs；roguelike 仅传 topicId + entryId（省略 section）可自动定位条目；支持单数 section 别名
      expect(extraHits.single['readArgs'], {
        'target': 'roguelike',
        'topicId': 'rogue_1',
        'section': 'relics',
        'entryId': 'rogue_1_relic_r01',
      });
      final autoSectionRes = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_read',
        arguments: {
          'target': 'roguelike',
          'topicId': 'rogue_1',
          'entryId': 'month_team_1',
        },
      );
      expect(autoSectionRes.isError, isFalse);
      expect(autoSectionRes.payload['section'], 'squads');
      expect((autoSectionRes.payload['items'] as List).single['id'], 'month_team_1');

      final singularSectionRes = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_read',
        arguments: {
          'target': 'roguelike',
          'topicId': 'rogue_1',
          'section': 'squad',
          'entryId': 'month_team_1',
        },
      );
      expect(singularSectionRes.isError, isFalse);
      expect((singularSectionRes.payload['items'] as List).single['id'], 'month_team_1');

      // 6. scope=dialogue 或指定 speaker 时，不混入无关扩展档案
      final dialogueOnly = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_search',
        arguments: {
          'scope': 'dialogue',
          'speaker': '不存在的角色',
          'query': '博士',
        },
      );
      expect(dialogueOnly.isError, isFalse);
      expect(dialogueOnly.payload['extraHits'], isNull);
      expect(dialogueOnly.payload['searchedSources'], ['story']);

      // 7. 人物扩展资源支持 entryId 精准读取，且搜索返回的 readArgs 包含 entryId
      final voiceSearch = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_search',
        arguments: {
          'sourceTypes': ['voice'],
          'query': '全神贯注',
          'formId': 'char_002_amiya',
        },
      );
      expect(voiceSearch.isError, isFalse);
      final voiceReadArgs =
          (voiceSearch.payload['extraHits'] as List).single['readArgs']
              as Map<String, Object?>;
      expect(voiceReadArgs, {
        'target': 'character',
        'personId': 'op:char_002_amiya',
        'section': 'voices',
        'formId': 'char_002_amiya',
        'entryId': 'CN_001',
      });
      final exactVoice = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_read',
        arguments: voiceReadArgs,
      );
      expect(exactVoice.isError, isFalse);
      expect((exactVoice.payload['voices'] as List).single['id'], 'CN_001');

      final exactModule = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_read',
        arguments: {
          'target': 'character',
          'personId': 'op:char_002_amiya',
          'section': 'modules',
          'entryId': 'uniequip_002_amiya',
        },
      );
      expect((exactModule.payload['modules'] as List).single['id'], 'uniequip_002_amiya');

      final exactSkin = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_read',
        arguments: {
          'target': 'character',
          'personId': 'op:char_002_amiya',
          'section': 'skins',
          'entryId': 'char_002_amiya@winter#1',
        },
      );
      expect((exactSkin.payload['skins'] as List).single['skinId'], 'char_002_amiya@winter#1');

      // 8. formId 严格收敛查询范围，拒绝不兼容的 scope / sourceTypes / 剧情过滤组合
      final nonexistentForm = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_search',
        arguments: {'formId': 'nonexistent_form'},
      );
      expect(nonexistentForm.isError, isFalse);
      expect(nonexistentForm.payload['stories'], isNull);
      expect(nonexistentForm.payload['dialogues'], isNull);
      expect(nonexistentForm.payload['extraHits'], isNull);
      expect(
        nonexistentForm.payload['searchedSources'],
        containsAll(['module', 'voice', 'skin']),
      );

      final formWithDialogue = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_search',
        arguments: {
          'scope': 'dialogue',
          'speaker': 'NON_EXISTENT',
          'formId': 'char_002_amiya',
        },
      );
      expect(formWithDialogue.isError, isTrue);
      expect(formWithDialogue.payload['code'], 'INVALID_OPERATION');

      final formWithStorySource = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_search',
        arguments: {
          'sourceTypes': ['story'],
          'formId': 'char_002_amiya',
        },
      );
      expect(formWithStorySource.isError, isTrue);
      expect(formWithStorySource.payload['code'], 'INVALID_OPERATION');

      final formCharScope = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_search',
        arguments: {
          'scope': 'character',
          'formId': 'nonexistent_form',
        },
      );
      expect(formCharScope.isError, isFalse);
      expect(formCharScope.payload['characters'], isNull);
    });

    test('长内容分页按字符预算精确计算 nextCursor 不跳条目，单条超长安全截断', () async {
      final longEndingsGz = Uint8List.fromList(
        gzip.encode(
          utf8.encode(
            jsonEncode({
              'id': 'rogue_long',
              'name': '长文本测试主题',
              'relics': [],
              'squads': [],
              'endings': [
                for (var i = 0; i < 4; i++)
                  {
                    'id': 'end_$i',
                    'name': '结局$i',
                    'description': '概述$i',
                    'entries': [
                      {
                        'id': 'eb_${i}_1',
                        'title': '记录$i',
                        'text': '甲' * (i == 3 ? 20000 : 7500),
                      },
                    ],
                  },
              ],
            }),
          ),
        ),
      );
      final longBundle = _MemoryBundle(
        {
          'assets/lore_extra/roguelike/index.json': jsonEncode({
            'schema': 1,
            'topics': [
              {
                'id': 'rogue_long',
                'name': '长文本测试主题',
                'relicCount': 0,
                'squadCount': 0,
                'endingCount': 4,
                'file': 'rogue_long.json.gz',
              },
            ],
          }),
        },
        {'assets/lore_extra/roguelike/rogue_long.json.gz': longEndingsGz},
      );
      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      final storyEngine = await openTestStorySearchEngine(
        meta: const StoryIndexMeta(
          version: storyIndexFormatVersion,
          bucketCount: 4,
          storiesPerChunk: 24,
          stories: [],
          speakers: [],
        ),
        blocks: const [],
      );
      final provider = AppLoreProvider(
        storyEngineLoader: () async => storyEngine,
        characterRepository: CharacterRepository(
          bundle: _MemoryBundle({
            'assets/characters/index.json': jsonEncode({
              'schema': 1,
              'version': 'v1',
              'generatedAt': '2026-12-01T00:00:00Z',
              'coverage': {'complete': true},
              'people': [],
              'stories': {},
            }),
          }, const {}),
        ),
        storyRepository: StoryRepository(store),
        roguelikeRepository: RoguelikeRepository(bundle: longBundle),
      );

      final seenIds = <String>[];
      int? cursor = 0;
      var steps = 0;
      while (cursor != null) {
        steps++;
        expect(steps, lessThanOrEqualTo(6));
        final res = await StoryEditorToolExecutor.executeLoreTool(
          loreProvider: provider,
          toolName: 'lore_read',
          arguments: {
            'target': 'roguelike',
            'topicId': 'rogue_long',
            'section': 'endings',
            'cursor': cursor,
            'limit': 3,
          },
        );
        expect(res.isError, isFalse);
        expect(res.jsonText.length, lessThanOrEqualTo(16000));
        final items = (res.payload['items'] as List).cast<Map>();
        expect(items, isNotEmpty);
        for (final item in items) {
          seenIds.add(item['id'] as String);
        }
        final next = res.payload['nextCursor'] as int?;
        if (next != null) {
          expect(next, cursor + items.length);
        }
        cursor = next;
      }
      expect(seenIds, ['end_0', 'end_1', 'end_2', 'end_3']);
    });

    test('lore_search 与 lore_read 支持塞壬唱片歌词读取与泰拉记事社漫画拼图/单页查询', () async {
      final samplePagePng = Uint8List.fromList(
        img.encodePng(img.Image(width: 120, height: 180)),
      );
      var pageDownloadCalls = 0;
      http.Response jsonOk(Object body) => http.Response.bytes(
        utf8.encode(jsonEncode(body)),
        200,
        headers: const {'content-type': 'application/json; charset=utf-8'},
      );
      final client = MockClient((request) async {
        final url = request.url.toString();
        if (url == MsrRepository.albumsUri.toString()) {
          return jsonOk({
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
          return jsonOk({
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
          return jsonOk({
            'code': 0,
            'data': {
              'cid': '6647',
              'name': 'Operation Pyrite',
              'intro': '黄铁行动主题曲专辑简介。',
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
          return jsonOk({
            'code': 0,
            'data': {
              'cid': '1001',
              'name': 'Burn Me to the Ground',
              'albumCid': '6647',
              'sourceUrl': 'https://res01.hycdn.cn/s/1/a.wav',
              'lyricUrl': 'https://web.hycdn.cn/siren/lyric/pyrite.lrc',
              'mvUrl': null,
              'mvCoverUrl': null,
              'artists': ['塞壬唱片-MSR'],
            },
          });
        }
        if (url == 'https://web.hycdn.cn/siren/lyric/pyrite.lrc') {
          return http.Response.bytes(
            utf8.encode('[00:05.00]Burn me to the ground\n[00:12.00]Rise again'),
            200,
          );
        }
        if (url == TerraComicRepository.comicsUri.toString()) {
          return jsonOk({
            'code': 0,
            'data': [
              {
                'cid': '3114',
                'type': 1,
                'cover': '',
                'title': '序言组曲：火与路',
                'subtitle': '',
                'authors': ['鹰角网络'],
              },
            ],
          });
        }
        if (url == TerraComicRepository.comicDetailUri('3114').toString()) {
          return jsonOk({
            'code': 0,
            'data': {
              'cid': '3114',
              'type': 1,
              'cover': '',
              'title': '序言组曲：火与路',
              'subtitle': '',
              'authors': ['鹰角网络'],
              'keywords': ['塔露拉'],
              'introduction': '浴火前行',
              'direction': 'left',
              'episodes': [
                {
                  'cid': '1565',
                  'type': 1,
                  'shortTitle': '01',
                  'title': '上篇',
                  'displayTime': 1793289600,
                },
              ],
              'updateTime': 1793289600,
            },
          });
        }
        if (url ==
            TerraComicRepository.episodeDetailUri('3114', '1565').toString()) {
          return jsonOk({
            'code': 0,
            'data': {
              'title': '上篇',
              'shortTitle': '01',
              'type': 1,
              'likes': 99,
              'pageInfos': [
                {'width': 1200, 'height': 1691, 'doublePage': false},
                {'width': 1200, 'height': 1691, 'doublePage': false},
                {'width': 1200, 'height': 1691, 'doublePage': false},
              ],
            },
          });
        }
        if (url.contains('/page?pageNum=')) {
          return jsonOk({
            'code': 0,
            'data': {
              'pageNum': 1,
              'url': 'https://res01.hycdn.cn/s/1/comic.png',
            },
          });
        }
        if (url == 'https://res01.hycdn.cn/s/1/comic.png') {
          pageDownloadCalls++;
          return http.Response.bytes(samplePagePng, 200);
        }
        return http.Response('not found', 404);
      });

      final store = AssetStore(client: client, cache: MemoryCache());
      addTearDown(store.close);
      final storyEngine = await openTestStorySearchEngine(
        meta: const StoryIndexMeta(
          version: storyIndexFormatVersion,
          bucketCount: 4,
          storiesPerChunk: 24,
          stories: [],
          speakers: [],
        ),
        blocks: const [],
      );
      final provider = AppLoreProvider(
        storyEngineLoader: () async => storyEngine,
        characterRepository: CharacterRepository(
          bundle: _MemoryBundle({
            'assets/characters/index.json': jsonEncode({
              'schema': 1,
              'version': 'v1',
              'generatedAt': '2026-12-01T00:00:00Z',
              'coverage': {'complete': true},
              'people': [],
              'stories': {},
            }),
          }, const {}),
        ),
        storyRepository: StoryRepository(store),
        msrRepository: MsrRepository(store),
        terraComicRepository: TerraComicRepository(store),
      );

      // 1. 检索塞壬唱片与泰拉记事社（含 readArgs 与远程来源标记）
      final coldGlobalSearch = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_search',
        arguments: {'query': 'Pyrite'},
      );
      expect(coldGlobalSearch.isError, isFalse);
      expect(
        coldGlobalSearch.payload['skippedSources'],
        containsAll(['music', 'comic']),
      );

      final mediaSearch = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_search',
        arguments: {
          'query': 'Pyrite',
          'sourceTypes': ['music'],
        },
      );
      expect(mediaSearch.isError, isFalse);
      expect(mediaSearch.payload['source'], 'remote_cache');
      expect(mediaSearch.payload['searchedSources'], ['music']);
      final musicHits = mediaSearch.payload['extraHits'] as List;
      expect(musicHits, isNotEmpty);
      expect(musicHits.first['sourceType'], 'music');
      expect(musicHits.first['readArgs'], {
        'target': 'music',
        'albumCid': '6647',
      });

      final comicSearch = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_search',
        arguments: {
          'query': '火与路',
          'sourceTypes': ['comic'],
        },
      );
      expect(comicSearch.isError, isFalse);
      expect(comicSearch.payload['source'], 'remote_cache');
      expect((comicSearch.payload['extraHits'] as List).single['entryId'], '3114');
      expect((comicSearch.payload['extraHits'] as List).single['readArgs'], {
        'target': 'comic',
        'comicCid': '3114',
      });

      // 2. 读取塞壬唱片单曲与 LRC 歌词
      final songRead = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_read',
        arguments: {'target': 'music', 'songCid': '1001'},
      );
      expect(songRead.isError, isFalse);
      expect(songRead.payload['albumIntro'], '黄铁行动主题曲专辑简介。');
      expect(songRead.payload['hasLyrics'], isTrue);
      expect((songRead.payload['lyrics'] as List).first, contains('Burn me to the ground'));

      // 3. 无视觉能力读取漫画话数：不下载页面图，仅返回页数元信息
      final noVisionRead = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_read',
        allowImages: false,
        arguments: {
          'target': 'comic',
          'comicCid': '3114',
          'episodeCid': '1565',
        },
      );
      expect(noVisionRead.isError, isFalse);
      expect(pageDownloadCalls, 0);
      expect(noVisionRead.images, isEmpty);
      expect(noVisionRead.payload['visionSupported'], isFalse);

      // 4. 多模态视觉读取漫画话数（默认 sheet 拼图模式）：3 页拼成 1 张合法 JPEG 对照图
      final sheetRead = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_read',
        allowImages: true,
        arguments: {
          'target': 'comic',
          'comicCid': '3114',
          'episodeCid': '1565',
          'startPage': 1,
          'pageCount': 3,
        },
      );
      expect(sheetRead.isError, isFalse);
      expect(pageDownloadCalls, 3);
      expect(sheetRead.payload['visualMode'], 'comic_contact_sheet');
      expect(sheetRead.images, hasLength(1));
      final decodedSheet = img.decodeJpg(sheetRead.images.single.bytes);
      expect(decodedSheet, isNotNull);
      expect(decodedSheet!.width, greaterThan(500));
      expect(decodedSheet.height, greaterThan(500));

      // 5. 单页高清精读模式（detailMode="single"）：命中页面缓存零重复下载
      final singleRead = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_read',
        allowImages: true,
        arguments: {
          'target': 'comic',
          'comicCid': '3114',
          'episodeCid': '1565',
          'pageNumbers': [2],
          'detailMode': 'single',
        },
      );
      expect(singleRead.isError, isFalse);
      expect(pageDownloadCalls, 3); // 复用逻辑键页面缓存，零新增下载
      expect(singleRead.payload['visualMode'], 'comic_single');
      expect(singleRead.images, hasLength(1));

      // 6. 漫画越界页码严格报错，部分越界返回有效页并提示，startPage 越界也报错
      final allOutOfRange = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_read',
        allowImages: false,
        arguments: {
          'target': 'comic',
          'comicCid': '3114',
          'episodeCid': '1565',
          'pageNumbers': [999],
          'includeImages': false,
        },
      );
      expect(allOutOfRange.isError, isTrue);
      expect(allOutOfRange.payload['code'], 'INVALID_OPERATION');

      final partialOutOfRange = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_read',
        allowImages: false,
        arguments: {
          'target': 'comic',
          'comicCid': '3114',
          'episodeCid': '1565',
          'pageNumbers': [2, 999],
          'includeImages': false,
        },
      );
      expect(partialOutOfRange.isError, isFalse);
      expect(
        (partialOutOfRange.payload['pageInfos'] as List)
            .map((p) => p['pageNum'])
            .toList(),
        [2],
      );
      expect(
        (partialOutOfRange.payload['notices'] as List).join(),
        contains('999'),
      );

      final startOutOfRange = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: provider,
        toolName: 'lore_read',
        allowImages: false,
        arguments: {
          'target': 'comic',
          'comicCid': '3114',
          'episodeCid': '1565',
          'startPage': 50,
          'includeImages': false,
        },
      );
      expect(startOutOfRange.isError, isTrue);
      expect(startOutOfRange.payload['code'], 'INVALID_OPERATION');
    });
  });

  group('真实随包扩展资源校验', () {
    test('随包集成战略数据与扩展倒排索引可完整离线加载检索', () async {
      final rlRepo = RoguelikeRepository();
      final rlIndex = await rlRepo.loadIndex();
      expect(rlIndex.topics.length, greaterThanOrEqualTo(6));
      final firstTopic = await rlRepo.loadTopic(rlIndex.topics.first.id);
      expect(firstTopic.relics, isNotEmpty);
      expect(firstTopic.squads, isNotEmpty);
      expect(firstTopic.endings, isNotEmpty);

      final extraEngine = await LoreExtraSearchEngine.open();
      expect(extraEngine.docCount, greaterThan(10000));
      final relicHits = extraEngine.search(
        const LoreExtraSearchQuery(
          rawQuery: '热水壶',
          sourceTypes: {LoreExtraSourceType.roguelike},
        ),
      );
      expect(relicHits.hits, isNotEmpty);

      final charRepo = CharacterRepository();
      final charIndex = await charRepo.loadIndex();
      final amiya = charIndex.people.singleWhere(
        (p) => p.id == 'op:char_002_amiya',
      );
      final detail = await charRepo.loadDetail(amiya);
      expect(detail.modules, isNotEmpty);
      expect(detail.voices, isNotEmpty);
      expect(detail.langsForForm('char_002_amiya'), isNotEmpty);
      expect(detail.artwork.where((a) => a.isSkin), isNotEmpty);

      // 异格名称检索与小队多成员检索均应命中真实随包索引。
      final chenAltVoices = extraEngine.search(
        const LoreExtraSearchQuery(
          rawQuery: '假日威龙陈',
          sourceTypes: {LoreExtraSourceType.voice},
        ),
      );
      expect(chenAltVoices.hits, isNotEmpty);
      expect(
        chenAltVoices.hits.every((h) => h.doc.formId == 'char_1013_chen2'),
        isTrue,
      );

      final warfarinSquads = extraEngine.search(
        const LoreExtraSearchQuery(
          personId: 'op:char_171_bldsk',
          sourceTypes: {LoreExtraSourceType.roguelike},
        ),
      );
      expect(
        warfarinSquads.hits.any((h) => h.doc.title == '卡兹戴尔联谊会'),
        isTrue,
      );

      // 验证真实随包人物：第 20 条之后的语音可通过 readArgs 精准读取，且多形态语种差异按 formId 分组返回。
      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      final storyEngine = await openTestStorySearchEngine(
        meta: const StoryIndexMeta(
          version: storyIndexFormatVersion,
          bucketCount: 4,
          storiesPerChunk: 24,
          stories: [],
          speakers: [],
        ),
        blocks: const [],
      );
      final realProvider = AppLoreProvider(
        storyEngineLoader: () async => storyEngine,
        characterRepository: charRepo,
        storyRepository: StoryRepository(store),
        extraSearchEngineLoader: () async => extraEngine,
        roguelikeRepository: rlRepo,
      );

      final annivSearch = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: realProvider,
        toolName: 'lore_search',
        arguments: {
          'sourceTypes': ['voice'],
          'query': '周年庆典',
          'formId': 'char_1013_chen2',
        },
      );
      expect(annivSearch.isError, isFalse);
      final annivReadArgs =
          (annivSearch.payload['extraHits'] as List).first['readArgs']
              as Map<String, Object?>;
      expect(annivReadArgs['entryId'], 'CN_044');
      final annivRead = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: realProvider,
        toolName: 'lore_read',
        arguments: annivReadArgs,
      );
      expect(annivRead.isError, isFalse);
      expect((annivRead.payload['voices'] as List).single['id'], 'CN_044');

      // 梓兰基础形态 4 语种、异格形态 2 语种：未传 formId 时返回 voiceLangsByForm，不返回误导性单形态 voiceLangs。
      final orchidVoices = await StoryEditorToolExecutor.executeLoreTool(
        loreProvider: realProvider,
        toolName: 'lore_read',
        arguments: {
          'target': 'character',
          'personId': 'op:char_278_orchid',
          'section': 'voices',
        },
      );
      expect(orchidVoices.isError, isFalse);
      expect(orchidVoices.payload['voiceLangs'], isNull);
      final langsByForm =
          orchidVoices.payload['voiceLangsByForm'] as Map<String, Object?>;
      expect(langsByForm.length, greaterThanOrEqualTo(2));
      expect((langsByForm['char_278_orchid'] as List).length, 4);
      final altLangs = langsByForm.entries
          .firstWhere((e) => e.key != 'char_278_orchid')
          .value as List;
      expect(altLangs.length, 2);
    });
  });
}

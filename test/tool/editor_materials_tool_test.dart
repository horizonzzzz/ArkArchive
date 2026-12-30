import 'dart:convert';
import 'dart:io';

import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../tool/editor_materials/build.dart';
import '../../tool/editor_materials/character_mapper.dart';
import '../../tool/editor_materials/script_scanner.dart';

CharacterArchiveSnapshot _sampleArchive() => CharacterArchiveSnapshot(
  version: 'deadbeef01234567',
  people: const [
    ArchivePersonRecord(
      id: 'op:char_002_amiya',
      kind: 'operator',
      name: '阿米娅',
      formIds: ['char_002_amiya', 'char_1001_amiya2', 'char_1037_amiya3'],
      artCandidateUrls: [],
    ),
    ArchivePersonRecord(
      id: 'op:char_003_kalts',
      kind: 'operator',
      name: '凯尔希',
      formIds: ['char_003_kalts', 'char_1052_kalts2'],
      artCandidateUrls: [],
    ),
    ArchivePersonRecord(
      id: 'npc:%E5%8D%9A%E5%A3%AB',
      kind: 'npc',
      name: '博士',
      formIds: [],
      artCandidateUrls: [],
    ),
    ArchivePersonRecord(
      id: 'npc:unique_a',
      kind: 'npc',
      name: '唯一甲',
      formIds: [],
      artCandidateUrls: [
        'https://media.prts.wiki/2/26/Avg_avg_npc_426_1-1\$1.png',
        'https://media.prts.wiki/a/ae/Avg_avg_npc_177.png',
      ],
    ),
    ArchivePersonRecord(
      id: 'npc:shared_b',
      kind: 'npc',
      name: '共用乙',
      formIds: [],
      artCandidateUrls: ['https://media.prts.wiki/a/ae/Avg_avg_npc_177.png'],
    ),
  ],
);

Map<String, dynamic> _overlayCharEntry(String baseKey) => {
  'size': {'x': 900.0, 'y': 900.0},
  'pos': {'x': 0.0, 'y': 150.0},
  'bodies': [1],
  'groups': [
    {
      'mode': 'face_overlay',
      'base': '$baseKey/$baseKey\$1',
      'faceRect': {'x': 400, 'y': 80, 'w': 100, 'h': 100},
    },
  ],
  'array': [
    {
      'name': '1\$1',
      'alias': '',
      'group': 0,
      'face': '$baseKey/1\$1',
      'body': 0,
      'index': 0,
    },
  ],
};

Map<String, dynamic> _singleCharEntry(
  String baseKey, {
  String alias = 'normal',
}) => {
  'size': {'x': 900.0, 'y': 900.0},
  'pos': {'x': 0.0, 'y': 150.0},
  'groups': <dynamic>[],
  'array': [
    {
      'name': baseKey,
      'alias': alias,
      'group': -1,
      'image': '$baseKey/$baseKey',
      'body': 0,
      'index': 0,
    },
  ],
};

void main() {
  group('character_mapper 归属优先级与校验', () {
    test('优先级：手工覆盖 > artCandidates 唯一反查 > 干员 ID/形态最长前缀 > 未命中', () {
      final archive = _sampleArchive();
      final charactersTable = <String, dynamic>{
        'avg_003_kalts_1': _overlayCharEntry('avg_003_kalts_1'),
        'char_003_kalts_1': _singleCharEntry('char_003_kalts_1'),
        'avg_1052_kalts2_1': _overlayCharEntry('avg_1052_kalts2_1'),
        'avg_1001_amiya2_1': _overlayCharEntry('avg_1001_amiya2_1'),
        'AVG_char_002_amiya_1': _overlayCharEntry('AVG_char_002_amiya_1'),
        'avgnew_002_amiya_1': _overlayCharEntry('avgnew_002_amiya_1'),
        'avg_npc_426_1': _overlayCharEntry('avg_npc_426_1'),
        'avg_npc_177': _singleCharEntry('avg_npc_177'),
        'avg_npc_999_1': _overlayCharEntry('avg_npc_999_1'),
        'avg_6D5_1': _singleCharEntry('avg_6D5_1'),
        'avg_doc_1': _overlayCharEntry('avg_doc_1'),
        'char_empty': _singleCharEntry('char_empty'),
      };

      final overrides = parseArtOverrides({
        'avg_6D5_1': null,
        'avg_doc_1': 'npc:%E5%8D%9A%E5%A3%AB',
        'char_empty': null,
      }, archive.peopleById.keys.toSet());

      final result = mapCharacterArt(
        charactersTable: charactersTable,
        archive: archive,
        overrides: overrides,
      );

      // 凯尔希 avg 与 char 分别保留独立基础键，不合并，但同归属 op:char_003_kalts。
      expect(
        result.attributions['avg_003_kalts_1']?.personId,
        'op:char_003_kalts',
      );
      expect(
        result.attributions['char_003_kalts_1']?.personId,
        'op:char_003_kalts',
      );
      expect(
        result.attributions['avg_1052_kalts2_1']?.personId,
        'op:char_003_kalts',
      );

      // forms[].id 与 avg_char_ / avgnew_ 前缀均能命中。
      expect(
        result.attributions['avg_1001_amiya2_1']?.personId,
        'op:char_002_amiya',
      );
      expect(
        result.attributions['avg_char_002_amiya_1']?.personId,
        'op:char_002_amiya',
      );
      expect(
        result.attributions['avgnew_002_amiya_1']?.personId,
        'op:char_002_amiya',
      );

      // artCandidates 唯一命中自动归属；多人物共享记录到 ambiguousArtKeys 且不自动绑定。
      expect(result.attributions['avg_npc_426_1']?.personId, 'npc:unique_a');
      expect(result.attributions['avg_npc_426_1']?.source, 'art_candidates');
      expect(result.attributions['avg_npc_177']?.personId, isNull);
      expect(result.attributions['avg_npc_177']?.kind, 'npc');
      expect(result.ambiguousArtKeys['avg_npc_177'], [
        'npc:shared_b',
        'npc:unique_a',
      ]);

      // 手工覆盖生效，显式 null 禁止回退。
      expect(
        result.attributions['avg_doc_1']?.personId,
        'npc:%E5%8D%9A%E5%A3%AB',
      );
      expect(result.attributions['avg_doc_1']?.source, 'override');
      expect(result.attributions['avg_6d5_1']?.personId, isNull);
      expect(result.attributions['avg_6d5_1']?.source, 'override_unattributed');
      expect(result.attributions['char_empty']?.personId, isNull);
      expect(result.attributions['char_empty']?.kind, 'other');

      // 未命中 NPC 键保留 kind='npc' 且无 personId。
      expect(result.attributions['avg_npc_999_1']?.personId, isNull);
      expect(result.attributions['avg_npc_999_1']?.kind, 'npc');
    });

    test('覆盖表校验：悬空 personId 与大小写重复键直接报错', () {
      final validIds = {'op:char_002_amiya'};
      expect(
        () => parseArtOverrides({'avg_test_1': 'op:char_missing'}, validIds),
        throwsFormatException,
      );
      expect(
        () => parseArtOverrides({
          'avg_test_1': 'op:char_002_amiya',
          'AVG_TEST_1': null,
        }, validIds),
        throwsFormatException,
      );
    });

    test('手工覆盖可显式阻止干员前缀回退，且覆盖表优于冲突的 artCandidates', () {
      final archive = _sampleArchive();
      final result = mapCharacterArt(
        charactersTable: {
          'avg_003_kalts_1': _overlayCharEntry('avg_003_kalts_1'),
          'avg_npc_177': _singleCharEntry('avg_npc_177'),
        },
        archive: archive,
        overrides: {'avg_003_kalts_1': null, 'avg_npc_177': 'npc:unique_a'},
      );
      expect(result.attributions['avg_003_kalts_1']?.personId, isNull);
      expect(result.attributions['avg_npc_177']?.personId, 'npc:unique_a');
      expect(result.ambiguousArtKeys, isEmpty);
    });
    test('sharedPersonIds 自动汇总冲突键、显式 null 通用键与人工共用表', () {
      final archive = _sampleArchive();
      final charactersTable = {
        'avg_npc_177': _singleCharEntry('avg_npc_177'),
        'avg_npc_426_1': _singleCharEntry('avg_npc_426_1'),
      };
      final sharedOverrides = parseSharedArtMap({
        'avg_npc_426_1': ['npc:shared_b', 'npc:unique_a'],
      }, archive.peopleById.keys.toSet());
      final mapping = mapCharacterArt(
        charactersTable: charactersTable,
        archive: archive,
        overrides: const {},
        sharedOverrides: sharedOverrides,
      );
      // 冲突键保留 personId 为 null，并将全部候选人物写入 sharedPersonIds。
      expect(mapping.attributions['avg_npc_177']?.personId, isNull);
      expect(mapping.attributions['avg_npc_177']?.sharedPersonIds, [
        'npc:shared_b',
        'npc:unique_a',
      ]);
      // 已有唯一归属的键剔除自身 personId，仅保留其余共用人物。
      expect(mapping.attributions['avg_npc_426_1']?.personId, 'npc:unique_a');
      expect(mapping.attributions['avg_npc_426_1']?.sharedPersonIds, [
        'npc:shared_b',
      ]);
      // null 覆盖但存在 artCandidates 的通用剪影同样保留检索关联。
      final nullMapping = mapCharacterArt(
        charactersTable: charactersTable,
        archive: archive,
        overrides: const {'avg_npc_426_1': null},
      );
      expect(nullMapping.attributions['avg_npc_426_1']?.personId, isNull);
      expect(nullMapping.attributions['avg_npc_426_1']?.sharedPersonIds, [
        'npc:unique_a',
      ]);
      expect(
        () => parseSharedArtMap({
          'avg_npc_426_1': ['npc:missing'],
        }, archive.peopleById.keys.toSet()),
        throwsFormatException,
      );
    });

    test('findUnboundOperatorAvgCandidates 提示未绑定干员的 avg_npc_* 候选', () {
      final archive = _sampleArchive();
      final charactersTable = {'avg_npc_999': _singleCharEntry('avg_npc_999')};
      final scanner = ScriptMaterialScanner(charactersTable: charactersTable)
        ..scanStory(
          storyPath: 'obt/main/sample',
          chapterTitle: '示例章节',
          source: '''
[charslot(slot="m",name="avg_npc_999")]
[name="阿米娅"]第一句
[name="阿米娅"]第二句
[name="阿米娅"]第三句
[name="阿米娅"]第四句
[name="阿米娅"]第五句
[charslot(slot="m",name="avg_npc_999")]
[name="博士"]旁白
''',
        );
      final mapping = mapCharacterArt(
        charactersTable: charactersTable,
        archive: archive,
        overrides: const {},
      );
      final candidates = findUnboundOperatorAvgCandidates(
        mapping: mapping,
        archive: archive,
        scanner: scanner,
      );
      expect(candidates, hasLength(1));
      expect(candidates.single['baseKey'], 'avg_npc_999');
      expect(candidates.single['candidatePersonId'], 'op:char_002_amiya');
      expect(candidates.single['matchedLines'], 5);
    });
  });

  group('script_scanner 四类统计与单篇去重', () {
    test('同篇多次出现只计 1 次，篇章按出场数降序取前 3 且解析全部支持指令', () {
      final scanner = ScriptMaterialScanner(
        charactersTable: {
          'avg_003_kalts_1': _overlayCharEntry('avg_003_kalts_1'),
          'char_003_kalts_1': _singleCharEntry('char_003_kalts_1'),
        },
      );

      const script1 = '''
[Background(image="BG_Corridor")]
[Background(image="bg_corridor")]
[gridbg(imagegroup="bg_a/bg_b")]
[interlude(type=2, name="bg_interlude")]
[interlude(type=3, name="avg_003_kalts_1#1\$1")]
[interlude(type=3, name="nonexistent_cutin")]
[avgdisplay(name="bg_display", style="bg")]
[avgdisplay(name="not_a_bg", style="1")]
[Image(image="Avg_40_01")]
[Image(image="avg_40_01")]
[largeimg(cggroup="cg_x/cg_y")]
[charslot(slot="m", name="avg_003_kalts_1#1\$1")]
[charslot(slot="l", name="avg_003_kalts_1#2\$1")]
[Character(name="char_003_kalts_1", name2="char_empty")]
[charactercutin(name="char_003_kalts_1@normal")]
[PlayMusic(intro="\$M_Sys_Intro", key="\$M_Sys_Loop")]
[PlaySound(key="\$D_Gen_Walk_N")]
[PlaySound(key="\$d_gen_walk_n")]
''';

      scanner.scanStory(
        storyPath: 'obt/main/s1',
        chapterTitle: '孤星',
        source: script1,
      );
      scanner.scanStory(
        storyPath: 'obt/main/s2',
        chapterTitle: '孤星',
        source: '[Background(image="bg_corridor")]\n[PlayMusic(key="\$m_sys_loop")]',
      );
      scanner.scanStory(
        storyPath: 'obt/main/s3',
        chapterTitle: '第十四章',
        source: '[Background(image="bg_corridor")]',
      );
      scanner.scanStory(
        storyPath: 'obt/main/s4',
        chapterTitle: '巴别塔',
        source: '[Background(image="bg_corridor")]',
      );
      scanner.scanStory(
        storyPath: 'obt/main/s5',
        chapterTitle: '叙拉古人',
        source: '[Background(image="bg_corridor")]',
      );

      // 立绘：avg 与 char 分开计数，单篇去重，char_empty 忽略，interlude type=3 未命中不计。
      expect(scanner.characterArt['avg_003_kalts_1']?.scriptCount, 1);
      expect(scanner.characterArt['char_003_kalts_1']?.scriptCount, 1);
      expect(scanner.characterArt.containsKey('char_empty'), isFalse);
      expect(scanner.characterArt.containsKey('nonexistent_cutin'), isFalse);

      // 背景：5 篇中出现，topStories 最多 3 个，按篇数降序 + 字典序稳定。
      expect(scanner.backgrounds['bg_corridor']?.scriptCount, 5);
      expect(scanner.backgrounds['bg_corridor']?.topStories(), [
        '孤星',
        '叙拉古人',
        '巴别塔',
      ]);
      expect(
        scanner.backgrounds.keys,
        containsAll([
          'bg_corridor',
          'bg_a',
          'bg_b',
          'bg_interlude',
          'bg_display',
        ]),
      );
      expect(scanner.backgrounds.containsKey('not_a_bg'), isFalse);

      // CG：image + largeimg cggroup 均被收录，键小写。
      expect(scanner.cgs['avg_40_01']?.scriptCount, 1);
      expect(scanner.cgs['cg_x']?.scriptCount, 1);
      expect(scanner.cgs['cg_y']?.scriptCount, 1);

      // 音频：保留 $ 前缀并小写归一化，同篇去重。
      expect(scanner.audio[r'$m_sys_intro']?.scriptCount, 1);
      expect(scanner.audio[r'$m_sys_loop']?.scriptCount, 2);
      expect(scanner.audio[r'$d_gen_walk_n']?.scriptCount, 1);
    });
  });

  group('build.dart 确定性哈希、场景校验、离线复现与原子回滚', () {
    test('确定性版本号不依赖 Map 键插入顺序', () {
      final a = {
        'schema': 1,
        'characterArchiveVersion': 'v1',
        'thresholds': {'commonCgMinScripts': 3, 'commonCharacterTopN': 40},
        'characterArt': {
          'b': {'kind': 'npc'},
          'a': {'kind': 'operator'},
        },
        'backgrounds': <String, dynamic>{},
        'cgs': <String, dynamic>{},
        'audio': <String, dynamic>{},
      };
      final b = {
        'audio': <String, dynamic>{},
        'cgs': <String, dynamic>{},
        'backgrounds': <String, dynamic>{},
        'characterArt': {
          'a': {'kind': 'operator'},
          'b': {'kind': 'npc'},
        },
        'thresholds': {'commonCharacterTopN': 40, 'commonCgMinScripts': 3},
        'characterArchiveVersion': 'v1',
        'schema': 1,
      };
      final v1 = computeMaterialIndexVersion(a);
      final v2 = computeMaterialIndexVersion(b);
      expect(v1, v2);
      expect(v1, matches(RegExp(r'^[0-9a-f]{16}$')));
    });

    test('editor_scenes.json 校验拒绝未知背景或 CG 键', () {
      expect(
        () => parseCuratedScenes(
          {
            'backgrounds': {
              'bg_missing': {'label': '不存在的场景'},
            },
          },
          knownBackgrounds: {'bg_corridor'},
          knownCgs: {'avg_40_01'},
        ),
        throwsFormatException,
      );
      expect(
        () => parseCuratedScenes(
          {
            'cgs': {
              'cg_missing': {'label': '不存在的CG'},
            },
          },
          knownBackgrounds: {'bg_corridor'},
          knownCgs: {'avg_40_01'},
        ),
        throwsFormatException,
      );
    });

    test('parseCuratedScenes 与 parseCuratedExpressions 支持 summary/tags/expressions 并写入索引', () {
      final scenes = parseCuratedScenes(
        {
          'backgrounds': {
            'bg_rooftop': {
              'label': '雨夜天台',
              'category': '城邦·街景',
              'aliases': ['楼顶'],
              'summary': '雨夜高楼天台，霓虹微光，氛围压抑。',
              'tags': ['夜晚', '雨天', '天台', '夜晚'],
            },
          },
          'cgs': {
            'cg_core': {
              'label': '发光晶体核心',
              'category': '物件意象',
              'summary': '暗室中蓝白发光源石晶体特写。',
              'tags': ['暗光', '晶体', '特写'],
            },
          },
        },
        knownBackgrounds: const {'bg_rooftop'},
        knownCgs: const {'cg_core'},
      );
      expect(scenes.backgrounds['bg_rooftop']!.summary, '雨夜高楼天台，霓虹微光，氛围压抑。');
      expect(scenes.backgrounds['bg_rooftop']!.tags, ['夜晚', '雨天', '天台']);
      expect(scenes.cgs['cg_core']!.summary, '暗室中蓝白发光源石晶体特写。');

      final expressions = parseCuratedExpressions(
        {
          'avg_003_kalts_1': {'#1': '平静', '#2': '闭眼', '#3\$2': '严肃开口'},
        },
        knownCharacterArt: const {'avg_003_kalts_1'},
      );
      expect(expressions.entries['avg_003_kalts_1'], {
        '#1': '平静',
        '#2': '闭眼',
        '#3\$2': '严肃开口',
      });

      expect(
        () => parseCuratedExpressions(
          {
            'unknown_char': {'#1': '平静'},
          },
          knownCharacterArt: const {'avg_003_kalts_1'},
        ),
        throwsFormatException,
      );
      expect(
        () => parseCuratedExpressions(
          {
            'avg_003_kalts_1': {'bad_key': '平静'},
          },
          knownCharacterArt: const {'avg_003_kalts_1'},
        ),
        throwsFormatException,
      );

      final archive = _sampleArchive();
      final charactersTable = {
        'avg_003_kalts_1': _overlayCharEntry('avg_003_kalts_1'),
      };
      final mapping = mapCharacterArt(
        charactersTable: charactersTable,
        archive: archive,
        overrides: const {},
      );
      final scanner = ScriptMaterialScanner(charactersTable: charactersTable);
      final index = buildMaterialIndex(
        characterArchiveVersion: archive.version,
        mapping: mapping,
        scanner: scanner,
        backgroundPpu: const {'bg_rooftop': 80.0},
        exploreCgKeys: const {'cg_core'},
        scenes: scenes,
        expressionsData: expressions,
      );
      final bgMeta = (index['backgrounds'] as Map)['bg_rooftop'] as Map;
      expect(bgMeta['summary'], '雨夜高楼天台，霓虹微光，氛围压抑。');
      expect(bgMeta['tags'], ['夜晚', '雨天', '天台']);
      final charMeta = (index['characterArt'] as Map)['avg_003_kalts_1'] as Map;
      expect(charMeta['expressions'], {
        '#1': '平静',
        '#2': '闭眼',
        '#3\$2': '严肃开口',
      });
    });

    test('editor_audio.json 校验键集合与字段合法性', () {
      expect(
        () => parseCuratedAudio(
          {
            r'$d_gen_dooropen': {'label': '开门'},
          },
          knownAudio: {r'$d_gen_walk_n'},
        ),
        throwsFormatException,
      );
      expect(
        () => parseCuratedAudio(
          {
            r'$d_gen_walk_n': {'aliases': <String>[]},
          },
          knownAudio: {r'$d_gen_walk_n'},
        ),
        throwsFormatException,
      );
      expect(
        () => parseCuratedAudio(
          {
            r'$d_gen_walk_n': {
              'label': '脚步',
              'aliases': [''],
            },
          },
          knownAudio: {r'$d_gen_walk_n'},
        ),
        throwsFormatException,
      );
      final parsed = parseCuratedAudio(
        {
          r'$D_GEN_WALK_N': {
            'label': '脚步·行走',
            'category': '动作·脚步',
            'aliases': ['走路', '步行'],
          },
        },
        knownAudio: {r'$d_gen_walk_n'},
      );
      final entry = parsed.entries[r'$d_gen_walk_n']!;
      expect(entry.label, '脚步·行走');
      expect(entry.category, '动作·脚步');
      expect(entry.aliases, ['走路', '步行']);
    });

    test('端到端构建、离线字节级复现、--export-candidates 与失败保留旧资产', () async {
      final root = await Directory.systemTemp.createTemp(
        'editor-materials-test-',
      );
      addTearDown(() => root.delete(recursive: true));

      final charsDir = Directory('${root.path}/characters');
      await Directory('${charsDir.path}/details').create(recursive: true);
      await File('${charsDir.path}/index.json').writeAsString(
        jsonEncode({
          'schema': 1,
          'version': 'abcd1234abcd1234',
          'people': [
            {
              'id': 'op:char_003_kalts',
              'kind': 'operator',
              'name': '凯尔希',
              'forms': [
                {'id': 'char_003_kalts', 'label': '凯尔希'},
              ],
              'detailFile': 'op_char_003_kalts.json',
            },
          ],
        }),
      );
      await File(
        '${charsDir.path}/details/op_char_003_kalts.json',
      ).writeAsString(
        jsonEncode({'id': 'op:char_003_kalts', 'artCandidates': <dynamic>[]}),
      );

      final dataDir = Directory('${root.path}/data');
      await dataDir.create(recursive: true);
      await File('${dataDir.path}/editor_art_overrides.json')
          .writeAsString('{}');
      await File('${dataDir.path}/editor_audio.json').writeAsString(
        jsonEncode({
          r'$d_gen_walk_n': {
            'label': '脚步·行走',
            'category': '动作·脚步',
            'aliases': ['走路'],
          },
        }),
      );
      await File('${dataDir.path}/editor_scenes.json').writeAsString(
        jsonEncode({
          'backgrounds': {
            'bg_corridor': {
              'label': '罗德岛走廊',
              'category': '室内·建筑',
              'aliases': ['走廊'],
            },
          },
          'cgs': <String, dynamic>{},
        }),
      );

      final storiesDir = Directory('${root.path}/stories');
      await Directory('${storiesDir.path}/obt/main').create(recursive: true);
      await File('${storiesDir.path}/obt/main/s1.txt').writeAsString('''
[Background(image="bg_corridor")]
[Image(image="avg_40_01")]
[charslot(slot="m", name="avg_003_kalts_1#1\$1")]
[Character(name="char_003_kalts_1")]
[PlayMusic(key="\$m_sys_title")]
[PlaySound(key="\$d_gen_walk_n")]
''');

      final reviewFile = File('${root.path}/story_review_table.json');
      await reviewFile.writeAsString(
        jsonEncode({
          'main_1': {
            'name': '孤星',
            'infoUnlockDatas': [
              {'storyTxt': 'obt/main/s1'},
            ],
          },
        }),
      );

      final cacheDir = '${root.path}/cache';
      final outDir = '${root.path}/out';
      final reportDir = '${root.path}/report';

      final mockClient = MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('story_variables.json')) {
          return http.Response(
            jsonEncode({
              'm_sys_title': 'Sound_Beta_2/Music/m_sys_title',
              'MH_bite': 'Sound_Beta_2/SFX/mh_bite',
            }),
            200,
          );
        }
        if (path.endsWith('character.json')) {
          return http.Response(
            jsonEncode({
              'avg_003_kalts_1': _overlayCharEntry('avg_003_kalts_1'),
              'char_003_kalts_1': _singleCharEntry('char_003_kalts_1'),
              'AVG_502_Yato_1': _overlayCharEntry('AVG_502_Yato_1'),
            }),
            200,
          );
        }
        if (path.endsWith('background.json')) {
          return http.Response(
            jsonEncode({'bg_corridor': 68.25, 'bg_unused': 80.0}),
            200,
          );
        }
        if (path.endsWith('/explore')) {
          return http.Response(
            jsonEncode({
              'pageCount': 1,
              'entries': [
                {
                  'resource': {'type': 'image', 'id': 'avg_40_01'},
                },
                {
                  'resource': {'type': 'image', 'id': 'avg_40_02'},
                },
              ],
            }),
            200,
          );
        }
        return http.Response('Not Found', 404);
      });

      final optionsOnline = EditorMaterialsBuildOptions([
        '--cache',
        cacheDir,
        '--stories-cache',
        storiesDir.path,
        '--story-review',
        reviewFile.path,
        '--characters-dir',
        charsDir.path,
        '--data-dir',
        dataDir.path,
        '--out',
        outDir,
        '--report-dir',
        reportDir,
        '--export-candidates',
      ]);

      final run1 = await buildEditorMaterials(
        optionsOnline,
        mockClient,
        verbose: false,
      );
      expect(run1.exitCode, 0);

      final indexBytes1 = await File('$outDir/material_index.json')
          .readAsBytes();
      final catalogBytes1 = await File('$outDir/media_catalog.json')
          .readAsBytes();

      // 校验候选 CSV 已通过 exporter.dart 导出。
      expect(await File('$reportDir/scene_candidates.csv').exists(), isTrue);
      expect(await File('$reportDir/bgm_stories.csv').exists(), isTrue);
      expect(
        await File('$reportDir/expression_candidates.csv').exists(),
        isTrue,
      );
      expect(await File('$reportDir/report.json').exists(), isTrue);

      // 校验 media_catalog.json 去掉 bodies 且保留原始大小写与 MediaCatalog 可直接读取。
      final decodedCatalog =
          jsonDecode(utf8.decode(catalogBytes1)) as Map<String, dynamic>;
      expect(decodedCatalog.keys.toSet(), {
        'characters',
        'variables',
        'backgroundPpu',
      });
      final charsMap = decodedCatalog['characters'] as Map<String, dynamic>;
      expect(charsMap.containsKey('AVG_502_Yato_1'), isTrue);
      expect(
        (charsMap['avg_003_kalts_1'] as Map<String, dynamic>).containsKey(
          'bodies',
        ),
        isFalse,
      );
      final mediaCatalog = MediaCatalog(
        characters: charsMap,
        variables: decodedCatalog['variables'] as Map<String, dynamic>,
        backgroundPpu: decodedCatalog['backgroundPpu'] as Map<String, dynamic>,
      );
      final avgKalts = mediaCatalog.character('avg_003_kalts_1#1');
      final charKalts = mediaCatalog.character('char_003_kalts_1');
      expect(avgKalts, isNotNull);
      expect(charKalts, isNotNull);
      expect(avgKalts!.body, isNot(equals(charKalts!.body)));
      expect(avgKalts.face, isNotNull);
      expect(avgKalts.faceRect, isNotNull);
      expect(mediaCatalog.audio(r'$m_sys_title'), isNotNull);
      expect(mediaCatalog.audio(r'$MH_bite'), isNotNull);

      // 离线二次构建：不允许发起任何网络请求，且产出字节级完全一致。
      final offlineClient = MockClient(
        (_) async => throw StateError('离线模式不应触发网络请求'),
      );
      final optionsOffline = EditorMaterialsBuildOptions([
        '--cache',
        cacheDir,
        '--stories-cache',
        storiesDir.path,
        '--story-review',
        reviewFile.path,
        '--characters-dir',
        charsDir.path,
        '--data-dir',
        dataDir.path,
        '--out',
        outDir,
        '--report-dir',
        reportDir,
        '--offline',
      ]);
      final run2 = await buildEditorMaterials(
        optionsOffline,
        offlineClient,
        verbose: false,
      );
      expect(run2.index['version'], run1.index['version']);
      expect(
        await File('$outDir/material_index.json').readAsBytes(),
        indexBytes1,
      );
      expect(
        await File('$outDir/media_catalog.json').readAsBytes(),
        catalogBytes1,
      );

      // 破坏覆盖表后构建失败，必须完整保留先前成功资产。
      await File('${dataDir.path}/editor_art_overrides.json')
          .writeAsString(jsonEncode({'avg_003_kalts_1': 'op:does_not_exist'}));
      await expectLater(
        buildEditorMaterials(optionsOffline, offlineClient, verbose: false),
        throwsFormatException,
      );
      expect(
        await File('$outDir/material_index.json').readAsBytes(),
        indexBytes1,
      );
      expect(
        await File('$outDir/media_catalog.json').readAsBytes(),
        catalogBytes1,
      );
    });
  });

  group('随包真实资产与纯 Dart 约束验收', () {
    test('tool/editor_materials 全部脚本为纯 Dart，不依赖 dart:ui 或 flutter', () async {
      final toolDir = Directory('tool/editor_materials');
      final dartFiles = await toolDir
          .list()
          .where((e) => e is File && e.path.endsWith('.dart'))
          .cast<File>()
          .toList();
      expect(dartFiles, isNotEmpty);
      for (final file in dartFiles) {
        final content = await file.readAsString();
        expect(content, isNot(contains("import 'dart:ui'")), reason: file.path);
        expect(content, isNot(contains('package:flutter/')), reason: file.path);
      }
    });

    test(
      '真实 assets/editor/material_index.json 与 media_catalog.json 完整且无悬空引用',
      () async {
        final materialIndexFile = File('assets/editor/material_index.json');
        final mediaCatalogFile = File('assets/editor/media_catalog.json');
        expect(await materialIndexFile.exists(), isTrue);
        expect(await mediaCatalogFile.exists(), isTrue);

        final indexRaw = await materialIndexFile.readAsString();
        final catalogRaw = await mediaCatalogFile.readAsString();
        final index = jsonDecode(indexRaw) as Map<String, dynamic>;
        final catalogJson = jsonDecode(catalogRaw) as Map<String, dynamic>;

        // 校验 schema 与确定性 version。
        expect(index['schema'], 1);
        expect(index['version'], computeMaterialIndexVersion(index));

        // 校验人物档案版本一致且零悬空 personId。
        final charArchive = jsonDecode(
          await File('assets/characters/index.json').readAsString(),
        ) as Map<String, dynamic>;
        expect(index['characterArchiveVersion'], charArchive['version']);
        final validPersonIds = {
          for (final p in charArchive['people'] as List)
            (p as Map<String, dynamic>)['id'] as String,
        };

        final characterArt = index['characterArt'] as Map<String, dynamic>;
        final backgrounds = index['backgrounds'] as Map<String, dynamic>;
        final cgs = index['cgs'] as Map<String, dynamic>;
        final audio = index['audio'] as Map<String, dynamic>;

        // 四类键均为小写；audio 含 $ 变量键。
        for (final table in [characterArt, backgrounds, cgs, audio]) {
          for (final key in table.keys) {
            expect(key, key.toLowerCase(), reason: '键必须小写：$key');
          }
        }
        expect(audio.keys.any((k) => k.startsWith(r'$')), isTrue);
        expect(audio.containsKey(r'$d_gen_walk_n'), isTrue);
        expect(
          (audio[r'$d_gen_walk_n'] as Map<String, dynamic>)['label'],
          '脚步·行走',
        );
        expect(
          (audio[r'$d_gen_walk_n'] as Map<String, dynamic>)['category'],
          '动作·脚步',
        );

        // 校验无悬空 personId 及 avg_* 干员覆盖率 >= 94%。
        var avgOpTotal = 0;
        var avgOpMatched = 0;
        for (final entry in characterArt.entries) {
          final meta = entry.value as Map<String, dynamic>;
          final personId = meta['personId'] as String?;
          if (personId != null) {
            expect(
              validPersonIds.contains(personId),
              isTrue,
              reason: '悬空 personId：${entry.key} -> $personId',
            );
          }
          if (entry.key.startsWith('avg_') &&
              !entry.key.startsWith('avg_npc_')) {
            avgOpTotal++;
            if (personId != null) avgOpMatched++;
          }
        }
        expect(avgOpTotal, greaterThan(300));
        expect(avgOpMatched / avgOpTotal, greaterThanOrEqualTo(0.94));

        // 凯尔希 avg 与 char 均为独立形象，不合并。
        final avgKaltsMeta =
            characterArt['avg_003_kalts_1'] as Map<String, dynamic>?;
        final charKaltsMeta =
            characterArt['char_003_kalts_1'] as Map<String, dynamic>?;
        expect(avgKaltsMeta?['personId'], 'op:char_003_kalts');
        expect(charKaltsMeta?['personId'], 'op:char_003_kalts');
        expect(avgKaltsMeta?['scriptCount'], greaterThan(0));
        expect(charKaltsMeta?['scriptCount'], greaterThan(0));

        // 已知例外键核对。
        expect((characterArt['avg_6d5_1'] as Map)['personId'], isNull);
        expect(
          (characterArt['avg_doc_1'] as Map)['personId'],
          'npc:%E5%8D%9A%E5%A3%AB',
        );
        expect(
          (characterArt['avg_226_weed_1'] as Map)['personId'],
          'op:char_261_sddrag',
        );
        expect((backgrounds['bg_corridor'] as Map)['label'], '罗德岛走廊');
        expect((backgrounds['bg_lungmen_n'] as Map)['label'], '龙门夜景街角');
        expect(cgs.length, greaterThanOrEqualTo(1900));

        // 校验 media_catalog.json 可直接被 MediaCatalog 加载并解析。
        expect(catalogJson.keys.toSet(), {
          'characters',
          'variables',
          'backgroundPpu',
        });
        final mediaCatalog = MediaCatalog(
          characters: catalogJson['characters'] as Map<String, dynamic>,
          variables: catalogJson['variables'] as Map<String, dynamic>,
          backgroundPpu: catalogJson['backgroundPpu'] as Map<String, dynamic>,
        );
        final avgKaltsArt = mediaCatalog.character('avg_003_kalts_1#1');
        final charKaltsArt = mediaCatalog.character('char_003_kalts_1');
        expect(avgKaltsArt, isNotNull);
        expect(charKaltsArt, isNotNull);
        expect(avgKaltsArt!.body, isNot(equals(charKaltsArt!.body)));
        expect(avgKaltsArt.face, isNotNull);
        expect(charKaltsArt.face, isNull);
        expect(mediaCatalog.character('AVG_char_501_Durin_1'), isNotNull);
        expect(mediaCatalog.audio(r'$d_gen_walk_n'), isNotNull);
        expect(mediaCatalog.backgroundPpu['bg_corridor'], isA<num>());
        final curated = parseCuratedAudio(
          jsonDecode(await File('tool/data/editor_audio.json').readAsString()),
          knownAudio: audio.keys.toSet(),
        );
        expect(curated.entries.length, greaterThanOrEqualTo(300));
        final bgm = curated.entries.entries.where(
          (e) => e.key.startsWith(r'$m'),
        );
        expect(bgm.length, greaterThanOrEqualTo(300));
        expect(bgm.every((e) => e.value.category.isNotEmpty), isTrue);
        for (final entry in curated.entries.entries) {
          final merged = audio[entry.key] as Map<String, dynamic>;
          expect(merged['label'], entry.value.label);
          expect(merged['category'], entry.value.category);
          expect(merged['aliases'], entry.value.aliases);
        }
      },
    );
  });
}

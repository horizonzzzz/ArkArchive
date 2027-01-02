import 'dart:convert';
import 'dart:io';

import 'package:arknights_story_player/story_player/script.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../tool/character_index/artwork.dart';
import '../../tool/character_index/build.dart';
import '../../tool/character_index/bundle.dart';
import '../../tool/character_index/catalog.dart';
import '../../tool/character_index/lore_extra.dart';
import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/lore_extra/lore_extra_format.dart';
import 'package:arknights_story_player/app/lore_extra/lore_extra_search.dart';

Map<String, dynamic> unit(
  String name, {
  String english = '',
  String profession = 'CASTER',
  bool obtainable = true,
}) => {
  'name': name,
  'appellation': english,
  'profession': profession,
  'rarity': 'TIER_5',
  'isNotObtainable': !obtainable,
};

CharacterCatalog catalog({List<dynamic> merges = const []}) {
  return CharacterCatalog()..loadOperators(
    characters: {
      'char_001_base': unit('甲', english: 'Alpha'),
      'char_002_alt': unit('异格甲', english: 'Alpha the Second'),
      'char_003_other': unit('乙', english: 'Beta'),
      'char_004_summon': unit('召唤物', profession: 'TOKEN'),
      'char_005_hidden': unit('未实装', obtainable: false),
    },
    patches: {
      'patchChars': {'char_006_patch': unit('甲', profession: 'WARRIOR')},
      'infos': {
        'char_001_base': {
          'tmplIds': ['char_001_base', 'char_006_patch'],
        },
      },
    },
    handbook: {
      'handbookDict': {
        'char_001_base': {
          'storyTextAudio': [
            {
              'storyTitle': '档案',
              'stories': [
                {'storyText': '基础资料', 'unLockType': 'DIRECT'},
                {
                  'storyText': '深层经历',
                  'unLockType': 'TRUST',
                  'patchIdList': ['char_006_patch'],
                },
              ],
            },
          ],
        },
      },
    },
    merges: merges,
  );
}

void addStories(CharacterCatalog catalog, List<String> paths) {
  catalog.loadStories({
    'group': {
      'entryType': 'ACTIVITY',
      'name': '测试活动',
      'infoUnlockDatas': [
        for (final path in paths)
          {'storyTxt': path, 'storyName': path, 'storyCanShow': false},
      ],
    },
  });
}

String npcTable(List<String> rows) =>
    '<table><tr><th>名称/代号</th><th>简介</th><th>出处</th><th>立绘</th></tr>'
    '${rows.join()}</table>';
String npcRow(String name, {String image = ''}) =>
    '<tr><td>$name</td><td>包含结局的简介</td><td>测试活动</td><td>$image</td></tr>';

void main() {
  _catalogTests();
  _buildTests();
  _assetTests();
}

void _catalogTests() {
  test('官方 patch 合并为同一人物，英文候选不自动归并', () {
    final value = catalog();
    expect(value.people.length, 3);
    expect(value.people['op:char_001_base']!.forms.map((f) => f['id']), [
      'char_001_base',
      'char_006_patch',
    ]);
    expect(value.people.containsKey('op:char_002_alt'), isTrue);
    expect(value.mergeCandidates.single['alt'], 'char_002_alt');
    expect(value.patchFormCount, 1);
  });

  test('人工异格归并同时合并称呼和出场', () {
    final value = catalog(
      merges: [
        {'base': 'char_001_base', 'alt': 'char_002_alt'},
      ],
    );
    addStories(value, ['activities/demo/one']);
    value.scanStory(
      'activities/demo/one',
      utf8.encode('''[name=甲]第一句
[name=异格甲]第二句
[name=甲（近卫）]第三句'''),
    );
    final person = value.people['op:char_001_base']!;
    expect(value.people.length, 2);
    expect(person.forms.length, 3);
    expect(person.appearances.length, 1);
    expect(person.lineCount, 3);
  });

  test('卡片头像跟随标准形态，不因立绘候选插入顺序漂移', () {
    // character_table 的键序不保证标准形态在前，异格键序在前是常态。
    final value = CharacterCatalog()
      ..loadOperators(
        characters: {
          'char_902_altfirst': unit('异格甲', english: 'Alpha the Second'),
          'char_901_base': unit('甲', english: 'Alpha'),
        },
        patches: {
          'patchChars': <String, dynamic>{},
          'infos': <String, dynamic>{},
        },
        handbook: {'handbookDict': <String, dynamic>{}},
        merges: [
          {'base': 'char_901_base', 'alt': 'char_902_altfirst'},
        ],
      );
    final person = value.people['op:char_901_base']!;
    expect(person.forms.first['id'], 'char_901_base');
    for (final art in person.artCandidates) {
      art['verified'] = true;
    }
    expect(person.portrait?['formId'], 'char_901_base');
    expect(person.portrait?['kind'], 'elite0');
    expect(
      Uri.decodeFull(person.toIndex()['portraitUrl'] as String),
      contains('立绘_甲_1'),
    );
    // 画廊候选同样对齐 forms 顺序，避免详情页立绘序列漂移。
    expect(
      person.artCandidates.take(3).map((a) => a['formId']),
      everyElement('char_901_base'),
    );
  });

  test('标准形态立绘缺失时退回其它形态，有图仍好过占位', () {
    final value = CharacterCatalog()
      ..loadOperators(
        characters: {
          'char_902_altfirst': unit('异格甲'),
          'char_901_base': unit('甲'),
        },
        patches: {
          'patchChars': <String, dynamic>{},
          'infos': <String, dynamic>{},
        },
        handbook: {'handbookDict': <String, dynamic>{}},
        merges: [
          {'base': 'char_901_base', 'alt': 'char_902_altfirst'},
        ],
      );
    final person = value.people['op:char_901_base']!;
    for (final art in person.artCandidates) {
      art['verified'] =
          art['formId'] != 'char_901_base' || art['kind'] != 'elite0';
    }
    expect(person.portrait?['formId'], 'char_902_altfirst');
    final statistics = value.statistics();
    expect(statistics['baseFormPortraitCoverage'], 0);
    expect(statistics['operatorsWithFallbackPortrait'], 1);
  });

  test('基准形态立绘覆盖率按干员标准形态统计', () {
    final value = catalog(
      merges: [
        {'base': 'char_001_base', 'alt': 'char_002_alt'},
      ],
    );
    for (final person in value.people.values) {
      for (final art in person.artCandidates) {
        art['verified'] = art['formId'] != 'char_002_alt';
      }
    }
    // char_003_other 标准形态有图，甲的标准形态也有图，覆盖率应为 1。
    expect(value.statistics()['baseFormPortraitCoverage'], 1);
    expect(value.statistics()['operatorsWithFallbackPortrait'], 0);
  });

  test('npc_extra：边缘人物建卡、伪装归并公开称呼', () {
    final value = catalog()..loadNpcs(npcTable([npcRow('已知人物')]));
    value.loadAliases({'真实姓名': 'op:char_001_base'});
    value.loadNpcExtras({
      '边缘人物': {
        'faction': '维多利亚',
        'avg': 'avg_npc_777_1',
        'aliases': ['“军官”'],
      },
      '“甲”': {'mergeInto': 'op:char_001_base'},
      '已知人物': {'avg': 'avg_npc_888_1'},
    });
    final person = value.people['npc:%E8%BE%B9%E7%BC%98%E4%BA%BA%E7%89%A9']!;
    expect(person.kind, 'npc');
    expect(person.faction, '维多利亚');
    expect(person.aliases, contains('“军官”'));
    // 皮肤索引枚举 _1.._4，交给图片校验淘汰，构建期不做网络请求。
    expect(
      person.artCandidates.map((a) => Uri.decodeFull(a['url'] as String)),
      everyElement(contains('Avg_avg_npc_777_')),
    );
    expect(person.artCandidates.length, 4);
    expect(person.artCandidates.first.containsKey('spoiler'), isFalse);
    // 已有卡片只补充候选，不重建。
    final known = value.people['npc:%E5%B7%B2%E7%9F%A5%E4%BA%BA%E7%89%A9']!;
    expect(
      known.artCandidates.any(
        (a) => (a['url'] as String).contains('Avg_avg_npc_888'),
      ),
      isTrue,
    );
    // 归并称呼同时用于台词归属和搜索。
    final op = value.people['op:char_001_base']!;
    addStories(value, ['activities/demo/one']);
    value.scanStory('activities/demo/one', utf8.encode('[name=“甲”]一句伪装台词'));
    expect(op.lineCount, 1);
    expect(op.aliases, contains('“甲”'));
    expect(op.toIndex()['searchText'] as String, contains('“甲”'));
  });

  test('npc_extra：拒绝伪装目标缺失、阻塞名单与称呼冲突', () {
    final value = catalog()..blocklist.add('？？？');
    expect(
      () => value.loadNpcExtras({
        '甲': {'mergeInto': 'op:char_missing'},
      }),
      throwsFormatException,
    );
    expect(
      () => value.loadNpcExtras({
        '？？？': {'mergeInto': 'op:char_001_base'},
      }),
      throwsFormatException,
    );
    expect(
      () => value.loadNpcExtras({
        '乙': {'mergeInto': '甲卡'},
      }),
      throwsFormatException,
    );
    value.loadAliases({'冲突名': 'op:char_003_other'});
    expect(
      () => value.loadNpcExtras({
        '冲突名': {'mergeInto': 'op:char_001_base'},
      }),
      throwsFormatException,
    );
  });

  test('未归属说话人记录立绘共现证据与篇目数', () {
    final value = catalog();
    addStories(value, ['activities/demo/one', 'activities/demo/two']);
    value.scanStory(
      'activities/demo/one',
      utf8.encode(
        '[Character(name="char_a_1",name2="char_b_1")]\n[name=边缘人物]你好',
      ),
    );
    value.scanStory(
      'activities/demo/two',
      utf8.encode('[Character(name="char_a_1")]\n[name=边缘人物]又见面了'),
    );
    final item = value.unmatched['边缘人物']!;
    expect(item['lineCount'], 2);
    expect((item['stories'] as Set).length, 2);
    expect(item['avgKeys'], {'char_a_1': 2, 'char_b_1': 1});
    final row = unmatchedCsv(value.unmatchedSpeakers);
    expect(row, contains('char_a_1x2'));
    // 报告直接 jsonEncode，Set 等内部结构必须在输出层转换。
    expect(
      jsonEncode(value.unmatchedSpeakers),
      contains('activities/demo/one'),
    );
  });

  test('npc_extra：群体称呼模式拒绝建卡，伪装归并不受影响', () {
    final value = catalog();
    const patterns = {r'(干员|成员|战士)$', '^萨卡兹'};
    expect(
      () => value.loadNpcExtras({'罗德岛干员': {}}, groupPatterns: patterns),
      throwsFormatException,
    );
    expect(
      () => value.loadNpcExtras({
        '萨卡兹战士': {'avg': 'avg_npc_001_1'},
      }, groupPatterns: patterns),
      throwsFormatException,
    );
    // 伪装归并非建卡，允许群体化称呼归入真身。
    value.loadNpcExtras({
      '“医疗干员”': {'mergeInto': 'op:char_001_base'},
    }, groupPatterns: patterns);
    expect(value.people['op:char_001_base']!.aliases, contains('“医疗干员”'));
  });

  test('avg 资源使用统计覆盖全部舞台登场与说话人共现', () {
    final value = catalog()..loadNpcs(npcTable([npcRow('已知人物')]));
    addStories(value, ['activities/demo/one', 'activities/demo/two']);
    value.scanStory(
      'activities/demo/one',
      utf8.encode(
        '[Character(name="avg_npc_111#1",name2="char_001_base")]\n'
        '[name=甲]第一句\n[name=边缘人物]第二句',
      ),
    );
    value.scanStory(
      'activities/demo/two',
      utf8.encode(
        '[Character(name="avg_npc_111#1")]\n[name=边缘人物]第三句\n'
        '[Character(name="char_empty")]\n[name=乙]清台后说话',
      ),
    );
    final key = value.avgKeyUsage['avg_npc_111#1']!;
    expect((key['stories'] as Set).length, 2);
    expect(key['speakers'], {'甲': 1, '边缘人物': 2});
    // 干员形态 key 同样入表；char_empty 清台占位不构成资源。
    expect(value.avgKeyUsage.containsKey('char_001_base'), isTrue);
    expect(value.avgKeyUsage.containsKey('char_empty'), isFalse);
  });

  test('人物与 avg 资源对照表可直接用于人工查询', () {
    final value = catalog()
      ..loadNpcs(
        npcTable([
          npcRow(
            '已知人物',
            image:
                '<img src="https://media.prts.wiki/thumb/1/11/'
                'Avg_avg_npc_099_1.png/240px-Avg_avg_npc_099_1.png">',
          ),
        ]),
      )
      ..loadAliases({'真实姓名': 'op:char_001_base'})
      ..loadNpcExtras({
        '边缘人物': {'avg': 'avg_npc_777_1'},
      });
    addStories(value, ['activities/demo/one']);
    value.scanStory(
      'activities/demo/one',
      utf8.encode('[Character(name="avg_npc_777_1")]\n[name=边缘人物]你好'),
    );
    final people = peopleLookupCsv(value);
    // 人工对照表用名字可查到 mergeInto 需要的完整 ID，Excel 友好带 BOM。
    expect(people, startsWith('\uFEFF'));
    expect(people, contains('"甲","op:char_001_base","operator"'));
    expect(
      people,
      contains('"已知人物","npc:%E5%B7%B2%E7%9F%A5%E4%BA%BA%E7%89%A9","npc"'),
    );
    expect(
      people,
      contains('"边缘人物","npc:%E8%BE%B9%E7%BC%98%E4%BA%BA%E7%89%A9","npc"'),
    );
    // avg 对照表给出绑定状态：777 已绑定边缘人物，099 绑定一览页人物，复用度可见。
    final avg = avgKeysCsv(value);
    expect(avg, startsWith('\uFEFF'));
    expect(avg, contains('avg_npc_777_1'));
    expect(avg, contains('边缘人物'));
    expect(avg, contains('avg_npc_099_1'));
    expect(avg, contains('已知人物'));
  });

  test('拒绝缺失、重叠、成链和成环的人工映射', () {
    for (final merges in [
      [
        {'base': 'char_001_base', 'alt': 'char_missing'},
      ],
      [
        {'base': 'char_001_base', 'alt': 'char_006_patch'},
      ],
      [
        {'base': 'char_001_base', 'alt': 'char_002_alt'},
        {'base': 'char_002_alt', 'alt': 'char_003_other'},
      ],
      [
        {'base': 'char_001_base', 'alt': 'char_002_alt'},
        {'base': 'char_002_alt', 'alt': 'char_001_base'},
      ],
    ]) {
      expect(() => catalog(merges: merges), throwsFormatException);
    }
  });

  test('别名不得指向缺失人物、多个身份或排除称呼', () {
    final value = catalog()..blocklist.add('？？？');
    value.loadAliases({'真实姓名': 'op:char_001_base'});
    expect(
      () => value.loadAliases({'真实姓名': 'op:char_003_other'}),
      throwsFormatException,
    );
    expect(
      () => value.loadAliases({'未知': 'op:char_missing'}),
      throwsFormatException,
    );
    expect(
      () => value.loadAliases({'？？？': 'op:char_001_base'}),
      throwsFormatException,
    );
  });

  test('档案保留适用形态，不生成剧透标记', () {
    final sections = catalog().people['op:char_001_base']!.profile;
    expect(
      sections.every((section) => !section.containsKey('spoiler')),
      isTrue,
    );
    expect(sections.last['formIds'], ['char_006_patch']);
  });

  test('NPC 只解析顶层四列表，排除占位称呼与干员重复项', () {
    final value = catalog()..blocklist.add('商队头领');
    final image =
        '<table>${npcRow('嵌套角色')}</table>'
        '<img src=https://media.prts.wiki/thumb/a/ab/Avg_demo.png/120px-Avg_demo.png>'
        '<img src=https://example.com/Avg_wrong.png>';
    value.loadNpcs(
      npcTable([
        npcRow('医生（代号）*', image: image),
        npcRow('？？？'),
        npcRow('甲的父亲'),
        npcRow('商队头领'),
        npcRow('甲'),
      ]),
    );
    final npc = value.people.values.singleWhere((p) => p.kind == 'npc');
    expect(npc.name, '医生(代号)*');
    expect(npc.profile.single.containsKey('spoiler'), isFalse);
    expect(npc.artCandidates.single.containsKey('spoiler'), isFalse);
    expect(
      npc.artCandidates.single['url'],
      mediaUri('Avg_demo.png').toString(),
    );
    expect(npc.artCandidates.single['verified'], isFalse);
    expect(detailFilename(npc.id), isNot(contains('*')));
    expect(value.excludedNpcs.length, 3);
    expect(value.npcOperatorOverlaps, ['甲']);
  });

  test('NPC 页面结构变化必须显式失败', () {
    expect(() => catalog().loadNpcs('<p>维护中</p>'), throwsFormatException);
  });

  test('目录保持原顺序，不按 storyCanShow 过滤，并去重', () {
    final value = catalog();
    addStories(value, ['activities/z', 'activities/a', 'activities/z']);
    expect(value.stories.keys, ['activities/z', 'activities/a']);
    expect(value.duplicateStoryEntries, 1);
    for (final path in ['../private', '/absolute', 'a//b', 'a.txt']) {
      expect(() => addStories(catalog(), [path]), throwsFormatException);
    }
  });

  test('节选使用播放器 commandIndex，保留原字节 hash 与真实行号', () {
    final source = [
      '// 注释',
      '',
      '[Background(image=bg)]',
      '[name=甲]这是最长的一句台词，用来验证首句不会占用中间节选名额。${String.fromCharCode(92)}',
      '续行内容',
      '[name=真实姓名]中间句',
      '[name=甲]末句',
      '[name=？？？]未知身份',
      '[name=陌生人]未匹配',
      '[name=Alpha]英文不推断身份',
      '[name=]旁白',
    ].join(String.fromCharCodes([13, 10]));
    final bytes = utf8.encode(source);
    final value = catalog()..blocklist.add('？？？');
    value.loadAliases({'真实姓名': 'op:char_001_base'});
    addStories(value, ['activities/demo']);
    value.scanStory('activities/demo', bytes);
    final script = StoryScript.parse(source);
    final appearance = value.people['op:char_001_base']!.appearances.single;
    final snippets = appearance['snippets'] as List;
    expect(appearance['lineCount'], 3);
    expect(snippets.length, 3);
    expect(snippets.first['line'], 4);
    expect(snippets.first['text'], contains('续行内容'));
    for (final snippet in snippets) {
      final command = script.commands[snippet['commandIndex'] as int];
      expect(command.text, snippet['text']);
      expect(command.line, snippet['line']);
    }
    expect(
      value.stories['activities/demo']!['scriptHash'],
      sha256.convert(bytes).toString(),
    );
    expect(value.namedLines, 6);
    expect(value.matchedLines, 3);
    expect(value.blockedLines, 1);
    expect(value.unmatched.keys, ['陌生人', 'Alpha']);
    expect(value.statistics()['namedLineCoverage'], 0.5);
    expect(value.statistics()['top200NamedLineCoverage'], 0.5);
    expect(
      () => value.scanStory('activities/demo', bytes),
      throwsFormatException,
    );
  });

  test('一两句的出场不生成重复节选，出场按目录排序', () {
    final value = catalog();
    addStories(value, ['first', 'second']);
    value.scanStory('second', utf8.encode('[name=甲]后篇'));
    value.scanStory(
      'first',
      utf8.encode('''[name=甲]首句
[name=甲]末句'''),
    );
    value.sortAppearances();
    final appearances = value.people['op:char_001_base']!.appearances;
    expect(appearances.map((a) => a['story']), ['first', 'second']);
    expect((appearances.first['snippets'] as List).length, 2);
    expect((appearances.last['snippets'] as List).length, 1);
  });

  test('中间节选长度相同取靠后一句，再按剧情顺序展示', () {
    final value = catalog();
    addStories(value, ['demo']);
    value.scanStory(
      'demo',
      utf8.encode('''[name=甲]首句
[name=甲]中间甲
[name=甲]中间乙
[name=甲]末句'''),
    );
    final snippets =
        value.people['op:char_001_base']!.appearances.single['snippets']
            as List;
    expect(snippets.map((s) => s['text']), ['首句', '中间乙', '末句']);
  });

  test('有档案但零出场的人物保留，导航索引不含档案正文', () {
    final value = catalog();
    final entry = value.includedPeople.single;
    expect(entry['id'], 'op:char_001_base');
    expect(jsonEncode(entry), isNot(contains('深层经历')));
    expect(jsonEncode(entry), isNot(contains('基础资料')));
    expect(value.statistics()['namedLineCoverage'], isNull);
    expect(value.statistics()['artVerification'], 'not_run');
  });
}

void _buildTests() {
  late Directory temporary;
  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('character-index-test-');
  });
  tearDown(() async {
    await temporary.delete(recursive: true);
  });

  test('CLI 校验冲突选项、数量范围和缺失值', () {
    for (final args in [
      ['--offline', '--refresh'],
      ['--limit', '0'],
      ['--limit', 'x'],
      ['--concurrency', '17'],
      ['--out'],
      ['--unknown'],
    ]) {
      expect(() => BuildOptions(args), throwsFormatException);
    }
    expect(BuildOptions([]).out, 'build/characters');
    expect(BuildOptions(['--limit', '8']).out, 'build/characters-sample');
    expect(BuildOptions(['--cache', 'tmp']).storiesCache, 'tmp/stories');
  });

  test('离线缓存不访问网络，缓存缺失时明确失败', () async {
    final client = MockClient((_) => throw StateError('不应访问网络'));
    addTearDown(client.close);
    final loader = SourceLoader(BuildOptions(['--offline']), client);
    final file = File('${temporary.path}/script.txt');
    final bytes = utf8.encode('[name=甲]台词');
    await file.writeAsBytes(bytes);
    expect(await loader.load(file, []), bytes);
    await file.delete();
    await expectLater(
      loader.load(file, []),
      throwsA(isA<FileSystemException>()),
    );
  });

  test('读取缓存也校验 HTML 错误页、空文件和损坏 JSON', () async {
    final client = MockClient((_) => throw StateError('不应访问网络'));
    addTearDown(client.close);
    final loader = SourceLoader(BuildOptions(['--offline']), client);
    for (final (name, content) in [
      ('script.txt', '<html>错误页</html>'),
      ('empty.txt', ''),
      ('data.json', '{broken'),
    ]) {
      final file = File('${temporary.path}/$name');
      await file.writeAsString(content);
      await expectLater(loader.load(file, []), throwsFormatException);
    }
  });

  test('404 回退到下一源，缓存保存响应原字节', () async {
    final requested = <String>[];
    final bytes = utf8.encode('[name=甲]中文');
    final client = MockClient((request) async {
      requested.add(request.url.host);
      return request.url.host == 'first.example'
          ? http.Response('missing', 404)
          : http.Response.bytes(bytes, 200);
    });
    addTearDown(client.close);
    final loader = SourceLoader(BuildOptions([]), client);
    final file = File('${temporary.path}/nested/script.txt');
    expect(
      await loader.load(file, [
        Uri.parse('https://first.example/script'),
        Uri.parse('https://second.example/script'),
      ]),
      bytes,
    );
    expect(requested, ['first.example', 'second.example']);
    expect(await file.readAsBytes(), bytes);
    expect(await File('${file.path}.tmp').exists(), isFalse);
  });

  test('刷新失败保留已有缓存', () async {
    final client = MockClient((_) async => http.Response('missing', 404));
    addTearDown(client.close);
    final loader = SourceLoader(BuildOptions(['--refresh']), client);
    final file = File('${temporary.path}/script.txt');
    await file.writeAsString('原始缓存');
    await expectLater(
      loader.load(file, [Uri.parse('https://missing.example/')]),
      throwsStateError,
    );
    expect(await file.readAsString(), '原始缓存');
  });

  test('产物替换删除旧详情，写入失败保留上次成功产物', () async {
    final output = Directory('${temporary.path}/nested/output');
    Future<void> put(Directory directory, String name, String value) async {
      await File('${directory.path}/$name').writeAsString(value);
    }

    await writeOutput(output, (stage) => put(stage, 'old.json', 'old'));
    await expectLater(
      writeOutput(output, (stage) async {
        await put(stage, 'partial.json', 'partial');
        throw StateError('模拟生成失败');
      }),
      throwsStateError,
    );
    expect(await File('${output.path}/old.json').readAsString(), 'old');
    expect(await File('${output.path}/partial.json').exists(), isFalse);
    await writeOutput(output, (stage) => put(stage, 'new.json', 'new'));
    expect(await File('${output.path}/old.json').exists(), isFalse);
    expect(await File('${output.path}/new.json').readAsString(), 'new');
    expect((await output.parent.list().toList()).length, 1);
  });

  test('相对路径产物目录支持重复构建', () async {
    final root = await Directory('build')
        .createTemp('character-index-relative-');
    addTearDown(() => root.delete(recursive: true));
    final output = Directory('${root.path}/output');
    Future<void> write(Directory stage) async {
      await File('${stage.path}/index.json').writeAsString('{}');
    }

    await writeOutput(output, write);
    await writeOutput(output, write);
    expect(await File('${output.path}/index.json').exists(), isTrue);
  });

  test('被监听的产物目录支持重复构建', () async {
    final output = Directory('${temporary.path}/watched');
    Future<void> write(Directory stage) async {
      await File('${stage.path}/index.json').writeAsString('{}');
    }

    await writeOutput(output, write);
    final watcher = output.watch().listen((_) {});
    try {
      await writeOutput(output, write);
      expect(await File('${output.path}/index.json').exists(), isTrue);
    } finally {
      await watcher.cancel();
    }
  });

  test('文件替换中途失败会恢复备份并移除新文件', () async {
    final output = Directory('${temporary.path}/rollback');
    await writeOutput(output, (stage) async {
      await File('${stage.path}/a.json').writeAsString('old');
      await Directory('${stage.path}/blocked').create();
    });
    await expectLater(
      writeOutput(output, (stage) async {
        await File('${stage.path}/a.json').writeAsString('new');
        await File('${stage.path}/added.json').writeAsString('added');
        await File('${stage.path}/blocked').writeAsString('文件不能替换目录');
      }),
      throwsA(isA<FileSystemException>()),
    );
    expect(await File('${output.path}/a.json').readAsString(), 'old');
    expect(await File('${output.path}/added.json').exists(), isFalse);
    expect((await output.parent.list().toList()).length, 1);
  });

  test('非空且无构建标记的目录不能覆盖', () async {
    await File('${temporary.path}/important.txt').writeAsString('保留');
    await expectLater(
      writeOutput(temporary, (_) async {}),
      throwsA(isA<FileSystemException>()),
    );
    expect(await File('${temporary.path}/important.txt').readAsString(), '保留');
  });

  test('详情文件名拒绝路径穿越，CSV 防止公式注入', () {
    expect(() => detailFilename('npc:../../secret'), throwsFormatException);
    expect(detailFilename('op:char_001_test'), 'op_char_001_test.json');
    expect(csvCell('=2+2'), startsWith(String.fromCharCodes([34, 39])));
    expect(csvCell('@name'), startsWith(String.fromCharCodes([34, 39])));
    final quote = String.fromCharCode(34);
    expect(csvCell('a${quote}b'), '${quote}a$quote${quote}b$quote');
  });
}

void _assetTests() {
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('character-assets-');
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });

  test('图片只接受正确域名和图片响应，离线校验复用成功缓存', () async {
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      expect(request.method, 'HEAD');
      return http.Response(
        '',
        200,
        headers: {
          'content-type': request.url.path.endsWith('valid.png')
              ? 'image/png'
              : 'text/html',
        },
      );
    });
    final cache = File('${root.path}/images.json');
    final verifier = ArtworkVerifier(client, cache);
    expect(await verifier.verify('https://media.prts.wiki/valid.png'), isTrue);
    expect(await verifier.verify('https://media.prts.wiki/error.png'), isFalse);
    expect(await verifier.verify('https://example.com/valid.png'), isFalse);
    await verifier.save();
    final offline = ArtworkVerifier(client, cache, offline: true);
    await offline.load();
    expect(await offline.verify('https://media.prts.wiki/valid.png'), isTrue);
    expect(
      await offline.verify('https://media.prts.wiki/missing.png'),
      isFalse,
    );
    expect(calls, 2);
    client.close();
  });

  test('临时服务失败可以重试，404 会缓存', () async {
    var calls = 0;
    final verifier = ArtworkVerifier(
      MockClient((request) async {
        calls++;
        return http.Response(
          '',
          request.url.path.endsWith('gone.png') ? 404 : 503,
        );
      }),
      File('${root.path}/images.json'),
    );
    await verifier.verify('https://media.prts.wiki/gone.png');
    await verifier.verify('https://media.prts.wiki/gone.png');
    await verifier.verify('https://media.prts.wiki/busy.png');
    await verifier.verify('https://media.prts.wiki/busy.png');
    expect(calls, 3);
  });

  test('刷新图片时重新检查之前缓存的失败结果', () async {
    const url = 'https://media.prts.wiki/portrait.png';
    final cache = File('${root.path}/images.json');
    await cache.writeAsString(jsonEncode({url: false}));
    final person = ArchivePerson(
      id: 'op:char_test',
      kind: 'operator',
      name: '测试',
    );
    person.artCandidates.add({'kind': 'elite0', 'url': url, 'verified': false});
    final catalog = CharacterCatalog()..people[person.id] = person;
    final client = MockClient(
      (request) async =>
          http.Response('', 200, headers: {'content-type': 'image/png'}),
    );
    final verifier = ArtworkVerifier(client, cache, refresh: true);
    final result = await verifier.enrich(catalog);
    expect(result['operatorPortraitCoverage'], 1);
    expect(person.portrait?['verified'], isTrue);
    client.close();
  });

  Future<void> fixture({
    bool ready = true,
    String time = 'first',
    String filename = 'op_char_test.json',
  }) async {
    await Directory('${root.path}/source/details').create(recursive: true);
    await File('${root.path}/source/index.json').writeAsString(
      jsonEncode({
        'schema': 1,
        'stage': 'p0',
        'generatedAt': time,
        'coverage': {'complete': true},
        'people': [
          {'id': 'op:char_test', 'detailFile': filename},
        ],
      }),
    );
    await File('${root.path}/source/report.json').writeAsString(
      jsonEncode({
        'releaseReady': ready,
        'generatedAt': time,
        'statistics': {
          'namedLineCoverage': 0.8,
          'top200NamedLineCoverage': 0.95,
        },
      }),
    );
    await File('${root.path}/source/details/op_char_test.json').writeAsString(
      jsonEncode({'id': 'op:char_test', 'profile': [], 'appearances': []}),
    );
  }

  test('未通过数据验收不能生成客户端资源', () async {
    await fixture(ready: false);
    await expectLater(
      bundleArchive(
        Directory('${root.path}/source'),
        Directory('${root.path}/out'),
      ),
      throwsStateError,
    );
    expect(await Directory('${root.path}/out').exists(), isFalse);
  });

  test('产物包含校验和，版本不随生成时间变化', () async {
    await fixture();
    final source = Directory('${root.path}/source');
    final out = Directory('${root.path}/out');
    final first = await bundleArchive(source, out);
    await fixture(time: 'second');
    expect(await bundleArchive(source, out), first);
    final manifest = jsonDecode(
      await File('${out.path}/manifest.json').readAsString(),
    ) as Map;
    expect(manifest['version'], first);
    expect((manifest['indexSha256'] as String).length, 64);
    expect((manifest['details'] as Map).keys, ['op_char_test.json']);
    expect(await File('${out.path}/report.json').exists(), isFalse);
  });

  test('拒绝被替换的详情文件路径', () async {
    await fixture(filename: '../outside.json');
    await expectLater(
      bundleArchive(
        Directory('${root.path}/source'),
        Directory('${root.path}/out'),
      ),
      throwsFormatException,
    );
  });

  test('合并构建支持加载模组、语音、时装并构建肉鸽与扩展倒排索引', () async {
    final value = catalog();
    final modulesCount = value.loadModules({
      'equipDict': {
        'uniequip_001_base': {
          'uniEquipId': 'uniequip_001_base',
          'uniEquipName': '甲证章',
          'uniEquipDesc': '基础证章描述',
          'type': 'INITIAL',
          'typeName1': 'ORIGINAL',
          'charId': 'char_001_base',
          'tmplId': null,
          'missionList': [],
        },
        'uniequip_002_base': {
          'uniEquipId': 'uniequip_002_base',
          'uniEquipName': '专属模组X',
          'uniEquipDesc': '<@lv.item>专属故事</>正文',
          'type': 'ADVANCED',
          'typeName1': 'CCR',
          'typeName2': 'X',
          'charId': 'char_001_base',
          'tmplId': null,
          'unlockEvolvePhase': 'PHASE_2',
          'unlockLevel': 50,
          'missionList': ['m1'],
        },
        'uniequip_002_patch': {
          'uniEquipId': 'uniequip_002_patch',
          'uniEquipName': '升变模组',
          'uniEquipDesc': '近卫升变专属模组故事',
          'type': 'ADVANCED',
          'typeName1': 'AFT',
          'typeName2': 'Y',
          'charId': 'char_001_base',
          'tmplId': 'char_006_patch',
          'missionList': [],
        },
      },
      'missionList': {
        'm1': {'desc': '完成 3 次作战'},
      },
    });
    expect(modulesCount, 3);
    final op = value.people['op:char_001_base']!;
    // 专属模组排在默认证章前
    expect(op.modules.first['id'], 'uniequip_002_base');
    expect(op.modules.first['desc'], '专属故事正文');
    expect(op.modules.first['missions'], ['完成 3 次作战']);
    expect(op.modules[1]['id'], 'uniequip_001_base');
    expect(op.modules[2]['formId'], 'char_006_patch');

    final voicesCount = value.loadVoices({
      'voiceLangTypeDict': {
        'CN_MANDARIN': {'name': '中文-普通话', 'groupType': 'CN_MANDARIN'},
        'JP': {'name': '日文', 'groupType': 'JP'},
      },
      'voiceLangDict': {
        'char_001_base': {
          'dict': {
            'JP': {
              'wordkey': 'char_001_base',
              'voiceLangType': 'JP',
              'cvName': ['声优J'],
            },
            'CN_MANDARIN': {
              'wordkey': 'char_001_base',
              'voiceLangType': 'CN_MANDARIN',
              'cvName': ['声优C'],
            },
          },
        },
      },
      'charWords': {
        'w1': {
          'wordKey': 'char_001_base',
          'voiceId': 'CN_001',
          'voiceTitle': '任命助理',
          'voiceText': '博士，你好。',
          'placeType': 'HOME_PLACE',
          'voiceIndex': 1,
        },
        'w2': {
          'wordKey': 'char_001_base',
          'voiceId': 'CN_012',
          'voiceTitle': '部署1',
          'voiceText': '准备出击！',
          'placeType': 'BATTLE_FACE',
          'voiceIndex': 12,
        },
      },
    });
    expect(voicesCount, 2);
    expect(op.voiceLangs['char_001_base']!.first['lang'], 'CN_MANDARIN');
    expect(op.voices.map((v) => v['category']), ['daily', 'battle']);

    final skinsCount = value.loadSkins({
      'charSkins': {
        'char_001_base#1': {
          'skinId': 'char_001_base#1',
          'charId': 'char_001_base',
          'displaySkin': {'skinName': null},
        },
        'char_001_base@winter#1': {
          'skinId': 'char_001_base@winter#1',
          'charId': 'char_001_base',
          'portraitId': 'char_001_base_winter#1',
          'displaySkin': {
            'skinName': '冬日大衣',
            'skinGroupName': '忒斯特收藏',
            'dialog': '温暖的大衣。',
            'description': '雪落无声。',
            'usage': '日常私服',
            'drawerList': ['画师A'],
            'obtainApproach': '活动获得',
            'sortId': 1,
          },
        },
      },
    });
    expect(skinsCount, 1);
    final skinArt = op.artCandidates.singleWhere((a) => a['kind'] == 'skin');
    expect(skinArt['title'], '冬日大衣');
    expect(
      skinArt['url'],
      'https://torappu.prts.wiki/assets/char_arts/char_001_base_winter%231.png',
    );

    final extra = await buildLoreExtra(
      catalog: value,
      roguelikeTable: {
        'topics': {
          'rogue_1': {
            'id': 'rogue_1',
            'name': '傀影与猩红孤钻',
            'lineText': '迷失在雾气森林。',
          },
        },
        'details': {
          'rogue_1': {
            'items': {
              'relic_1': {
                'id': 'relic_1',
                'name': '热水壶',
                'description': '罗德岛办公室同款热水壶。',
                'usage': '目标生命+2',
                'iconId': 'rogue_1_relic_r01',
                'rarity': 'NORMAL',
              },
            },
            'archiveComp': {
              'relic': {
                'relic': {
                  'relic_1': {
                    'relicId': 'relic_1',
                    'relicSortId': 1,
                    'orderId': '001',
                  },
                },
              },
              'chat': {
                'chat': {
                  'chat_1': {
                    'chatItemList': [
                      {
                        'floor': 1,
                        'chatDesc': '初次碰面',
                        'chatStoryId': 'Obt/Rogue/chat_1_1',
                      },
                    ],
                  },
                },
              },
              'endbook': {'endbook': <String, dynamic>{}},
            },
            'monthSquad': {
              'sq_1': {
                'id': 'sq_1',
                'teamName': '测试小队',
                'teamYear': '2022',
                'teamMonth': '01',
                'teamDes': '小队简介',
                'chatId': 'chat_1',
                'teamChars': [
                  {'teamCharId': 'char_001_base', 'teamTmplId': null},
                ],
              },
            },
            'endings': {
              'end_1': {
                'id': 'end_1',
                'name': '舞会终场',
                'desc': '戏剧落幕。',
                'priority': 0,
              },
            },
          },
        },
      },
      loadStoryOptional: (path) async {
        if (path == 'obt/rogue/chat_1_1') {
          return utf8.encode('[Dialog(head="char_001_base", delay=0)]夜色很深。');
        }
        return null;
      },
    );
    expect(extra.statistics['roguelikeRelics'], 1);
    expect(extra.statistics['roguelikeSquads'], 1);
    expect(extra.statistics['roguelikeEndings'], 1);
    final decodedIndex = LoreExtraSearchIndex.decodeCompressed(
      extra.searchIndexBytes,
    );
    expect(decodedIndex.docs.length, greaterThanOrEqualTo(7));

    // bundleArchive 自动同步打包 lore_extra/
    await fixture();
    await writeLoreExtraFiles(
      Directory('${root.path}/source/lore_extra'),
      extra,
      generatedAt: 'first',
    );
    final outDir = Directory('${root.path}/bundle/characters');
    final loreOutDir = Directory('${root.path}/bundle/lore_extra');
    final bundledVersion = await bundleArchive(
      Directory('${root.path}/source'),
      outDir,
    );
    expect(await File('${loreOutDir.path}/manifest.json').exists(), isTrue);
    final bundledLoreManifest =
        jsonDecode(await File('${loreOutDir.path}/manifest.json').readAsString())
            as Map<String, dynamic>;
    expect(bundledLoreManifest['characterArchiveVersion'], bundledVersion);
    expect(
      await File('${loreOutDir.path}/search_index.bin.gz').exists(),
      isTrue,
    );
    expect(
      await File('${loreOutDir.path}/roguelike/rogue_1.json.gz').exists(),
      isTrue,
    );

    // 扩展档案与人物档案批次不一致时拒绝打包。
    await writeLoreExtraFiles(
      Directory('${root.path}/source/lore_extra'),
      extra,
      generatedAt: 'mismatched',
    );
    await expectLater(
      bundleArchive(Directory('${root.path}/source'), outDir),
      throwsStateError,
    );
  });

  test('联动语音保留上游 voicePath 目录，且小队多成员与异格名均纳入扩展索引', () async {
    final value = catalog(
      merges: [
        {'base': 'char_001_base', 'alt': 'char_002_alt'},
      ],
    );
    value.loadVoices({
      'voiceLangTypeDict': {
        'LINKAGE': {'name': '联动', 'groupType': 'LINKAGE'},
        'JP': {'name': '日文', 'groupType': 'JP'},
      },
      'voiceLangDict': {
        'char_001_base': {
          'dict': {
            'LINKAGE': {
              'wordkey': 'char_001_base',
              'voiceLangType': 'LINKAGE',
              'voicePath': 'Audio/Sound_Beta_2/Voice/',
              'cvName': ['CV-A'],
            },
          },
        },
        'char_002_alt': {
          'dict': {
            'LINKAGE': {
              'wordkey': 'char_002_alt',
              'voiceLangType': 'LINKAGE',
              'voicePath': 'Audio/Sound_Beta_2/Voice_CN/',
              'cvName': ['CV-B'],
            },
          },
        },
        'char_003_other': {
          'dict': {
            'JP': {
              'wordkey': 'char_003_other',
              'voiceLangType': 'JP',
              'voicePath': null,
              'cvName': ['CV-C'],
            },
          },
        },
      },
      'charWords': {
        'w1': {
          'wordKey': 'char_001_base',
          'voiceId': 'CN_001',
          'voiceTitle': '报到',
          'voiceText': '标准形态语音',
          'placeType': 'HOME_PLACE',
          'voiceIndex': 1,
        },
        'w2': {
          'wordKey': 'char_002_alt',
          'voiceId': 'CN_001',
          'voiceTitle': '报到',
          'voiceText': '异格形态专属台词',
          'placeType': 'HOME_PLACE',
          'voiceIndex': 1,
        },
      },
    });

    final op = value.people['op:char_001_base']!;
    final baseLang = CharacterVoiceLang.fromJson(
      op.voiceLangs['char_001_base']!.single,
    );
    expect(baseLang.audioDir, 'voice');
    expect(
      baseLang.audioCandidates('CN_001').first.toString(),
      'https://torappu.prts.wiki/assets/audio/voice/char_001_base/cn_001.mp3',
    );
    final altLang = CharacterVoiceLang.fromJson(
      op.voiceLangs['char_002_alt']!.single,
    );
    expect(altLang.audioDir, 'voice_cn');
    expect(
      altLang.audioCandidates('CN_001').first.toString(),
      'https://torappu.prts.wiki/assets/audio/voice_cn/char_002_alt/cn_001.mp3',
    );
    // 无 voicePath 时不写 audioDir，客户端按旧语种回退。
    final otherRaw = value.people['op:char_003_other']!
        .voiceLangs['char_003_other']!
        .single;
    expect(otherRaw.containsKey('audioDir'), isFalse);
    final legacyCustom = CharacterVoiceLang.fromJson(const {
      'lang': 'CN_TOPOLECT',
      'label': '方言',
      'group': 'CUSTOM',
      'wordKey': 'char_003_other',
      'cv': ['CV-C'],
    });
    expect(
      legacyCustom.audioCandidates('CN_001').first.toString(),
      contains('/voice_custom/'),
    );

    final extra = await buildLoreExtra(
      catalog: value,
      roguelikeTable: {
        'topics': {
          'rogue_1': {'id': 'rogue_1', 'name': '测试主题'},
        },
        'details': {
          'rogue_1': {
            'items': <String, dynamic>{},
            'archiveComp': {
              'relic': {'relic': <String, dynamic>{}},
              'chat': {
                'chat': {
                  'chat_1': {
                    'chatItemList': [
                      {
                        'floor': 1,
                        'chatDesc': '起点',
                        'chatStoryId': 'obt/rogue/missing_script',
                      },
                    ],
                  },
                },
              },
              'endbook': {'endbook': <String, dynamic>{}},
            },
            'monthSquad': {
              'sq_1': {
                'id': 'sq_1',
                'teamName': '双人小队',
                'teamYear': '2024',
                'teamMonth': '01',
                'teamDes': '两人同行。',
                'chatId': 'chat_1',
                'teamChars': [
                  {'teamCharId': 'char_001_base', 'teamTmplId': null},
                  {'teamCharId': 'char_003_other', 'teamTmplId': null},
                ],
              },
            },
            'endings': <String, dynamic>{},
          },
        },
      },
      loadStoryOptional: (_) async => null,
    );
    expect(extra.statistics['roguelikeMissingScriptCount'], 1);
    expect(
      extra.statistics['roguelikeMissingScripts'],
      ['obt/rogue/missing_script'],
    );

    final engine = LoreExtraSearchEngine(
      LoreExtraSearchIndex.decodeCompressed(extra.searchIndexBytes),
    );
    // 异格名称可检索到异格语音。
    final altVoice = engine.search(
      const LoreExtraSearchQuery(
        rawQuery: '异格甲',
        sourceTypes: {LoreExtraSourceType.voice},
      ),
    );
    expect(altVoice.hits.single.doc.formId, 'char_002_alt');
    expect(altVoice.hits.single.doc.formName, '异格甲');

    // 小队第二位成员也能按 personId 命中该小队，且保留完整成员名。
    final secondMember = engine.search(
      const LoreExtraSearchQuery(
        personId: 'op:char_003_other',
        sourceTypes: {LoreExtraSourceType.roguelike},
      ),
    );
    expect(secondMember.hits.single.doc.entryId, 'sq_1');
    expect(secondMember.hits.single.doc.personName, '甲 / 乙');
    expect(secondMember.hits.single.doc.personIds, [
      'op:char_001_base',
      'op:char_003_other',
    ]);
  });

  test('随包人物、扩展、剧情全文与编辑器素材索引版本对齐，且联动语音具备有效音频目录', () async {
    final charManifest =
        jsonDecode(await File('assets/characters/manifest.json').readAsString())
            as Map<String, dynamic>;
    final loreManifest =
        jsonDecode(await File('assets/lore_extra/manifest.json').readAsString())
            as Map<String, dynamic>;
    final storyManifest =
        jsonDecode(
              await File('assets/story_index/manifest.json').readAsString(),
            )
            as Map<String, dynamic>;
    final editorMaterialIndex =
        jsonDecode(
              await File('assets/editor/material_index.json').readAsString(),
            )
            as Map<String, dynamic>;
    final charVersion = charManifest['version'] as String;
    expect(charVersion, isNotEmpty);
    expect(loreManifest['characterArchiveVersion'], charVersion);
    expect(storyManifest['characterArchiveVersion'], charVersion);
    expect(editorMaterialIndex['characterArchiveVersion'], charVersion);

    final tachakDetail =
        jsonDecode(
              await File(
                'assets/characters/details/op_char_459_tachak.json',
              ).readAsString(),
            )
            as Map<String, dynamic>;
    final tachakLang = CharacterVoiceLang.fromJson(
      ((tachakDetail['voiceLangs'] as Map)['char_459_tachak'] as List).single
          as Map<String, dynamic>,
    );
    expect(tachakLang.audioDir, 'voice');
    expect(
      tachakLang.audioCandidates('CN_001').first.toString(),
      'https://torappu.prts.wiki/assets/audio/voice/char_459_tachak/cn_001.mp3',
    );

    final ncdeerDetail =
        jsonDecode(
              await File(
                'assets/characters/details/op_char_4019_ncdeer.json',
              ).readAsString(),
            )
            as Map<String, dynamic>;
    final ncdeerLang = CharacterVoiceLang.fromJson(
      ((ncdeerDetail['voiceLangs'] as Map)['char_4019_ncdeer'] as List).single
          as Map<String, dynamic>,
    );
    expect(ncdeerLang.audioDir, 'voice_cn');
    expect(
      ncdeerLang.audioCandidates('CN_001').first.toString(),
      'https://torappu.prts.wiki/assets/audio/voice_cn/char_4019_ncdeer/cn_001.mp3',
    );
  });
}

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

final _people = CharacterIndex.fromJson({
  'schema': 1,
  'coverage': <String, dynamic>{'complete': true},
  'version': 'test',
  'people': [
    <String, dynamic>{
      'id': 'op:char_002_amiya',
      'name': '阿米娅',
      'kind': 'operator',
      'faction': '罗德岛',
      'aliases': ['小兔子'],
      'detailFile': 'op_char_002_amiya.json',
      'forms': [
        <String, dynamic>{'id': 'char_1001_amiya2', 'label': '升变·近卫'},
      ],
    },
  ],
  'stories': <String, dynamic>{},
});

Map<String, dynamic> _art(String path) => {
  'size': {'x': 100, 'y': 100},
  'pos': {'x': 0, 'y': 0},
  'array': [
    for (final i in [0, 1])
      <String, dynamic>{
        'image': '$path/$i',
        'alias': i == 0 ? '' : 'shy',
        'body': 0,
        'index': i,
      },
  ],
};

MediaCatalog _catalog({Map<String, dynamic> characters = const {}}) =>
    MediaCatalog(
      characters: characters,
      backgroundPpu: const {'bg_corridor': 1, 'bg_unreviewed_scene': 1},
      variables: const {
        'Bgm_Test': 'sound_beta_2/music/track',
        'se': 'sound_beta_2/sfx/se',
        'name': '凯尔希',
      },
    );

void main() {
  final index = EditorMaterialIndex(
    characters: _people,
    data: const EditorMaterialIndexData(
      backgrounds: {
        'bg_corridor': MaterialMetadata(
          label: '罗德岛走廊',
          category: '室内·建筑',
          aliases: ['通道'],
          stories: ['序章'],
          scriptCount: 20,
        ),
      },
      audio: {
        r'$bgm_test': MaterialMetadata(stories: ['孤星'], scriptCount: 3),
      },
      cgs: {
        'cg_old': MaterialMetadata(stories: ['孤星'], scriptCount: 2),
      },
      characterArt: {
        'avg_002_amiya_1': MaterialMetadata(
          personId: 'op:char_002_amiya',
          stories: ['孤星'],
          scriptCount: 6,
        ),
        'avg_002_amiya_ignored': MaterialMetadata(),
      },
      thresholds: {'commonCharacterTopN': 0, 'commonCharacterMinScripts': 6},
    ),
  );
  test('背景别名、篇章和原键可搜索，未复核名称不猜测且隐藏空分类', () {
    final items = index.buildFlatItems(FieldType.background, _catalog(), {});
    expect(items.first.label, '罗德岛走廊');
    expect(items.first.common, isTrue);
    for (final q in ['通道', '走廊', '序章', 'BG_CORRIDOR']) {
      expect(items.first.matches(q), isTrue);
    }
    expect(items.last.label, 'bg unreviewed scene');
    expect(items.last.category, '其他');
    expect(index.categories(FieldType.background, items), [
      '全部',
      '常用',
      '室内·建筑',
      '其他',
    ]);
    expect(
      index.describe(type: FieldType.cg, key: 'bg_corridor').category,
      '其他',
    );
  });
  test('纯色·光效背景不计入常用，仍保留在对应分类中', () {
    final solidIndex = EditorMaterialIndex(
      characters: _people,
      data: const EditorMaterialIndexData(
        backgrounds: {
          'bg_black': MaterialMetadata(
            category: '纯色·光效',
            scriptCount: 600,
          ),
        },
      ),
    );
    final items = solidIndex.buildFlatItems(
      FieldType.background,
      MediaCatalog(
        variables: const {},
        characters: const {},
        backgroundPpu: const {'bg_black': 1},
      ),
      {},
    );
    expect(items.single.category, '纯色·光效');
    expect(items.single.common, isFalse);
    expect(solidIndex.categories(FieldType.background, items), [
      '全部',
      '纯色·光效',
    ]);
  });
  test('CG 联合去重，音频大小写、路径与篇章可检索，音乐和音效独立', () {
    final cg = index.buildFlatItems(
      FieldType.cg,
      _catalog(),
      {},
      cgs: ['CG_OLD', 'cg_new'],
    );
    expect(cg.map((e) => e.key), ['cg_old', 'cg_new']);
    final music = index.buildFlatItems(FieldType.music, _catalog(), {}).single;
    expect(music.key, r'$Bgm_Test');
    expect(music.matches('孤星'), isTrue);
    expect(music.matches('track'), isTrue);
    expect(
      index.buildFlatItems(FieldType.sound, _catalog(), {}).single.key,
      r'$se',
    );
  });
  test('按人物聚合，保留不同立绘，同图折叠后兼容旧键，差分别名不加入搜索', () {
    final catalog = _catalog(
      characters: {
        'char_002_amiya_1': _art('same'),
        'avg_002_amiya_1': _art('same'),
        'avg_1001_amiya2_1': _art('different'),
        'avg_002_amiya_ignored': _art('ignored'),
      },
    );
    final items = index.buildCharacterGroups(catalog, {});
    expect(items, hasLength(2));
    final item = items.first;
    expect(item.label, '阿米娅');
    expect(item.category, '干员');
    expect(item.common, isTrue);
    for (final q in ['罗德岛', '小兔子', 'char_002_amiya_1', '升变·近卫', '孤星']) {
      expect(item.matches(q), isTrue, reason: q);
    }
    expect(item.matches('shy'), isFalse);
    expect(item.appearances, hasLength(2));
    expect(item.appearances.first.key, 'avg_002_amiya_1');
    expect(item.appearances.first.variants, hasLength(2));
    final second = item.appearances.first.variants.last;
    for (final old in [
      'char_002_amiya_1#2',
      'CHAR_002_AMIYA_1@shy',
      r'char_002_amiya_1#2$1',
    ]) {
      expect(second.containsKey(old), isTrue);
    }
    expect(items.last.category, '其他');
    expect(items.last.common, isFalse);
    final d = index.describe(
      type: FieldType.character,
      key: 'char_002_amiya_1@alt',
    );
    expect(d.label, '阿米娅 · @alt');
    expect(d.rawKey, 'char_002_amiya_1@alt');
    expect(d.aliases, contains('char_002_amiya_1'));
  });
  test('本地素材独立分类，选择本地立绘不经过二级形象', () {
    final asset = EditorAsset.create(
      '自绘.png',
      Uint8List(1),
      width: 1,
      height: 1,
    );
    final item = index.buildCharacterGroups(_catalog(), {
      asset.key: asset,
    }).single;
    expect(item.category, '本地上传');
    expect(item.matches('自绘'), isTrue);
    expect(item.appearances, isEmpty);
    expect(item.localAsset, same(asset));
    expect(
      index
          .describe(
            type: FieldType.background,
            key: asset.key,
            localAsset: asset,
          )
          .label,
      asset.name,
    );
  });

  test('随包真实索引无悬空归属，凯尔希两套原画及各自差分均可用', () {
    Map<String, dynamic> read(String name) =>
        jsonDecode(File('assets/$name.json').readAsStringSync())
            as Map<String, dynamic>;
    final people = CharacterIndex.fromJson(read('characters/index'));
    final data = EditorMaterialIndexData.fromJson(
      read('editor/material_index'),
    );
    final raw = read('editor/media_catalog');
    final catalog = MediaCatalog(
      variables: raw['variables'],
      characters: raw['characters'],
      backgroundPpu: raw['backgroundPpu'],
    );
    final ids = people.people.map((e) => e.id).toSet();
    expect(
      data.characterArt.values
          .map((e) => e.personId)
          .whereType<String>()
          .where((id) => !ids.contains(id)),
      isEmpty,
    );
    final real = EditorMaterialIndex(data: data, characters: people);
    final groups = real.buildCharacterGroups(catalog, {});
    expect((groups.length / 24).ceil(), lessThan(80));
    final bases = <String>{};
    for (final group in groups) {
      expect(group.appearances, isNotEmpty, reason: group.key);
      for (final appearance in group.appearances) {
        bases.add(appearance.key);
        for (final variant in appearance.variants) {
          expect(
            catalog.character(variant.key),
            isNotNull,
            reason: variant.key,
          );
        }
      }
    }
    expect(bases, isNot(contains('char_empty')));
    expect(
      real.describe(type: FieldType.background, key: 'bg_corridor').label,
      '罗德岛走廊',
    );
    expect(
      real.describe(type: FieldType.background, key: 'bg_lungmen_n').label,
      '龙门夜景街角',
    );
    final kalts = groups.singleWhere((item) => item.label == '凯尔希');
    for (final query in ['kalts', '凯尔希', '罗德岛', 'avg_003_kalts_1']) {
      expect(kalts.matches(query), isTrue, reason: query);
    }
    expect(groups.any((item) => item.matches('孤星')), isTrue);
    expect(
      kalts.appearances.singleWhere((a) => a.key == 'avg_003_kalts_1').variants,
      hasLength(15),
    );
    final old = kalts.appearances.singleWhere(
      (a) => a.key == 'char_003_kalts_1',
    );
    expect(old.variants, hasLength(5));
    expect(old.variants[1].containsKey('char_003_kalts_1#2'), isTrue);
    expect(
      real.describe(type: FieldType.character, key: 'char_003_kalts_1#2').label,
      '凯尔希 · 表情 2',
    );
    for (final type in [
      FieldType.background,
      FieldType.cg,
      FieldType.music,
      FieldType.sound,
    ]) {
      final items = real.buildFlatItems(type, catalog, {});
      expect(items.first.scriptCount, greaterThan(0), reason: type.name);
      expect(items.any((e) => e.matches('孤星')), isTrue, reason: type.name);
    }
  });
}

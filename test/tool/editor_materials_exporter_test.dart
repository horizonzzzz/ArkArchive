import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/editor_materials/exporter.dart';

List<List<String>> _parseCsvBytes(List<int> bytes) {
  expect(bytes.take(3).toList(), [0xEF, 0xBB, 0xBF]);
  final body = utf8.decode(bytes.sublist(3));
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var inQuotes = false;
  var i = 0;

  while (i < body.length) {
    final ch = body[i];
    if (inQuotes) {
      if (ch == '"') {
        if (i + 1 < body.length && body[i + 1] == '"') {
          cell.write('"');
          i += 2;
          continue;
        }
        inQuotes = false;
        i++;
        continue;
      }
      cell.write(ch);
      i++;
      continue;
    }

    if (ch == '"') {
      inQuotes = true;
      i++;
      continue;
    }
    if (ch == ',') {
      row.add(cell.toString());
      cell.clear();
      i++;
      continue;
    }
    if (ch == '\r' && i + 1 < body.length && body[i + 1] == '\n') {
      row.add(cell.toString());
      cell.clear();
      rows.add(row);
      row = <String>[];
      i += 2;
      continue;
    }
    if (ch == '\n') {
      row.add(cell.toString());
      cell.clear();
      rows.add(row);
      row = <String>[];
      i++;
      continue;
    }
    cell.write(ch);
    i++;
  }

  if (cell.isNotEmpty || row.isNotEmpty) {
    row.add(cell.toString());
    rows.add(row);
  }
  return rows;
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('editor_materials_exp_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('导出 scene_candidates.csv 按 scriptCount 降序并生成正确预览链接', () async {
    final index = <String, dynamic>{
      'schema': 1,
      'backgrounds': {
        'bg_corridor': {
          'scriptCount': 120,
          'stories': ['序章', '第十四章', '孤星', '多余篇章'],
          'label': '罗德岛走廊',
          'category': '基地·室内',
        },
        'bg_wild_a': {
          'scriptCount': 10,
          'stories': ['切尔诺伯格'],
        },
      },
      'cgs': {
        'Avg_40_01': {
          'scriptCount': 10,
          'stories': ['孤星'],
          'label': '星门',
        },
      },
    };
    final catalog = <String, dynamic>{
      'variables': <String, dynamic>{},
      'characters': <String, dynamic>{},
      'backgroundPpu': {
        'BG_CORRIDOR': 100,
        'bg_unused_lab': 100,
      },
    };

    await exportCandidates(index: index, catalog: catalog, output: tempDir);

    final csvBytes = await File(
      '${tempDir.path}/scene_candidates.csv',
    ).readAsBytes();
    final rows = _parseCsvBytes(csvBytes);
    expect(
      rows.first,
      [
        'key',
        'type',
        'scriptCount',
        'topStories',
        'previewUrl',
        'currentLabel',
        'currentCategory',
      ],
    );
    expect(rows.length, 5);

    // 1. bg_corridor (120)
    expect(rows[1], [
      'bg_corridor',
      'background',
      '120',
      '序章;第十四章;孤星',
      'https://torappu.prts.wiki/assets/avg/background/bg_corridor.png',
      '罗德岛走廊',
      '基地·室内',
    ]);
    // 2. 同 scriptCount=10 时 background 排在 cg 前
    expect(rows[2], [
      'bg_wild_a',
      'background',
      '10',
      '切尔诺伯格',
      'https://torappu.prts.wiki/assets/avg/background/bg_wild_a.png',
      '',
      '',
    ]);
    expect(rows[3], [
      'Avg_40_01',
      'cg',
      '10',
      '孤星',
      'https://torappu.prts.wiki/assets/avg/images/avg_40_01.png',
      '星门',
      '',
    ]);
    // 3. backgroundPpu 中未在 index 出现的背景补充为 scriptCount=0（不重复收录 bg_corridor）
    expect(rows[4], [
      'bg_unused_lab',
      'background',
      '0',
      '',
      'https://torappu.prts.wiki/assets/avg/background/bg_unused_lab.png',
      '',
      '',
    ]);
  });

  test('导出 bgm_stories.csv 正确解析变量、# 编码与外部/相对链接', () async {
    final index = <String, dynamic>{
      'schema': 1,
      'audio': {
        r'$m_sys_title': {
          'scriptCount': 25,
          'stories': ['序章', '第一章'],
        },
        r'$m_retro_theme': {
          'scriptCount': 8,
          'stories': ['叙拉古人'],
        },
        'sound_beta_2/sfx/direct_hit': {
          'scriptCount': 3,
          'stories': ['孤星'],
        },
      },
    };
    final catalog = <String, dynamic>{
      'variables': {
        'M_SYS_TITLE': 'sound_beta_2/music/sys/m_sys_title_loop',
        'm_retro_theme': 'sound_beta_2/music/act24side#retro/theme_loop',
        'm_extra_at': '@avg/audio/extra.mp3',
        'm_extra_http': 'https://cdn.example.com/bgm.mp3',
        // 非音频变量不应混入 bgm_stories.csv
        'e_snakeslayer': 'avg_079_daoguang01',
      },
      'characters': <String, dynamic>{},
      'backgroundPpu': <String, dynamic>{},
    };

    await exportCandidates(index: index, catalog: catalog, output: tempDir);

    final csvBytes = await File(
      '${tempDir.path}/bgm_stories.csv',
    ).readAsBytes();
    final rows = _parseCsvBytes(csvBytes);
    expect(
      rows.first,
      ['key', 'scriptCount', 'topStories', 'resolvedPath', 'audioUrl'],
    );
    expect(rows.length, 6);

    expect(rows[1], [
      r'$m_sys_title',
      '25',
      '序章;第一章',
      'sound_beta_2/music/sys/m_sys_title_loop',
      'https://torappu.prts.wiki/assets/audio/music/sys/m_sys_title_loop.mp3',
    ]);
    expect(rows[2], [
      r'$m_retro_theme',
      '8',
      '叙拉古人',
      'sound_beta_2/music/act24side#retro/theme_loop',
      'https://torappu.prts.wiki/assets/audio/music/act24side%23retro/theme_loop.mp3',
    ]);
    expect(rows[3], [
      'sound_beta_2/sfx/direct_hit',
      '3',
      '孤星',
      'sound_beta_2/sfx/direct_hit',
      'https://torappu.prts.wiki/assets/audio/sfx/direct_hit.mp3',
    ]);
    expect(rows[4], [
      r'$m_extra_at',
      '0',
      '',
      "'@avg/audio/extra.mp3",
      'https://torappu.prts.wiki/assets/avg/audio/extra.mp3',
    ]);
    expect(rows[5], [
      r'$m_extra_http',
      '0',
      '',
      'https://cdn.example.com/bgm.mp3',
      'https://cdn.example.com/bgm.mp3',
    ]);
  });

  test('导出 expression_candidates.csv 含基础键/差分键/alias/personId 且不生成情绪词', () async {
    final cutinName = 'avg_cutin_1#2';
    final cutinFile = 'Avg_${cutinName.toLowerCase().replaceAll('#', '-')}.png';
    final cutinHash = md5.convert(utf8.encode(cutinFile)).toString();
    final expectedCutinUrl =
        'https://media.prts.wiki/${cutinHash[0]}/${cutinHash.substring(0, 2)}/$cutinFile';

    final index = <String, dynamic>{
      'schema': 1,
      'characterArt': {
        'avg_003_kalts_1': {
          'personId': 'op:char_003_kalts',
          'kind': 'operator',
          'scriptCount': 142,
          'stories': ['第十四章', '孤星'],
        },
        'avg_npc_001_1': {
          'kind': 'npc',
          'scriptCount': 5,
          'stories': ['序章'],
        },
      },
    };
    final catalog = <String, dynamic>{
      'variables': <String, dynamic>{},
      'backgroundPpu': <String, dynamic>{},
      'characters': {
        'avg_npc_001_1': {
          'array': [
            {
              'name': 'avg_npc_001_1#1',
              'alias': 'normal',
              'group': -1,
              'image': 'avg_npc_001_1/body#1',
            },
            {
              'name': cutinName,
              'alias': '',
              'group': -1,
            },
          ],
        },
        'Avg_003_kalts_1': {
          'groups': [
            {
              'mode': 'face_overlay',
              'base': 'avg_003_kalts_1/base',
              'faceRect': {'x': 10, 'y': 20, 'w': 30, 'h': 40},
            },
          ],
          'array': [
            {
              'index': 0,
              'body': 0,
              'alias': 'calm',
              'group': 0,
              'face': 'avg_003_kalts_1/face_1',
            },
            {
              'index': 1,
              'body': 1,
              'alias': '=evil_alias',
              'group': 0,
              'face': 'avg_003_kalts_1/face_2',
            },
          ],
        },
      },
    };

    await exportCandidates(index: index, catalog: catalog, output: tempDir);

    final csvBytes = await File(
      '${tempDir.path}/expression_candidates.csv',
    ).readAsBytes();
    final rows = _parseCsvBytes(csvBytes);
    expect(
      rows.first,
      [
        'baseKey',
        'variantKey',
        'alias',
        'personId',
        'scriptCount',
        'topStories',
        'bodyUrl',
        'faceUrl',
      ],
    );
    expect(rows.length, 5);

    // 按 scriptCount 降序，avg_003_kalts_1 排在最前，且保留 array 顺序
    expect(rows[1], [
      'avg_003_kalts_1',
      'avg_003_kalts_1#1',
      'calm',
      'op:char_003_kalts',
      '142',
      '第十四章;孤星',
      'https://torappu.prts.wiki/assets/avg/characters/avg_003_kalts_1/base.png',
      'https://torappu.prts.wiki/assets/avg/characters/avg_003_kalts_1/face_1.png',
    ]);
    // 含公式注入字符的 alias 正确转义
    expect(rows[2], [
      'avg_003_kalts_1',
      'avg_003_kalts_1#2\$2',
      "'=evil_alias",
      'op:char_003_kalts',
      '142',
      '第十四章;孤星',
      'https://torappu.prts.wiki/assets/avg/characters/avg_003_kalts_1/base.png',
      'https://torappu.prts.wiki/assets/avg/characters/avg_003_kalts_1/face_2.png',
    ]);
    // group < 0：image 路径与 # 编码
    expect(rows[3], [
      'avg_npc_001_1',
      'avg_npc_001_1#1',
      'normal',
      '',
      '5',
      '序章',
      'https://torappu.prts.wiki/assets/avg/characters/avg_npc_001_1/body%231.png',
      '',
    ]);
    // group < 0 且无 image 时回退 cutin MD5 地址
    expect(rows[4], [
      'avg_npc_001_1',
      cutinName,
      '',
      '',
      '5',
      '序章',
      expectedCutinUrl,
      '',
    ]);
  });

  test('CSV 转义正确处理引号、逗号、换行与公式前缀', () async {
    final index = <String, dynamic>{
      'schema': 1,
      'backgrounds': {
        'bg_special': {
          'scriptCount': 1,
          'stories': ['故事"A", 第一章\n续'],
          'label': '=HYPERLINK("x")',
          'category': '@cat',
        },
      },
    };

    await exportCandidates(
      index: index,
      catalog: const <String, dynamic>{},
      output: tempDir,
    );

    final csvBytes = await File(
      '${tempDir.path}/scene_candidates.csv',
    ).readAsBytes();
    final rows = _parseCsvBytes(csvBytes);
    expect(rows[1], [
      'bg_special',
      'background',
      '1',
      '故事"A", 第一章\n续',
      'https://torappu.prts.wiki/assets/avg/background/bg_special.png',
      "'=HYPERLINK(\"x\")",
      "'@cat",
    ]);
  });
}

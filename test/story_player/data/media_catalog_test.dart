
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_player/script.dart';


void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('音频路径中的特殊字符不成为 URI 片段或查询参数', () {
    final catalog = MediaCatalog(
      variables: {
        'slash': 'Sound_Beta_2/CustomSE/act24side#retro/act24side_p_imp_MHdualswords_1',
        'special': 'Sound_Beta_2/AVG/a b?c%d',
      },
      characters: {},
      backgroundPpu: {},
    );
    final slash = catalog.audio(r'$slash')!;
    expect(
      slash.toString(),
      'https://torappu.prts.wiki/assets/audio/customse/act24side%23retro/act24side_p_imp_mhdualswords_1.mp3',
    );
    expect(slash.fragment, isEmpty);
    expect(
      catalog.audio(r'$special')!.toString(),
      'https://torappu.prts.wiki/assets/audio/avg/a%20b%3Fc%25d.mp3',
    );
    final warnings = <String>[];
    expect(
      catalog.dependencies(
        StoryScript.parse(r'[PlaySound(key="$slash")]'),
        warnings,
      ),
      contains(slash),
    );
    expect(warnings, isEmpty);
  });
  test('音频查找忽略大小写，但不改变剧情文本变量表', () {
    final catalog = MediaCatalog(
      variables: {
        'SomeText': '保持原名',
        'MusicKey': '@audio/a.mp3',
        'musickey': '@audio/b.mp3',
      },
      characters: {},
      backgroundPpu: {},
    );
    expect(catalog.variables['SomeText'], '保持原名');
    expect(catalog.audio(r'$MusicKey')!.path, '/assets/audio/a.mp3');
    expect(catalog.audio(r'$musickey')!.path, '/assets/audio/b.mp3');
    expect(catalog.audio(r'$MUSICKEY')!.path, '/assets/audio/b.mp3');
  });
  test('混合大小写和首尾空白的音频变量全部解析，未知变量仍报错', () {
    final variables = {
      'd_avg_OriginiumArts_soundwave':
          'Sound_Beta_2/AVG/d_avg_OriginiumArts_soundwave',
      'd_avg_OriginiumArts_fire_long':
          'Sound_Beta_2/AVG/d_avg_OriginiumArts_fire_long',
      'd_avg_OriginiumArts_heart_1':
          'Sound_Beta_2/AVG/d_avg_OriginiumArts_heart_1',
      'ReunionNormal_loop': 'Sound_Beta_2/Music/AVG/m_avg_ReunionNormal_loop',
      'ReunionNormal_intro': 'Sound_Beta_2/Music/AVG/m_avg_ReunionNormal_intro',
      'm_sys_act51sideInstrumental_loop':
          'Sound_Beta_2/Music/AVG/m_sys_act51sideInstrumental_loop',
      'd_avg_Qinggong': 'Sound_Beta_2/AVG/d_avg_Qinggong',
      'd_avg_OriginiumArts_fire_short':
          'Sound_Beta_2/AVG/d_avg_OriginiumArts_fire_short',
      'd_avg_Warlockarrow': 'Sound_Beta_2/AVG/d_avg_Warlockarrow',
    };
    final catalog = MediaCatalog(
      variables: variables,
      characters: {},
      backgroundPpu: {},
    );
    for (final entry in variables.entries) {
      final expected =
          'https://torappu.prts.wiki/assets/audio/${entry.value.toLowerCase().substring(13)}.mp3';
      expect(catalog.audio(' \$${entry.key} ').toString(), expected);
      expect(
        catalog.audio('\$${entry.key.toUpperCase()}').toString(),
        expected,
      );
    }
    final warnings = <String>[];
    final script = StoryScript.parse(
      variables.keys.map((key) => '[PlaySound(key="\$$key")]').join('\n'),
    );
    expect(catalog.dependencies(script, warnings), hasLength(9));
    expect(warnings, isEmpty);
    catalog.dependencies(
      StoryScript.parse(r'[PlaySound(key="$missing")]'),
      warnings,
    );
    expect(warnings.single, contains('未解析音频'));
  });
  test('立绘按 body/index 选择差分并定位 face_overlay，保留路径层级和美元符', () {
    final catalog = MediaCatalog(
      variables: {'music': 'Sound_Beta_2/Music/Test/loop'},
      backgroundPpu: {},
      characters: {
        'actor': {
          'pos': {'x': 30, 'y': 150},
          'size': {'x': 1000, 'y': 1000},
          'groups': [
            {
              'mode': 'face_overlay',
              'base': r'actor/actor$1',
              'faceRect': {'x': 460, 'y': 87, 'w': 115, 'h': 82},
            },
          ],
          'array': [
            {
              'name': r'1$1',
              'alias': '',
              'group': 0,
              'face': r'actor/1$1',
              'body': 0,
              'index': 0,
            },
            {
              'name': r'2$1',
              'alias': '',
              'group': 0,
              'face': r'actor/2$1',
              'body': 0,
              'index': 1,
            },
          ],
        },
      },
    );
    final art = catalog.character(r'actor#2$1')!;
    expect(art.body.toString(), contains('actor/actor%241.png'));
    expect(art.face.toString(), contains('actor/2%241.png'));
    expect(art.faceRect!.left, 460);
    expect(art.size.width, 1000);
    expect(
      catalog.audio(r'$music').toString(),
      'https://torappu.prts.wiki/assets/audio/music/test/loop.mp3',
    );
    expect(catalog.character(r'actor#99$1'), isNull);
    final warnings = <String>[];
    final dependencies = catalog.dependencies(
      StoryScript.parse(
        r'[charslot(slot="m",name="actor#2$1")]'
        '\n'
        r'[interlude(maskid="group_interclude_square_common",channel=3)]'
        '\n'
        r'[interlude(channel=3,type=3,name="avg_4223_botany_1#1$1")]'
        '\n'
        r'[Blocker(style="slider",fadetime=0.5)]',
      ),
      warnings,
    );
    expect(dependencies, hasLength(3));
    expect(
      catalog.image(r'avg_4223_botany_1#1$1', kind: 'cutin').toString(),
      r'https://media.prts.wiki/7/7d/Avg_avg_4223_botany_1-1$1.png',
    );
    expect(
      dependencies.any((u) => u.path.endsWith('.png') && u.host.isNotEmpty),
      isTrue,
    );
    expect(warnings, isEmpty);
  });

  test('立绘键忽略大小写和脚本末尾空白，素材路径保留原始大小写', () {
    final catalog = MediaCatalog(
      variables: {},
      backgroundPpu: {},
      characters: {
        'char_1507_Mephisto_1': {
          'pos': {'x': 0, 'y': 0},
          'size': {'x': 100, 'y': 100},
          'array': [
            {
              'group': -1,
              'image': 'char_1507_Mephisto_1/char_1507_Mephisto_6',
              'body': 0,
              'index': 5,
            },
          ],
        },
      },
    );
    final art = catalog.character(' CHAR_1507_MEPHISTO_1#6 ');
    expect(
      art?.body.path,
      endsWith('/char_1507_Mephisto_1/char_1507_Mephisto_6.png'),
    );
  });

  test('字体与滑动遮罩随应用打包，运行时不下载', () async {
    final font = await rootBundle.load(MediaCatalog.fontAsset);
    expect(font.lengthInBytes, greaterThan(1000000));
    // FontLoader 只接受 SFNT 容器，WOFF2 不会让字体真正生效。
    expect(String.fromCharCodes(font.buffer.asUint8List(0, 4)), isNot('wOF2'));
    expect(
      (await rootBundle.load(MediaCatalog.slideMaskAsset)).lengthInBytes,
      greaterThan(0),
    );
  });
  test('图片遮罩和数值枚举 avgdisplay 进入静态依赖，重复 URL 去重', () {
    final catalog = MediaCatalog(
      variables: {},
      characters: {},
      backgroundPpu: {},
    );
    final dependencies = catalog.dependencies(
      StoryScript.parse('''
[blocker(image="mask",a=1)]
[cgitem(image="mask")]
[avgdisplay(style=5,slot=1,name="snow")]
[avgdisplay(style="bg",slot="bgover",name="snow")]
[avgdisplay(style=3,slot=1,name="unsupported")]
'''),
      [],
    );
    expect(dependencies, {
      catalog.image('mask', cg: true),
      catalog.image('snow'),
    });
  });
}

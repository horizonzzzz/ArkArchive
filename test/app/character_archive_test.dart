import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/character/character_archive_paths.dart';
import 'package:arknights_story_player/app/character/character_archive_page.dart';
import 'package:arknights_story_player/app/character/character_detail_page.dart';
import 'package:arknights_story_player/app/character/character_voice_player.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';

import '../helpers/memory_cache.dart';

class _FakeVoiceBackend implements CharacterVoiceBackend {
  final _posController = StreamController<Duration>.broadcast();
  final _doneController = StreamController<bool>.broadcast();
  Uri? lastSource;
  int playCount = 0;
  int stopCount = 0;
  bool disposed = false;

  @override
  Future<Duration?> setSource(Uri uri) async {
    lastSource = uri;
    return const Duration(seconds: 4);
  }

  @override
  Future<void> play() async {
    playCount++;
    _posController.add(const Duration(seconds: 1));
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }

  @override
  Future<void> stop() async {
    stopCount++;
  }

  @override
  Stream<Duration> get positions => _posController.stream;

  @override
  Stream<bool> get completedStream => _doneController.stream;

  @override
  void dispose() {
    disposed = true;
    unawaited(_posController.close());
    unawaited(_doneController.close());
  }
}

Map<String, dynamic> personJson({
  String id = 'op:char_002_amiya',
  String name = '阿米娅',
  String kind = 'operator',
  int count = 2,
}) => {
  'id': id,
  'name': name,
  'kind': kind,
  'appellation': 'Amiya',
  'aliases': ['奇美拉（测试）'],
  'class': '术师',
  'rarity': 5,
  'faction': '罗德岛',
  'forms': kind == 'operator'
      ? [
          {'id': 'char_002_amiya', 'label': '阿米娅', 'class': '术师', 'rarity': 5},
          {
            'id': 'char_1037_amiya3',
            'label': '阿米娅（医疗）',
            'class': '医疗',
            'rarity': 6,
          },
        ]
      : [],
  'storyCount': count,
  'lineCount': count * 10,
  'firstStory': count > 0 ? 'main/one' : null,
  'detailFile': characterDetailFilename(id),
};

Map<String, dynamic> indexJson() => {
  'schema': 1,
  'version': 'fixture',
  'generatedAt': '2026-11-10T00:00:00Z',
  'coverage': {'complete': true},
  'people': [
    personJson(),
    personJson(id: 'npc:friend', name: '阿米娅的朋友', kind: 'npc', count: 0),
  ],
  'stories': {
    'main/one': {
      'chapter': '测试篇章',
      'code': '0-1',
      'name': '初见',
      'tag': '行动前',
      'order': 0,
      'scriptHash': 'hash',
    },
  },
};

Map<String, dynamic> detailJson() => {
  'id': 'op:char_002_amiya',
  'profile': [
    {
      'formId': 'char_002_amiya',
      'title': '基础档案',
      'text': '公开资料',
      'spoiler': false,
    },
    {
      'formId': 'char_002_amiya',
      'title': '深层档案',
      'text': '隐藏身份',
      'spoiler': true,
    },
    {
      'formId': 'char_002_amiya',
      'formIds': ['char_1037_amiya3'],
      'title': '医疗档案',
      'text': '医疗形态资料',
      'spoiler': false,
    },
  ],
  'artCandidates': [],
  'appearances': [
    {
      'story': 'main/one',
      'lineCount': 20,
      'snippets': [
        {'commandIndex': 3, 'line': 5, 'speaker': '阿米娅', 'text': '剧情秘密对白'},
      ],
    },
  ],
};

class ArchiveBundle extends CachingAssetBundle {
  final reads = <String, int>{};
  bool fail = false;
  Map<String, dynamic> detail = detailJson();
  Map<String, dynamic> index = indexJson();
  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    reads.update(key, (v) => v + 1, ifAbsent: () => 1);
    if (fail) throw FlutterError('模拟资源缺失');
    return jsonEncode(key.endsWith('index.json') ? index : detail);
  }

  @override
  Future<ByteData> load(String key) => throw UnimplementedError();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('搜索代号和别名，并将精确名称放在包含匹配前', () {
    final index = CharacterIndex.fromJson(indexJson());
    expect(index.search(query: ' 阿米娅 ').first.name, '阿米娅');
    expect(index.search(query: 'aMIya').first.name, '阿米娅');
    expect(index.search(query: '奇美拉(测试)').first.name, '阿米娅');
    expect(index.search(query: '不存在'), isEmpty);
    expect(index.search(kind: 'npc').single.name, '阿米娅的朋友');
  });

  test('筛选覆盖异格形态，但职业和星级必须属于同一形态', () {
    final index = CharacterIndex.fromJson(indexJson());
    expect(index.search(profession: '医疗', rarity: 6).single.name, '阿米娅');
    expect(index.search(profession: '术师', rarity: 6), isEmpty);
    expect(index.search(profession: '医疗', faction: '其他阵营'), isEmpty);
  });

  test('首次出场排序将没有识别记录的人物放到最后', () {
    final index = CharacterIndex.fromJson(indexJson());
    expect(
      index.search(order: CharacterOrder.firstAppearance).last.storyCount,
      0,
    );
  });

  test('长 NPC 名称使用定长安全文件名且保持唯一', () {
    final id = 'npc:${Uri.encodeComponent(List.filled(40, '叶莉萨维塔').join())}';
    final filename = characterDetailFilename(id);
    expect(filename.length, 73);
    expect(Uri.encodeComponent(filename), filename);
    expect(characterDetailFilename('$id-a'), isNot(filename));
  });

  test('拒绝不完整索引和逃逸详情路径', () {
    expect(
      () => CharacterIndex.fromJson({
        ...indexJson(),
        'coverage': {'complete': false},
      }),
      throwsFormatException,
    );
    expect(
      () => CharacterSummary.fromJson({
        ...personJson(),
        'detailFile': '../index.json',
      }),
      throwsFormatException,
    );
  });

  test('档案适配官方 patch 的形态范围', () {
    final detail = CharacterDetail.fromJson(detailJson());
    expect(detail.profile.last.appliesTo('char_1037_amiya3'), isTrue);
    expect(detail.profile.last.appliesTo('char_002_amiya'), isFalse);
  });

  test('仓库复用读取且可在失败后显式重试', () async {
    final bundle = ArchiveBundle();
    final repository = CharacterRepository(bundle: bundle);
    final index = await repository.loadIndex();
    await repository.loadIndex();
    expect(bundle.reads['assets/characters/index.json'], 1);
    bundle.fail = true;
    await expectLater(
      repository.loadDetail(index.people.first),
      throwsFlutterError,
    );
    bundle.fail = false;
    final detail = await repository.loadDetail(
      index.people.first,
      reload: true,
    );
    expect(detail.id, index.people.first.id);
    await repository.loadDetail(index.people.first);
    expect(bundle.reads['assets/characters/details/op_char_002_amiya.json'], 2);
  });

  test('仓库拒绝详情人物错配', () async {
    final bundle = ArchiveBundle()..detail = {'id': 'npc:wrong'};
    final repository = CharacterRepository(bundle: bundle);
    final index = await repository.loadIndex();
    await expectLater(
      repository.loadDetail(index.people.first),
      throwsFormatException,
    );
  });

  test('真实随包资源可以离线读取索引和阿米娅三形态', () async {
    final repository = CharacterRepository();
    final index = await repository.loadIndex();
    // 快照人数随数据批次变化；下限防止意外打包成空数据或样本数据。
    expect(index.people.length, greaterThan(1000));
    final person = index.people.singleWhere((p) => p.id == 'op:char_002_amiya');
    expect(person.forms.length, 3);
    expect(person.forms.map((f) => f.name), ['阿米娅', '阿米娅(近卫)', '阿米娅(医疗)']);
    expect(index.search(query: '阿米娅(近卫)').single.id, person.id);
    expect(index.search(query: '恩希欧迪斯').single.name, '银灰');
    expect(index.search(query: '维什戴尔').single.name, 'W');
    expect(index.search(query: '米拉娜').single.kind, 'npc');
    expect((await repository.loadDetail(person)).profile, isNotEmpty);
  });

  Future<void> pumpArchive(
    WidgetTester tester, {
    double width = 375,
    double height = 900,
    double scale = 1,
    ArchiveBundle? bundle,
    bool detail = false,
    CharacterReplay? replay,
  }) async {
    tester.view.reset();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, height);
    addTearDown(tester.view.reset);
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    final repository = CharacterRepository(bundle: bundle ?? ArchiveBundle());
    final index = CharacterIndex.fromJson(indexJson());
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: detail
            ? CharacterDetailPage(
                person: index.people.first,
                index: index,
                repository: repository,
                store: store,
                onReplay: replay,
              )
            : Scaffold(
                body: CharacterArchivePage(
                  store: store,
                  repository: repository,
                ),
              ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('窄屏搜索、打开人物、返回后保留搜索条件', (tester) async {
    await pumpArchive(tester);
    await tester.enterText(find.byType(TextField), '阿米娅');
    await tester.pumpAndSettle();
    await tester.tap(find.text('阿米娅').last);
    await tester.pumpAndSettle();
    expect(find.text('基础档案'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '阿米娅',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('空结果分别清除搜索和筛选，筛选面板可提交', (tester) async {
    await pumpArchive(tester);
    await tester.enterText(find.byType(TextField), '不存在');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('医疗'));
    await tester.ensureVisible(find.text('应用筛选'));
    await tester.tap(find.text('应用筛选'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('筛选：已选 1 项'), findsOneWidget);
    await tester.tap(find.text('清除筛选'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '不存在',
    );
    await tester.tap(find.widgetWithText(AkButton, '清除搜索'));
    await tester.pumpAndSettle();
    expect(find.text('阿米娅'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('筛选组合、取消切换及确认切换保留正确状态', (tester) async {
    await pumpArchive(tester);
    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('医疗'));
    await tester.ensureVisible(find.text('6 星'));
    await tester.tap(find.text('6 星'));
    await tester.ensureVisible(find.text('应用筛选'));
    await tester.tap(find.text('应用筛选'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('筛选：已选 2 项'), findsOneWidget);
    expect(find.text('阿米娅'), findsOneWidget);
    expect(find.text('阿米娅的朋友'), findsNothing);
    await tester.ensureVisible(find.text('剧情角色').first);
    await tester.tap(find.text('剧情角色').first);
    await tester.pumpAndSettle();
    expect(find.text('切换后将清除职业、阵营和星级筛选条件。'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('筛选：已选 2 项'), findsOneWidget);
    await tester.tap(find.text('剧情角色').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('切换'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('筛选'), findsOneWidget);
    expect(find.text('阿米娅的朋友'), findsOneWidget);
  });

  testWidgets('窄屏放大文字时页头和筛选仍可操作', (tester) async {
    await pumpArchive(tester, width: 320, height: 700, scale: 1.5);
    expect(find.byKey(const Key('character-header')), findsOneWidget);
    expect(find.byTooltip('筛选'), findsOneWidget);
    expect(find.byTooltip('排序：出场次数'), findsOneWidget);
    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('医疗'));
    await tester.tap(find.text('医疗'));
    await tester.ensureVisible(find.text('应用筛选'));
    await tester.tap(find.text('应用筛选'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('筛选：已选 1 项'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('筛选重置仅修改草稿，关闭后保留已应用条件', (tester) async {
    await pumpArchive(tester);
    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('医疗'));
    await tester.tap(find.byType(AkSelect<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('罗德岛').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('应用筛选'));
    await tester.tap(find.text('应用筛选'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('筛选：已选 2 项'), findsOneWidget);
    await tester.tap(find.byTooltip('筛选：已选 2 项'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('重置筛选'));
    await tester.tap(find.text('重置筛选'));
    await tester.pumpAndSettle();
    expect(find.text('全部阵营'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byTooltip('筛选：已选 2 项'), findsOneWidget);
  });

  testWidgets('人物列表滚动时页头固定', (tester) async {
    final bundle = ArchiveBundle();
    bundle.index = {
      ...indexJson(),
      'people': [
        for (var i = 0; i < 30; i++) personJson(id: 'op:char_$i', name: '人物$i'),
      ],
    };
    await pumpArchive(tester, bundle: bundle);
    final header = find.byKey(const Key('character-header'));
    final before = tester.getTopLeft(header);
    final list = find.byKey(const PageStorageKey('character-archive-list'));
    await tester.drag(list, const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(header), before);
    expect(find.text('人物0'), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('深层档案默认展示，形态切换采用对应资料', (tester) async {
    await pumpArchive(tester, detail: true);
    expect(find.text('隐藏身份'), findsOneWidget);
    expect(find.text('其他称呼：奇美拉（测试）'), findsOneWidget);
    expect(find.text('剧情秘密对白'), findsNothing);
    await tester.tap(find.byType(AkSelect<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('阿米娅（医疗） · 医疗').last);
    await tester.pumpAndSettle();
    expect(find.text('医疗档案'), findsOneWidget);
    expect(find.text('基础档案'), findsNothing);
  });

  testWidgets('旧数据标记不隐藏画廊立绘', (tester) async {
    final bundle = ArchiveBundle()
      ..detail = {
        ...detailJson(),
        'artCandidates': [
          {'kind': 'elite0', 'verified': true, 'spoiler': false},
          {'kind': 'elite2', 'verified': true, 'spoiler': true},
          {'kind': 'avg', 'verified': true},
        ],
      };
    await pumpArchive(tester, detail: true, bundle: bundle);
    await tester.tap(find.text('立绘'));
    await tester.pumpAndSettle();
    expect(find.text('基础立绘'), findsOneWidget);
    expect(find.text('精英二立绘'), findsOneWidget);
    expect(find.text('剧情立绘 3'), findsOneWidget);
  });
  testWidgets('展开篇章直接显示节选，回放传入正确位置', (tester) async {
    CharacterSnippet? clicked;
    await pumpArchive(
      tester,
      detail: true,
      replay: (story, snippet) async {
        clicked = snippet;
      },
    );
    await tester.tap(find.text('出场'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('测试篇章'));
    await tester.pumpAndSettle();
    expect(find.text('剧情秘密对白'), findsOneWidget);
    await tester.tap(find.text('回放此处'));
    await tester.pumpAndSettle();
    expect(clicked?.commandIndex, 3);
    expect(clicked?.line, 5);
  });

  testWidgets('资源加载失败显示重试入口并可恢复', (tester) async {
    final bundle = ArchiveBundle()..fail = true;
    await pumpArchive(tester, bundle: bundle);
    expect(find.text('人物档案暂时无法读取'), findsOneWidget);
    bundle.fail = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('阿米娅'), findsOneWidget);
  });

  for (final width in [320.0, 1280.0]) {
    testWidgets('宽度 $width 下双倍文字无溢出', (tester) async {
      await pumpArchive(tester, width: width, scale: 2);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await pumpArchive(tester, width: width, scale: 2, detail: true);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('头部精简 Tag、干员五栏与 NPC 三栏动态展示，模组/语音试听/时装画廊正常联动', (tester) async {
    tester.view.reset();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1024, 900);
    addTearDown(tester.view.reset);

    final requestedUris = <Uri>[];
    final client = MockClient((request) async {
      requestedUris.add(request.url);
      if (request.url.path.endsWith('.mp3')) {
        return http.Response.bytes(Uint8List.fromList([1, 2, 3, 4]), 200);
      }
      return http.Response('not found', 404);
    });
    final cache = MemoryCache();
    final store = AssetStore(client: client, cache: cache);
    addTearDown(store.close);
    final backend = _FakeVoiceBackend();

    final bundle = ArchiveBundle()
      ..detail = {
        ...detailJson(),
        'artCandidates': [
          {
            'formId': 'char_002_amiya',
            'kind': 'elite0',
            'url': 'https://media.prts.wiki/0/00/base.png',
            'verified': true,
          },
          {
            'formId': 'char_002_amiya',
            'kind': 'skin',
            'skinId': 'char_002_amiya@winter#1',
            'title': '报童',
            'brand': '忒斯特收藏/I',
            'dialog': '阿米娅的冬日装扮。',
            'description': '伦蒂尼姆的天空总是灰色的。',
            'usage': '私服之一。',
            'drawer': '唯@W',
            'url':
                'https://torappu.prts.wiki/assets/char_arts/char_002_amiya_winter%231.png',
            'verified': true,
          },
        ],
        'modules': [
          {
            'id': 'uniequip_002_amiya',
            'formId': 'char_002_amiya',
            'name': 'DWDB-221E',
            'type': 'ADVANCED',
            'code': 'CCR-Y',
            'desc': '专属模组故事正文。',
            'unlock': '精英二 Lv.50',
            'missions': ['完成 5 次作战'],
          },
          {
            'id': 'uniequip_001_amiya',
            'formId': 'char_002_amiya',
            'name': '阿米娅证章',
            'type': 'INITIAL',
            'code': 'ORIGINAL',
            'desc': '默认证章描述。',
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
            {
              'lang': 'JP',
              'label': '日文',
              'group': 'JP',
              'wordKey': 'char_002_amiya',
              'cv': ['黑泽朋世'],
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
          {
            'id': 'CN_020',
            'formId': 'char_002_amiya',
            'title': '部署1',
            'text': '请下达指令。',
            'category': 'battle',
            'index': 20,
          },
        ],
      };

    final index = CharacterIndex.fromJson(indexJson());
    final repository = CharacterRepository(bundle: bundle);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: CharacterDetailPage(
          person: index.people.first,
          index: index,
          repository: repository,
          store: store,
          voiceBackend: backend,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 头部精简：不显示「已识别 N 幕 · M 句」Tag
    expect(find.textContaining('已识别 2 幕'), findsNothing);
    expect(find.text('术师 · 5 星'), findsOneWidget);
    expect(find.text('罗德岛'), findsOneWidget);

    // 干员拥有 5 个 Tab，画廊带时装时显示「立绘与时装」
    expect(find.byKey(const Key('character-tab-modules')), findsOneWidget);
    expect(find.byKey(const Key('character-tab-voices')), findsOneWidget);
    expect(find.text('立绘与时装'), findsOneWidget);

    // 切到模组页
    await tester.tap(find.byKey(const Key('character-tab-modules')));
    await tester.pumpAndSettle();
    expect(find.text('DWDB-221E'), findsOneWidget);
    expect(find.text('专属模组故事正文。'), findsOneWidget);
    expect(find.text('阿米娅证章'), findsOneWidget);

    // 切到语音页并试听，验证拉取普通话 mp3 并写入共享缓存
    await tester.tap(find.byKey(const Key('character-tab-voices')));
    await tester.pumpAndSettle();
    expect(find.textContaining('CV：陶典'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('voice-cat-battle')));
    await tester.pumpAndSettle();
    expect(find.text('部署1'), findsOneWidget);
    expect(find.text('任命助理'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('voice-play-CN_020')));
    await tester.pumpAndSettle();
    expect(backend.playCount, 1);
    expect(
      requestedUris.any(
        (u) =>
            u.toString() ==
            'https://torappu.prts.wiki/assets/audio/voice_cn/char_002_amiya/cn_020.mp3',
      ),
      isTrue,
    );

    // 切换日文语种，CV 同步更新
    await tester.tap(find.byKey(const ValueKey('voice-lang-JP')));
    await tester.pumpAndSettle();
    expect(find.textContaining('CV：黑泽朋世'), findsOneWidget);

    // 切到立绘与时装画廊，筛选时装并展示图文文案
    await tester.tap(find.byKey(const Key('character-tab-gallery')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('gallery-filter-skin')));
    await tester.pumpAndSettle();
    expect(find.text('忒斯特收藏/I'), findsOneWidget);
    expect(find.text('伦蒂尼姆的天空总是灰色的。'), findsOneWidget);
    expect(find.text('阿米娅的冬日装扮。'), findsOneWidget);

    // NPC 自动隐藏模组与语音 Tab
    final npcBundle = ArchiveBundle()
      ..detail = {'id': 'npc:friend', 'profile': [], 'appearances': []};
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: CharacterDetailPage(
          person: index.people.last,
          index: index,
          repository: CharacterRepository(bundle: npcBundle),
          store: store,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('character-tab-modules')), findsNothing);
    expect(find.byKey(const Key('character-tab-voices')), findsNothing);
    expect(find.byKey(const Key('character-tab-gallery')), findsOneWidget);
  });
}

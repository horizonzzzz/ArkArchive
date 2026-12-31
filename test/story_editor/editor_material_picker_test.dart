import 'dart:async';
import 'dart:convert';


import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/panels/editor_material_cards.dart';
import 'package:arknights_story_player/story_editor/panels/editor_materials.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';

import '../helpers/editor_storage_fake.dart';
import '../helpers/memory_cache.dart';

// 此处只测试模拟的分页和两条背景，不能让随包全量目录改变它们所在的页码。
class _OnlineOnlyBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async => throw StateError('无随包目录');
}

final Uint8List _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jXioAAAAASUVORK5CYII=',
);

class _FakePickerResources extends EditorPreviewResources {
  _FakePickerResources(
    super.store, {
    required Future<EditorMaterialIndex> materialIndex,
    required this.initialCatalog,
    this.refreshCatalogFuture,
    this.cgImagesFuture,
    this.effectNames = const [],
  }) : super(materialIndex: materialIndex);

  final MediaCatalog initialCatalog;
  final Future<MediaCatalog>? refreshCatalogFuture;
  final Future<List<String>>? cgImagesFuture;
  bool cgOfflineValue = false;
  bool thumbnailFails = false;
  bool Function(FieldType type, String key)? unavailable;
  final List<String> effectNames;

  int pickerCatalogCalls = 0;
  int refreshPickerCatalogCalls = 0;
  int releaseThumbnailBodiesCalls = 0;
  final List<(String key, bool cg, bool isCharacter)> thumbnailRequests = [];

  @override
  bool get cgOffline => cgOfflineValue;

  @override
  Future<MediaCatalog> pickerCatalog() async {
    pickerCatalogCalls++;
    return initialCatalog;
  }

  @override
  Future<MediaCatalog> refreshPickerCatalog() async {
    refreshPickerCatalogCalls++;
    final pending = refreshCatalogFuture;
    if (pending != null) return pending;
    return initialCatalog;
  }

  @override
  Future<List<String>> cgImages() async {
    final pending = cgImagesFuture;
    if (pending != null) return pending;
    return const [];
  }

  @override
  Future<List<String>> effects() async => effectNames;

  @override
  ImageProvider? peekThumbnail(
    String key, {
    bool cg = false,
    bool isCharacter = false,
  }) => null;

  @override
  Future<ImageProvider?> loadThumbnail(
    String key, {
    bool cg = false,
    bool isCharacter = false,
    bool refresh = false,
    String? story,
  }) async {
    thumbnailRequests.add((key, cg, isCharacter));
    if (thumbnailFails) throw StateError('thumbnail failed');
    return MemoryImage(_tinyPng);
  }

  @override
  bool mediaUnavailable(FieldType type, String key) =>
      unavailable?.call(type, key) ?? super.mediaUnavailable(type, key);
  @override
  void releaseThumbnailBodies() {
    releaseThumbnailBodiesCalls++;
    super.releaseThumbnailBodies();
  }
}

AssetStore _createStore() => AssetStore(
  cache: MemoryCache(),
  client: MockClient(
    (_) async => http.Response.bytes(
      _tinyPng,
      200,
      headers: {'content-type': 'image/png'},
    ),
  ),
);

CharacterIndex _buildCharacters() => CharacterIndex.fromJson({
  'schema': 1,
  'coverage': <String, dynamic>{'complete': true},
  'version': 'test',
  'generatedAt': '',
  'people': [
    {
      'id': 'op:char_003_kalts',
      'name': '凯尔希',
      'kind': 'operator',
      'appellation': "Kal'tsit",
      'aliases': ['医生', '老猫'],
      'faction': '罗德岛',
      'class': '医疗',
      'rarity': 6,
      'forms': [],
      'thumbnailUrl': '',
      'portraitUrl': '',
      'firstStory': '序章',
      'storyCount': 142,
      'lineCount': 800,
      'detailFile': 'op_char_003_kalts.json',
    },
    {
      'id': 'op:char_103_angel',
      'name': '能天使',
      'kind': 'operator',
      'appellation': 'Exusiai',
      'aliases': ['阿能'],
      'faction': '企鹅物流',
      'class': '狙击',
      'rarity': 6,
      'forms': [],
      'thumbnailUrl': '',
      'portraitUrl': '',
      'firstStory': '喧闹法则',
      'storyCount': 32,
      'lineCount': 220,
      'detailFile': 'op_char_103_angel.json',
    },
  ],
  'stories': <String, dynamic>{},
});

Map<String, dynamic> _charEntry(
  String body,
  List<Map<String, dynamic>> array,
) => {
  'size': const {'x': 1024, 'y': 1024},
  'pos': const {'x': 0, 'y': 0},
  'groups': [
    {
      'mode': 'face_overlay',
      'base': body,
      'faceRect': const {'x': 120, 'y': 80, 'w': 160, 'h': 160},
    },
  ],
  'array': [
    for (final item in array)
      {...item, 'group': 0, 'face': '${body}_face_${item['name']}'},
  ],
};

MediaCatalog _buildCharacterCatalog({int extraNpcCount = 26}) {
  final kaltsArt1 = _charEntry('kalts_body_1', [
    {'name': '1', 'index': 0, 'body': 0},
    {'name': '2', 'index': 1, 'body': 0},
    {'name': '3', 'index': 2, 'body': 0, 'alias': 'serious'},
  ]);
  final kaltsArt2 = _charEntry('kalts_body_2', [
    {'name': '1', 'index': 0, 'body': 0},
    {'name': '2', 'index': 1, 'body': 0},
  ]);
  final angelArt = _charEntry('angel_body_1', [
    {'name': '1', 'index': 0, 'body': 0},
    {'name': '2', 'index': 1, 'body': 0},
  ]);
  final characters = <String, dynamic>{
    'avg_003_kalts_1': kaltsArt1,
    // 与 avg_003_kalts_1 同图，折叠为旧键。
    'char_003_kalts_1': kaltsArt1,
    // 不同立绘，保留为第二形象。
    'avg_003_kalts_2': kaltsArt2,
    'avg_103_angel_1': angelArt,
  };
  for (var i = 1; i <= extraNpcCount; i++) {
    final id = i.toString().padLeft(3, '0');
    characters['avg_npc_${id}_1'] = _charEntry('npc_${id}_body', [
      {'name': '1', 'index': 0, 'body': 0},
    ]);
  }
  return MediaCatalog(
    variables: const {
      'm_sys_title': 'sound_beta_2/music/m_sys_title',
      'p_imp_sword': 'sound_beta_2/sfx/p_imp_sword',
    },
    characters: characters,
    backgroundPpu: const {'bg_corridor': 1, 'bg_wild_a': 1},
  );
}

EditorMaterialIndex _buildIndex() => EditorMaterialIndex(
  characters: _buildCharacters(),
  data: const EditorMaterialIndexData(
    thresholds: {
      'commonCharacterMinScripts': 20,
      'commonCharacterTopN': 2,
      'commonBackgroundMinScripts': 50,
      'commonCgMinScripts': 2,
    },
    characterArt: {
      'avg_003_kalts_1': MaterialMetadata(
        personId: 'op:char_003_kalts',
        stories: ['第十四章', '孤星'],
        scriptCount: 142,
      ),
      'char_003_kalts_1': MaterialMetadata(
        personId: 'op:char_003_kalts',
        stories: ['主线序章'],
        scriptCount: 12,
      ),
      'avg_003_kalts_2': MaterialMetadata(
        personId: 'op:char_003_kalts',
        stories: ['巴别塔'],
        scriptCount: 40,
      ),
      'avg_103_angel_1': MaterialMetadata(
        personId: 'op:char_103_angel',
        stories: ['喧闹法则'],
        scriptCount: 32,
      ),
      'avg_npc_001_1': MaterialMetadata(stories: ['叙拉古人'], scriptCount: 10),
    },
    backgrounds: {
      'bg_corridor': MaterialMetadata(
        label: '罗德岛走廊',
        category: '室内·建筑',
        aliases: ['走廊', '罗德岛'],
        stories: ['序章', '孤星'],
        scriptCount: 300,
      ),
      'bg_wild_a': MaterialMetadata(stories: ['第一章'], scriptCount: 80),
    },
    cgs: {
      'cg_static_01': MaterialMetadata(
        label: '静谧星海',
        category: '废墟·战场',
        stories: ['孤星'],
        scriptCount: 5,
      ),
      'cg_static_02': MaterialMetadata(stories: ['第十四章'], scriptCount: 1),
    },
    audio: {
      r'$m_sys_title': MaterialMetadata(stories: ['序章'], scriptCount: 25),
    },
  ),
);

Future<(String, EditorAsset?)?> _openPicker(
  WidgetTester tester, {
  required EditorField field,
  required String current,
  required EditorPreviewResources resources,
  Map<String, EditorAsset> assets = const {},
}) async {
  (String, EditorAsset?)? result;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => AkButton(
            label: 'open',
            onPressed: () async {
              result = await showAkDialog<(String, EditorAsset?)>(
                context: context,
                builder: (_) => EditorMaterialPicker(
                  field: field,
                  current: current,
                  resources: resources,
                  assets: assets,
                  storage: EditorStorageFake(),
                ),
              );
            },
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return result;
}

void main() {
  testWidgets(
    '立绘两级导航：一级仅搜人物/别名/阵营/篇章/基础键，不搜差分；二级切换形象、默认与#1仅显一次、返回保留搜索和页码并释放body',
    (tester) async {
      final store = _createStore();
      addTearDown(store.close);
      final resources = _FakePickerResources(
        store,
        materialIndex: Future.value(_buildIndex()),
        initialCatalog: _buildCharacterCatalog(),
      );
      addTearDown(resources.dispose);

      (String, EditorAsset?)? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => AkButton(
                label: 'open',
                onPressed: () async {
                  selected = await showAkDialog<(String, EditorAsset?)>(
                    context: context,
                    builder: (_) => EditorMaterialPicker(
                      field: const EditorField(
                        'name',
                        '人物立绘',
                        FieldType.character,
                      ),
                      current: '',
                      resources: resources,
                      assets: const {},
                      storage: EditorStorageFake(),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // 一级应显示人物组与第 1 页，并支持翻到第 2 页后返回保持页码。
      expect(find.text('凯尔希'), findsOneWidget);
      expect(find.text('能天使'), findsOneWidget);
      expect(find.byTooltip('选择页数'), findsOneWidget);

      await tester.tap(find.byTooltip('下一页'));
      await tester.pumpAndSettle();
      expect(find.text('凯尔希'), findsNothing);
      expect(find.text('avg npc 023 1'), findsOneWidget);

      // 进入第 2 页未归属人物二级页，单形象不显示形象胶囊，返回后仍停留在第 2 页。
      await tester.tap(find.text('avg npc 023 1'));
      await tester.pumpAndSettle();
      expect(find.text('形象 1 (1)'), findsNothing);
      expect(find.text('表情 1'), findsOneWidget);
      expect(resources.releaseThumbnailBodiesCalls, 0);

      await tester.tap(find.byTooltip('返回人物列表'));
      await tester.pumpAndSettle();
      expect(resources.releaseThumbnailBodiesCalls, 1);
      expect(find.text('avg npc 023 1'), findsOneWidget);

      // 一级搜索：别名、阵营、篇章、基础键可命中，差分键不命中。
      final searchField = find.byType(EditableText);
      await tester.enterText(searchField, '企鹅物流');
      await tester.pumpAndSettle();
      expect(find.text('能天使'), findsOneWidget);
      expect(find.text('凯尔希'), findsNothing);

      await tester.enterText(searchField, "Kal'tsit");
      await tester.pumpAndSettle();
      expect(find.text('凯尔希'), findsOneWidget);

      await tester.enterText(searchField, 'avg_003_kalts_1#2');
      await tester.pumpAndSettle();
      expect(find.text('凯尔希'), findsNothing);
      expect(find.text('没有匹配素材'), findsOneWidget);

      await tester.enterText(searchField, '孤星');
      await tester.pumpAndSettle();
      expect(find.text('凯尔希'), findsOneWidget);

      await tester.enterText(searchField, 'avg_003_kalts_2');
      await tester.pumpAndSettle();
      expect(find.text('凯尔希'), findsOneWidget);

      // 进入凯尔希二级页：多形象显示带差分数胶囊，不同立绘不合并，默认与 #1 同图仅显示一次。
      await tester.tap(find.text('凯尔希'));
      await tester.pumpAndSettle();
      expect(find.text('形象 1 (3)'), findsOneWidget);
      expect(find.text('形象 2 (2)'), findsOneWidget);
      // 精确搜索形象基础键时，进入该形象而非频次最高的形象。
      expect(find.text('表情 3 · 严肃'), findsNothing);
      await tester.tap(find.text('形象 1 (3)'));
      await tester.pumpAndSettle();
      expect(find.text('表情 1'), findsOneWidget);
      expect(find.text('默认 · #1'), findsOneWidget);
      expect(find.text('表情 2'), findsOneWidget);
      expect(find.text('表情 3 · 严肃'), findsOneWidget);

      // 切换第二形象并验证差分刷新。
      await tester.tap(find.text('形象 2 (2)'));
      await tester.pumpAndSettle();
      expect(find.text('表情 3 · 严肃'), findsNothing);
      expect(find.text('表情 2'), findsOneWidget);

      // 返回一级列表，保留之前的搜索词 'avg_003_kalts_2'，并释放 body 池。
      await tester.tap(find.byTooltip('返回人物列表'));
      await tester.pumpAndSettle();
      expect(resources.releaseThumbnailBodiesCalls, 2);
      expect(find.text('avg_003_kalts_2'), findsOneWidget);
      expect(find.text('凯尔希'), findsOneWidget);

      // 搜索并进入单形象干员能天使，选中差分后返回规范键并在 dispose 时释放 body。
      await tester.enterText(searchField, '能天使');
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: find.byType(AkCard), matching: find.text('能天使')),
      );
      await tester.pumpAndSettle();
      expect(find.text('形象 1 (2)'), findsNothing);
      await tester.tap(find.text('表情 2'));
      await tester.pumpAndSettle();

      expect(selected?.$1, 'avg_103_angel_1#2');
      expect(resources.releaseThumbnailBodiesCalls, 3);
    },
  );

  testWidgets('立绘一级高亮当前与直达当前角色差分、旧键高亮提示、本地上传角色直选无二级页', (tester) async {
    final store = _createStore();
    addTearDown(store.close);
    final localAsset = EditorAsset.create(
      'custom_char.png',
      _tinyPng,
      width: 1,
      height: 1,
    );
    final resources = _FakePickerResources(
      store,
      materialIndex: Future.value(_buildIndex()),
      initialCatalog: _buildCharacterCatalog(extraNpcCount: 2),
    );
    addTearDown(resources.dispose);

    (String, EditorAsset?)? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => AkButton(
              label: 'open',
              onPressed: () async {
                selected = await showAkDialog<(String, EditorAsset?)>(
                  context: context,
                  builder: (_) => EditorMaterialPicker(
                    field: const EditorField(
                      'name',
                      '人物立绘',
                      FieldType.character,
                    ),
                    current: 'char_003_kalts_1#2',
                    resources: resources,
                    assets: {localAsset.key: localAsset},
                    storage: EditorStorageFake(),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // 一级高亮凯尔希卡片并提供直达当前角色差分入口。
    final kaltsCard = tester.widget<AkCard>(
      find.ancestor(of: find.text('凯尔希'), matching: find.byType(AkCard)),
    );
    expect(kaltsCard.selected, isTrue);
    expect(find.text('直达当前角色差分'), findsOneWidget);

    // 点击直达当前角色差分 -> 定位对应形象，高亮折叠旧键对应的表情 2 并显示温和提示。
    await tester.tap(find.text('直达当前角色差分'));
    await tester.pumpAndSettle();
    expect(find.textContaining('char_003_kalts_1#2'), findsOneWidget);
    final variant2Card = tester.widget<AkCard>(
      find.ancestor(of: find.text('表情 2'), matching: find.byType(AkCard)),
    );
    expect(variant2Card.selected, isTrue);

    // 返回一级后直接点击本地上传角色卡片 -> 不进二级页直接返回。
    await tester.tap(find.byTooltip('返回人物列表'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('本地 · custom_char.png'));
    await tester.pumpAndSettle();
    expect(selected?.$1, localAsset.key);
    expect(selected?.$2, same(localAsset));
  });

  testWidgets('背景隐藏空分类、显示语义分类与出处，后台刷新目录不重置用户搜索', (tester) async {
    final store = _createStore();
    addTearDown(store.close);
    final refreshCompleter = Completer<MediaCatalog>();
    final resources = _FakePickerResources(
      store,
      materialIndex: Future.value(_buildIndex()),
      initialCatalog: _buildCharacterCatalog(extraNpcCount: 0),
      refreshCatalogFuture: refreshCompleter.future,
    );
    addTearDown(resources.dispose);

    await _openPicker(
      tester,
      field: const EditorField('image', '背景', FieldType.background),
      current: 'bg_corridor',
      resources: resources,
    );

    // 有条目的「室内·建筑」显示，空分类「城邦·街景」「自然·野外」「废墟·战场」「纯色·光效」自动隐藏。
    expect(find.text('室内·建筑'), findsWidgets);
    expect(find.text('城邦·街景'), findsNothing);
    expect(find.text('自然·野外'), findsNothing);
    expect(find.text('废墟·战场'), findsNothing);
    expect(find.text('纯色·光效'), findsNothing);
    expect(find.text('罗德岛走廊'), findsOneWidget);
    expect(find.textContaining('出自：序章、孤星'), findsOneWidget);
    expect(resources.refreshPickerCatalogCalls, 1);

    // 用户输入搜索后后台目录刷新到达，搜索词与筛选状态保持不变。
    await tester.enterText(find.byType(EditableText), '走廊');
    await tester.pumpAndSettle();
    expect(find.text('罗德岛走廊'), findsOneWidget);
    expect(find.text('bg wild a'), findsNothing);

    refreshCompleter.complete(
      MediaCatalog(
        variables: const {},
        characters: const {},
        backgroundPpu: const {
          'bg_corridor': 1,
          'bg_wild_a': 1,
          'bg_new_scene': 1,
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('走廊'), findsOneWidget);
    expect(find.text('罗德岛走廊'), findsOneWidget);
    expect(find.text('bg new scene'), findsNothing);
  });

  testWidgets('CG 先用内置索引清单立即可用，异步合并在线列表并支持离线提示', (tester) async {
    final store = _createStore();
    addTearDown(store.close);
    final cgCompleter = Completer<List<String>>();
    final resources = _FakePickerResources(
      store,
      materialIndex: Future.value(_buildIndex()),
      initialCatalog: _buildCharacterCatalog(extraNpcCount: 0),
      cgImagesFuture: cgCompleter.future,
    );
    addTearDown(resources.dispose);

    await _openPicker(
      tester,
      field: const EditorField('image', '插图 / CG', FieldType.cg),
      current: '',
      resources: resources,
    );

    // 在线 cgImages 尚未返回时，已立即展示 index.data.cgs.keys；CG 人工卡片不展示 AI 泛化标题。
    expect(find.text('静谧星海'), findsNothing);
    expect(find.text('cg static 01'), findsOneWidget);
    expect(find.text('cg_static_01'), findsOneWidget);
    expect(find.text('当前处于离线模式：仅可预览和试听已缓存素材'), findsNothing);

    // 模拟离线回退完成。
    resources.cgOfflineValue = true;
    cgCompleter.complete(const ['cg_static_01', 'cg_static_02']);
    await tester.pumpAndSettle();

    expect(find.text('当前处于离线模式：仅可预览和试听已缓存素材'), findsOneWidget);
    expect(find.text('cg static 01'), findsOneWidget);

    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    // 在线合并场景：异步合并新增 CG，同时保留用户已输入的搜索词。
    final onlineCompleter = Completer<List<String>>();
    final onlineResources = _FakePickerResources(
      store,
      materialIndex: Future.value(_buildIndex()),
      initialCatalog: _buildCharacterCatalog(extraNpcCount: 0),
      cgImagesFuture: onlineCompleter.future,
    );
    addTearDown(onlineResources.dispose);

    await _openPicker(
      tester,
      field: const EditorField('image', '插图 / CG', FieldType.cg),
      current: '',
      resources: onlineResources,
    );
    await tester.enterText(find.byType(EditableText), 'online');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配素材'), findsOneWidget);

    onlineCompleter.complete(const ['cg_static_01', 'cg_online_99']);
    await tester.pumpAndSettle();

    expect(find.text('online'), findsOneWidget);
    expect(find.text('cg_online_99'), findsOneWidget);
    expect(find.text('当前处于离线模式：仅可预览和试听已缓存素材'), findsNothing);
  });

  testWidgets('音频显示出处与试听按钮，FX 隐藏上传且不依赖远端目录', (tester) async {
    final store = _createStore();
    addTearDown(store.close);
    final resources = _FakePickerResources(
      store,
      materialIndex: Future.value(_buildIndex()),
      initialCatalog: _buildCharacterCatalog(extraNpcCount: 0),
      effectNames: const ['fx_rain', 'fx_snow'],
    );
    addTearDown(resources.dispose);

    await _openPicker(
      tester,
      field: const EditorField('key', '背景音乐', FieldType.music),
      current: r'$m_sys_title',
      resources: resources,
    );

    expect(find.text(r'$m_sys_title'), findsOneWidget);
    expect(find.textContaining('出自：序章'), findsOneWidget);
    expect(find.byTooltip('试听'), findsOneWidget);
    expect(find.byTooltip('上传本地素材'), findsOneWidget);

    // 关闭音乐弹窗并测试 FX 选择器。
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    final fxResources = _FakePickerResources(
      store,
      materialIndex: Future.value(_buildIndex()),
      initialCatalog: _buildCharacterCatalog(extraNpcCount: 0),
      effectNames: const ['fx_rain', 'fx_snow'],
    );
    addTearDown(fxResources.dispose);

    (String, EditorAsset?)? fxResult;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => AkButton(
              label: 'open-fx',
              onPressed: () async {
                fxResult = await showAkDialog<(String, EditorAsset?)>(
                  context: context,
                  builder: (_) => EditorMaterialPicker(
                    field: const EditorField('name', '剧情特效', FieldType.fx),
                    current: '',
                    resources: fxResources,
                    assets: const {},
                    storage: EditorStorageFake(),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open-fx'));
    await tester.pumpAndSettle();

    expect(fxResources.pickerCatalogCalls, 0);
    expect(find.byTooltip('上传本地素材'), findsNothing);
    expect(find.text('fx_rain'), findsOneWidget);

    await tester.tap(find.text('fx_rain'));
    await tester.pumpAndSettle();
    expect(fxResult?.$1, 'fx_rain');
  });

  testWidgets('窄屏 360x640 下立绘一级、直达入口、分页与二级多形象差分网格均无溢出', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final store = _createStore();
    addTearDown(store.close);
    final resources = _FakePickerResources(
      store,
      materialIndex: Future.value(_buildIndex()),
      initialCatalog: _buildCharacterCatalog(extraNpcCount: 26),
    );
    addTearDown(resources.dispose);

    await _openPicker(
      tester,
      field: const EditorField('name', '人物立绘', FieldType.character),
      current: 'char_003_kalts_1#2',
      resources: resources,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('直达当前角色差分'), findsOneWidget);
    expect(find.byTooltip('选择页数'), findsOneWidget);

    await tester.tap(find.text('直达当前角色差分'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('形象 1 (3)'), findsOneWidget);
    expect(find.text('形象 2 (2)'), findsOneWidget);
    expect(find.text('表情 2'), findsOneWidget);

    await tester.tap(find.text('形象 2 (2)'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('返回人物列表'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
  testWidgets('直达当前角色时，最后一行差分进入可见区域', (tester) async {
    final store = _createStore();
    addTearDown(store.close);
    final catalog = _buildCharacterCatalog(extraNpcCount: 0);
    catalog.characters['avg_003_kalts_2'] = _charEntry('many', [
      for (var i = 0; i < 35; i++) {'name': '${i + 1}', 'index': i, 'body': 0},
    ]);
    final resources = _FakePickerResources(
      store,
      materialIndex: Future.value(_buildIndex()),
      initialCatalog: catalog,
    );
    addTearDown(resources.dispose);
    await _openPicker(
      tester,
      field: const EditorField('name', '人物立绘', FieldType.character),
      current: 'avg_003_kalts_2#35',
      resources: resources,
    );
    await tester.tap(find.text('直达当前角色差分'));
    await tester.pumpAndSettle();
    expect(find.text('表情 35').hitTestable(), findsOneWidget);
    expect(find.text('表情 1'), findsNothing);
  });

  testWidgets('最近使用按类型隔离，点选素材即确认返回', (tester) async {
    debugResetRecentMaterials();
    addTearDown(debugResetRecentMaterials);
    final store = _createStore();
    addTearDown(store.close);
    final resources = _FakePickerResources(
      store,
      materialIndex: Future.value(_buildIndex()),
      initialCatalog: _buildCharacterCatalog(extraNpcCount: 0),
    );
    addTearDown(resources.dispose);

    (String, EditorAsset?)? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => AkButton(
              label: 'open',
              onPressed: () async {
                selected = await showAkDialog<(String, EditorAsset?)>(
                  context: context,
                  builder: (_) => EditorMaterialPicker(
                    field: const EditorField(
                      'image',
                      '背景',
                      FieldType.background,
                    ),
                    current: '',
                    resources: resources,
                    assets: const {},
                    storage: EditorStorageFake(),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('最近使用'), findsNothing);

    // 首次选择后弹窗关闭，该素材进入本类型的最近使用。
    await tester.tap(find.text('罗德岛走廊'));
    await tester.pumpAndSettle();
    expect(selected?.$1, 'bg_corridor');

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('最近使用'), findsOneWidget);

    // 点选素材即确认并关闭弹窗，不再提供连续选择模式。
    await tester.tap(find.text('bg wild a'));
    await tester.pumpAndSettle();
    expect(find.text('最近使用'), findsNothing);
    expect(selected?.$1, 'bg_wild_a');

    // 最近使用按素材类型隔离：切换到背景音乐选择器不展示背景最近项。
    await _openPicker(
      tester,
      field: const EditorField('key', '背景音乐', FieldType.music),
      current: '',
      resources: resources,
    );
    expect(find.text('最近使用'), findsNothing);
  });

  testWidgets('缩略图加载失败时点击重试', (tester) async {
    final store = _createStore();
    addTearDown(store.close);
    final resources = _FakePickerResources(
      store,
      materialIndex: Future.value(_buildIndex()),
      initialCatalog: _buildCharacterCatalog(extraNpcCount: 0),
    );
    addTearDown(resources.dispose);

    // 缩略图加载失败时给出点击重试，重试会重新请求缩略图。
    resources.thumbnailFails = true;
    await _openPicker(
      tester,
      field: const EditorField('image', '背景', FieldType.background),
      current: '',
      resources: resources,
    );
    expect(find.textContaining('点击重试'), findsWidgets);
    final before = resources.thumbnailRequests.length;
    resources.thumbnailFails = false;
    await tester.tap(find.textContaining('点击重试').first);
    await tester.pumpAndSettle();
    expect(resources.thumbnailRequests.length, greaterThan(before));
  });

  test('音频试听异常分类：中断静默，区分远端缺失与本地失败', () {
    expect(
      classifyAudioPreviewError(
        PlayerInterruptedException('interrupted'),
        isRemote: true,
      ),
      isNull,
    );
    expect(
      classifyAudioPreviewError(
        PlayerException(404, 'HTTP 404 Not Found', null),
        isRemote: true,
      ),
      '远端音频资源不存在或已失效（404）',
    );
    expect(
      classifyAudioPreviewError(
        PlayerException(500, 'timeout', null),
        isRemote: true,
      ),
      '远端音频加载失败，可能资源已失效或网络异常',
    );
    expect(
      classifyAudioPreviewError(StateError('boom'), isRemote: true),
      '远端音频加载失败，可能资源已失效或网络异常',
    );
    expect(
      classifyAudioPreviewError(StateError('decode error'), isRemote: false),
      '本地音频暂时无法试听',
    );
  });

  testWidgets('音频试听失败后把试听按钮换成重试入口', (tester) async {
    var retries = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EditorMaterialAudioRow(
            item: EditorMaterialItem(
              key: r'$m_sys_title',
              label: '系统标题',
              category: '',
              terms: const [],
            ),
            selected: false,
            playing: false,
            failed: true,
            onTap: () {},
            onTogglePlay: () => retries++,
          ),
        ),
      ),
    );
    await tester.tap(find.text('重试'));
    expect(retries, 1);
  });

  testWidgets('分类筛选 tag 溢出时支持翻页箭头、鼠标滚轮与鼠标拖拽向右滚动', (tester) async {
    final store = _createStore();
    addTearDown(store.close);
    final categories = <String>[
      '剧情·氛围',
      '战斗·紧张',
      '日常·舒缓',
      '环境·自然',
      '情绪·悲伤',
      '轻松·诙谐',
      '特殊·演出',
      '仪式·庄严',
      '悬疑·潜伏',
      '尾声·余韵',
    ];
    final variables = <String, String>{};
    final audioMeta = <String, MaterialMetadata>{};
    for (var i = 0; i < categories.length; i++) {
      final key = 'm_bgm_$i';
      variables[key] = 'sound_beta_2/music/$key';
      audioMeta['\$$key'] = MaterialMetadata(
        label: '测试曲目 $i',
        category: categories[i],
        scriptCount: 50 - i,
      );
    }
    final index = EditorMaterialIndex(
      characters: _buildCharacters(),
      data: EditorMaterialIndexData(audio: audioMeta),
    );
    final catalog = MediaCatalog(
      variables: variables,
      characters: const {},
      backgroundPpu: const {},
    );
    final resources = _FakePickerResources(
      store,
      materialIndex: Future.value(index),
      initialCatalog: catalog,
    );
    addTearDown(resources.dispose);

    await _openPicker(
      tester,
      field: const EditorField('key', 'BGM', FieldType.music),
      current: '',
      resources: resources,
    );

    final categoryStrip = find.byKey(
      const ValueKey('material-category-scroll'),
    );
    expect(categoryStrip, findsOneWidget);
    final scrollableFinder = find.descendant(
      of: categoryStrip,
      matching: find.byType(Scrollable),
    );
    ScrollPosition position() =>
        tester.state<ScrollableState>(scrollableFinder).position;

    expect(position().maxScrollExtent, greaterThan(0));
    expect(position().pixels, 0);
    expect(
      find.descendant(of: categoryStrip, matching: find.byTooltip('向右滚动')),
      findsOneWidget,
    );

    // 1) 点击右侧翻页箭头可以向右滚动，并出现向左翻页箭头。
    await tester.tap(
      find.descendant(of: categoryStrip, matching: find.byTooltip('向右滚动')),
    );
    await tester.pumpAndSettle();
    final afterArrow = position().pixels;
    expect(afterArrow, greaterThan(0));
    expect(
      find.descendant(of: categoryStrip, matching: find.byTooltip('向左滚动')),
      findsOneWidget,
    );

    // 2) 在桌面端把鼠标悬停在分类条上滚垂直滚轮，自动映射为横向滚动。
    // 翻页箭头可能已滚到末端，先回到起点再验证滚轮。
    position().jumpTo(0);
    await tester.pumpAndSettle();
    final center = tester.getCenter(scrollableFinder);
    tester.binding.handlePointerEvent(
      PointerScrollEvent(position: center, scrollDelta: const Offset(0, 120)),
    );
    await tester.pumpAndSettle();
    final afterWheel = position().pixels;
    expect(afterWheel, greaterThan(0));

    // 3) 鼠标左键按住向右拖动也可以水平滚动。
    final mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kPrimaryMouseButton,
    );
    addTearDown(mouse.removePointer);
    await mouse.down(center);
    await tester.pump();
    for (var i = 0; i < 5; i++) {
      await mouse.moveBy(const Offset(24, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await mouse.up();
    await tester.pumpAndSettle();
    expect(position().pixels, lessThan(afterWheel));
  });

  testWidgets('素材选择器可跳到指定页，缩略图加载时显示进度', (tester) async {
    final nextPageImage = Completer<http.Response>();
    final image = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jXioAAAAASUVORK5CYII=',
    );
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((request) async {
        if (request.url.path == '/api/v1/story-resources/explore') {
          final page = request.url.queryParameters['page'];
          final ids = page == '1'
              ? List.generate(
                  24,
                  (index) => 'cg_${index.toString().padLeft(2, '0')}',
                )
              : ['cg_24'];
          return http.Response(
            jsonEncode({
              'pageCount': 2,
              'entries': [
                for (final id in ids)
                  {
                    'resource': {'type': 'image', 'id': id},
                  },
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.url.path.endsWith('/cg_24.png')) {
          return nextPageImage.future;
        }
        if (request.url.path.endsWith('.png')) {
          return http.Response.bytes(
            image,
            200,
            headers: {'content-type': 'image/png'},
          );
        }
        return http.Response(
          '{}',
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(store.close);
    final resources = EditorPreviewResources(
      store,
      bundle: _OnlineOnlyBundle(),
    );
    addTearDown(resources.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EditorMaterialPicker(
            field: const EditorField('image', '插图 / CG', FieldType.cg),
            current: '',
            resources: resources,
            assets: const {},
            storage: EditorStorageFake(),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));

    expect(find.text('cg_23'), findsOneWidget);
    expect(find.text('cg_24'), findsNothing);

    await tester.tap(find.byTooltip('选择页数'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('2').last);
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('cg_24'), findsOneWidget);
    expect(find.byType(AkSpinner), findsWidgets);
    expect(find.text('cg_23'), findsNothing);

    nextPageImage.complete(
      http.Response.bytes(image, 200, headers: {'content-type': 'image/png'}),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

}

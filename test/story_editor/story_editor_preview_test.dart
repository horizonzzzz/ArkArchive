import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';

import 'dart:convert';

import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_prts_bundle.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/memory_cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'embedded PRTS background previews without requesting its URL',
    () async {
      final png = Uint8List.sublistView(
        await rootBundle.load('assets/images/slide_mask.png'),
      );
      final background = Uri.parse(
        'https://torappu.prts.wiki/assets/avg/background/test.png',
      );
      final requests = <Uri>[];
      final store = AssetStore(
        cache: MemoryCache(),
        client: MockClient((request) async {
          requests.add(request.url);
          if (MediaCatalog.tableUris.contains(request.url)) {
            return http.Response('{}', 200);
          }
          return http.Response('not found', 404);
        }),
      );
      addTearDown(store.close);
      final resources = EditorPreviewResources(store);
      addTearDown(resources.dispose);
      final asset = PrtsAsset(
        uri: background,
        kind: 'image',
        sourceKey: 'test',
      ).withBytes(png);
      final project = EditorProject.create('离线预览').copyWith(
        prtsAssets: {background: asset},
        scenes: [
          EditorScene('第一幕', [
            StoryBeat('背景', [
              const EditCommand('background', {
                'image': 'test',
                'fadetime': '0',
              }),
            ]),
          ]),
        ],
      );
      final compiled = project.compile();
      final prepared = await resources.prepare(
        project,
        compiled,
        end: compiled.script.commands.length,
        audible: false,
        active: () => true,
      );
      addTearDown(prepared.dispose);
      expect(prepared.textures[background]?.width, 128);
      expect(requests, isNot(contains(background)));
    },
  );

  test('素材、FX、舞台状态和缓存隔离可跨作品导出导入', () async {
    final png = Uint8List.sublistView(
      await rootBundle.load('assets/images/slide_mask.png'),
    );
    final requests = <Uri>[];
    final cache = MemoryCache();
    final store = AssetStore(
      cache: cache,
      client: MockClient((request) async {
        requests.add(request.url);
        if (MediaCatalog.tableUris.contains(request.url)) {
          return http.Response('{}', 200);
        }
        if (request.url.path.endsWith('/avg/background/test.png')) {
          return http.Response.bytes(png, 200);
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(store.close);
    final resources = EditorPreviewResources(store);
    addTearDown(resources.dispose);
    expect(await resources.effects(), contains('avg_fire_01'));
    final portrait = EditorAsset.create(
      'portrait.png',
      png,
      width: 1,
      height: 1,
    );
    final project = EditorProject.create('演出验证').copyWith(
      assets: {portrait.key: portrait},
      scenes: [
        EditorScene('第一幕', [
          StoryBeat('开场', [
            const EditCommand('background', {'image': 'test', 'fadetime': '0'}),
            EditCommand('charslot', {
              'slot': 'l',
              'name': portrait.key,
              'posto': '8,20',
              'duration': '0',
            }),
            EditCommand('charslot', {
              'slot': 'r',
              'name': portrait.key,
              'posto': '3,4',
              'duration': '0',
            }),
            const EditCommand('blocker', {'a': '0.4', 'fadetime': '0'}),
            const EditCommand('bgeffect', {'name': 'avg_fire_01', 'x': '42'}),
            const EditCommand('dialogue', {'text': '第一句'}),
          ]),
          const StoryBeat('第二幕', [
            EditCommand('dialogue', {'text': '第二句'}),
          ]),
          const StoryBeat('收尾', [
            EditCommand('dialogue', {'text': '第三句'}),
          ]),
        ]),
      ],
    );
    Future<PreparedStage> prepare(EditorProject p) {
      final compiled = p.compile();
      return resources.prepare(
        p,
        compiled,
        end: compiled.script.commands.length,
        audible: false,
        active: () => true,
      );
    }

    final restored = EditorProject.decode(project.export());
    final linear = await prepare(project);
    addTearDown(linear.dispose);
    final resumed = await prepare(restored);
    addTearDown(resumed.dispose);
    expect(resumed.textures[portrait.uri]?.width, 128);
    expect(resumed.textures[resumed.catalog.image('test')]?.width, 128);
    expect(resumed.engine.warnings, isEmpty);
    await linear.engine.start();
    expect(linear.engine.state.text, '第一句');
    final start = restored.compile().ranges[(0, 1)]!.$1;
    expect(await resumed.engine.rebuildBefore(start), isTrue);
    final actual = resumed.engine.state;
    final original = linear.engine.state;
    expect(actual.backgrounds.single.key, original.backgrounds.single.key);
    expect(actual.characters.map((n) => (n.slot, n.actionX, n.actionY)), [
      ('l', 8.0, 20.0),
      ('r', 3.0, 4.0),
    ]);
    expect(
      actual.characters.map((n) => (n.slot, n.actionX, n.actionY)),
      original.characters.map((n) => (n.slot, n.actionX, n.actionY)),
    );
    expect(actual.blockerAlpha, closeTo(original.blockerAlpha, 0.01));
    expect(actual.effects.single.offset.dx, 42);
    expect(actual.effects.single.offset, original.effects.single.offset);
    await resumed.engine.advance();
    expect(actual.text, '第一句');
    await resumed.engine.advance();
    expect(actual.text, '第二句');
    await resumed.engine.advance();
    await resumed.engine.advance();
    expect(actual.text, '第三句');
    expect(requests, hasLength(4));
    expect(cache.data, isEmpty);
    expect(cache.stories, isEmpty);
    expect(store.playbackProgresses, isEmpty);
    expect(store.completedStories, isEmpty);
  });
  test('PRTS CG 索引分页加载、校验并复用结果', () async {
    final requests = <Uri>[];
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((request) async {
        requests.add(request.url);
        final page = request.url.queryParameters['page'];
        final entries = page == '1'
            ? [
                {
                  'resource': {'type': 'image', 'id': 'cg_B'},
                },
                {
                  'resource': {'type': 'background', 'id': 'skip'},
                },
              ]
            : [
                {
                  'resource': {'type': 'image', 'id': 'CG_A'},
                },
                {
                  'resource': {'type': 'image', 'id': '../invalid'},
                },
              ];
        return http.Response(
          jsonEncode({'pageCount': 2, 'entries': entries}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(store.close);
    final resources = EditorPreviewResources(
      store,
      materialIndex: Future.value(EditorMaterialIndex()),
    );
    addTearDown(resources.dispose);

    expect(await resources.cgImages(), ['cg_a', 'cg_b']);
    expect(await resources.cgImages(), ['cg_a', 'cg_b']);
    expect(requests, hasLength(2));
    expect(requests.map((uri) => uri.queryParameters['page']), ['1', '2']);
  });

  test('locateCommand 把全局指令索引映射回幕/分镜/指令坐标', () {
    final project = EditorProject.create('定位').copyWith(
      scenes: [
        EditorScene('第一幕', [
          StoryBeat('引入', [
            const EditCommand('background', {'image': 'a'}),
          ]),
          StoryBeat('推进', [
            const EditCommand('background', {'image': 'b'}),
            const EditCommand('background', {'image': 'c'}),
          ]),
        ]),
        EditorScene('第二幕', [
          StoryBeat('收束', [
            const EditCommand('background', {'image': 'd'}),
          ]),
        ]),
      ],
    );
    final compiled = project.compile();

    final first = locateCommand(compiled, 0)!;
    expect((first.sceneIndex, first.beatIndex, first.commandIndex), (0, 0, 0));
    final third = locateCommand(compiled, 2)!;
    expect((third.sceneIndex, third.beatIndex, third.commandIndex), (0, 1, 1));
    final last = locateCommand(compiled, 3)!;
    expect((last.sceneIndex, last.beatIndex, last.commandIndex), (1, 0, 0));
    expect(locateCommand(compiled, -1), isNull);
    expect(locateCommand(compiled, 99), isNull);
  });

  test('previewIssues 为可定位的试播警告补上坐标并合并运行时提示', () {
    final project = EditorProject.create('警告').copyWith(
      scenes: [
        EditorScene('第一幕', [
          StoryBeat('引入', [
            const EditCommand('background', {'image': 'a'}),
          ]),
          StoryBeat('推进', [
            const EditCommand('background', {'image': 'b'}),
          ]),
        ]),
      ],
    );
    final compiled = project.compile();

    final issues = previewIssues(
      compiled: compiled,
      validated: const [
        EditorIssue('结构问题', sceneIndex: 0, beatIndex: 0, commandIndex: 0),
      ],
      warnings: const [
        StageWarning('图片缺失', commandIndex: 1),
        StageWarning('无法定位的警告'),
      ],
      liveWarnings: const ['运行时提示'],
    );

    expect(issues.map((issue) => issue.message).toSet(), {
      '结构问题',
      '图片缺失',
      '无法定位的警告',
      '运行时提示',
    });
    final located = issues.firstWhere((issue) => issue.message == '图片缺失');
    expect(
      (located.sceneIndex, located.beatIndex, located.commandIndex),
      (0, 1, 0),
    );
    expect(issues.firstWhere((i) => i.message == '无法定位的警告').locatable, isFalse);
  });

  test('prepare 为不支持的脚本指令记录可定位警告', () async {
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((request) async => http.Response('{}', 200)),
    );
    addTearDown(store.close);
    final resources = EditorPreviewResources(store);
    addTearDown(resources.dispose);
    final project = EditorProject.create('未知指令').copyWith(
      scenes: [
        EditorScene('第一幕', [
          StoryBeat('引入', [
            const EditCommand('background', {'image': 'a'}),
          ]),
          StoryBeat('未知', [const EditCommand('unknown_tag_xyz', {})]),
        ]),
      ],
    );
    final compiled = project.compile();
    final prepared = await resources.prepare(
      project,
      compiled,
      end: compiled.script.commands.length,
      audible: false,
      active: () => true,
    );
    addTearDown(prepared.dispose);

    final warning = prepared.warnings.firstWhere(
      (entry) => entry.message.contains('unknown_tag_xyz'),
    );
    expect(warning.commandIndex, 1);
    expect(
      previewIssues(
        compiled: compiled,
        validated: const [],
        warnings: prepared.warnings,
        liveWarnings: const [],
      ).any((issue) => issue.locatable),
      isTrue,
    );
  });
}

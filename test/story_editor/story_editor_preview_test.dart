import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';

import 'dart:convert';

import 'package:arknights_story_player/story_editor/platform/editor_platform.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_prts_bundle.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/data/story_repository.dart';
import 'package:arknights_story_player/story_player/runtime/story_audio.dart';
import 'package:arknights_story_player/story_player/ui/story_player.dart';
import 'package:arknights_story_player/story_player/ui/story_stage.dart';
import 'package:material_ui/material_ui.dart';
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

  test('resolveInheritedStageObjects 统一推导继承并遵守清场语义', () {
    final project = EditorProject.create('继承真源').copyWith(
      scenes: [
        EditorScene('第一幕', [
          StoryBeat('分镜 1', [
            const EditCommand('background', {'image': 'bg_a'}),
            const EditCommand('charslot', {'slot': 'l', 'name': 'char_a'}),
            const EditCommand('subtitle', {'text': '前序字幕', 'x': '100', 'y': '100'}),
          ]),
          StoryBeat('分镜 2', [
            const EditCommand('charslot', {}), // 清空全部立绘槽位
          ]),
          StoryBeat('分镜 3', [
            const EditCommand('dialogue', {'name': '阿米娅', 'text': '继续'}),
          ]),
        ]),
        EditorScene('第二幕', [
          StoryBeat('分镜 1', [
            const EditCommand('subtitle', {'text': ''}), // 清除字幕
          ]),
          StoryBeat('分镜 2', [
            const EditCommand('dialogue', {'name': '阿米娅', 'text': '跨幕'}),
          ]),
        ]),
      ],
    );

    final beat2 = resolveInheritedStageObjects(project, 0, 1);
    expect(beat2.map((e) => e.tag).toSet(), {'background', 'charslot', 'subtitle'});
    expect(beat2.firstWhere((e) => e.tag == 'background').sourceBeat, 0);

    // 分镜 2 执行 charslot 清场后，分镜 3 不再继承立绘，但仍保留背景和字幕。
    final beat3 = resolveInheritedStageObjects(project, 0, 2);
    expect(beat3.map((e) => e.tag).toSet(), {'background', 'subtitle'});

    // 第二幕分镜 1 清除字幕后，第二幕分镜 2 仅保留跨幕继承的背景。
    final scene2Beat2 = resolveInheritedStageObjects(project, 1, 1);
    expect(scene2Beat2.map((e) => e.tag).toList(), ['background']);
    expect(scene2Beat2.single.sourceScene, 0);
    expect(scene2Beat2.single.sourceBeat, 0);
  });

  test('scanPrecedingDecisions 与 computeSkippedBeatCommands 精确反映分支门控', () {
    final project = EditorProject.create('分支预览').copyWith(
      scenes: [
        EditorScene('第一幕', [
          StoryBeat('选择', [
            const EditCommand('dialogue', {'name': '阿米娅', 'text': '你要走哪条路？'}),
            const EditCommand('decision', {
              'options': '左路;&禁用;右路',
              'values': '1;2;3',
            }),
          ]),
          StoryBeat('分支结果', [
            const EditCommand('predicate', {'references': '1'}),
            const EditCommand('dialogue', {'name': '阿米娅', 'text': '左路台词'}),
            const EditCommand('predicate', {'references': '3'}),
            const EditCommand('dialogue', {'name': '陈', 'text': '右路台词'}),
            const EditCommand('predicate', {'references': '1;3'}),
            const EditCommand('dialogue', {'name': '凯尔希', 'text': '汇合台词'}),
          ]),
        ]),
      ],
    );
    final compiled = project.compile();
    final decisions = scanPrecedingDecisions(project, compiled, 0, 1);
    expect(decisions, hasLength(1));
    expect(decisions.single.commandIndex, 1);
    expect(decisions.single.prompt, '你要走哪条路？');
    expect(decisions.single.options.map((o) => (o.label, o.value, o.disabled)), [
      ('左路', '1', false),
      ('禁用', '2', true),
      ('右路', '3', false),
    ]);

    // 默认选第一项（左路=1）：跳过索引 3（右路台词）。
    expect(computeSkippedBeatCommands(compiled, 0, 1, const {}), {3});
    // 切换到右路=3：跳过索引 1（左路台词）。
    expect(computeSkippedBeatCommands(compiled, 0, 1, {1: '3'}), {1});
    // 选中禁用项=2 时回退到第一项未禁用选项（左路=1）。
    expect(computeSkippedBeatCommands(compiled, 0, 1, {1: '2'}), {3});
  });

  test('prepare 透传 PlaybackSettings 且引擎支持 choiceOverrides 与单条试放', () async {
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((request) async => http.Response('{}', 200)),
    );
    addTearDown(store.close);
    final resources = EditorPreviewResources(store);
    addTearDown(resources.dispose);
    final project = EditorProject.create('设置与试放').copyWith(
      scenes: [
        EditorScene('第一幕', [
          StoryBeat('分支', [
            const EditCommand('decision', {'options': '甲;乙', 'values': '1;2'}),
            const EditCommand('predicate', {'references': '1'}),
            const EditCommand('dialogue', {'name': '阿米娅', 'text': '你好，{@nickname}'}),
            const EditCommand('predicate', {'references': '2'}),
            const EditCommand('dialogue', {'name': '陈', 'text': '这边，{@nickname}'}),
            const EditCommand('blocker', {'a': '0.8', 'fadetime': '0.5'}),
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
      settings: const PlaybackSettings(doctorName: '林博士', typingMs: 25),
      active: () => true,
    );
    addTearDown(prepared.dispose);

    expect(
      await prepared.engine.rebuildBefore(
        5,
        revealText: true,
        choiceOverrides: const {0: '2'},
      ),
      isTrue,
    );
    expect(prepared.engine.state.speaker, '陈');
    expect(prepared.engine.state.text, '这边，林博士');
    expect(prepared.engine.skippedIndices, contains(2));

    // 单条试放 blocker（不走 _rebuilding 跳过分支）应激活动画并可立即终止。
    await prepared.engine.executeSingleForPreview(5);
    expect(prepared.engine.hasActivePreviewMotion, isTrue);
    expect(prepared.engine.hasActiveTicker, isTrue);
    prepared.engine.stopPreviewMotion();
    expect(prepared.engine.hasActivePreviewMotion, isFalse);
  });

  test('isDynamicPreviewCommand 与 estimateMicroPlayDuration 覆盖动态指令', () {
    expect(
      isDynamicPreviewCommand(const EditCommand('effect', {'name': 'fx'})),
      isTrue,
    );
    expect(
      isDynamicPreviewCommand(
        const EditCommand('camerashake', {'duration': '0.5'}),
      ),
      isTrue,
    );
    expect(
      isDynamicPreviewCommand(
        const EditCommand('camerashake', {'stop': 'true'}),
      ),
      isFalse,
    );
    expect(
      isDynamicPreviewCommand(const EditCommand('dialogue', {'text': 'Hi'})),
      isFalse,
    );
    expect(
      estimateMicroPlayDuration(const EditCommand('bgeffect', {'name': 'fx'})),
      const Duration(seconds: 3),
    );
    expect(
      estimateMicroPlayDuration(
        const EditCommand('backgroundtween', {'duration': '1.0', 'loop': 'true'}),
      ),
      const Duration(seconds: 3),
    );
  });

  testWidgets(
    'prepareEditorPlayback 与 StoryPlayer 可直接播放本地上传立绘、非 png 图片与音频',
    (tester) async {
      late EditorAsset portrait;
      late EditorAsset bg;
      late EditorAsset bgm;
      late ({PreparedStory story, EditorAudioFiles audioFiles}) prepared;
      final requests = <Uri>[];
      final store = AssetStore(
        cache: MemoryCache(),
        client: MockClient((request) async {
          requests.add(request.url);
          return http.Response('unexpected request', 500);
        }),
      );
      addTearDown(store.close);

      await tester.runAsync(() async {
        final png = Uint8List.sublistView(
          await rootBundle.load('assets/images/slide_mask.png'),
        );
        portrait = EditorAsset.create(
          '博士_开心_透明.png',
          png,
          width: 100,
          height: 100,
        );
        // 用另一份合法图像字节以 .jpg 扩展名入库，避免哈希冲突，并验证 StoryPlayer._prepare 不再只解码 .png。
        final bgBytes = Uint8List.sublistView(
          await rootBundle.load('assets/images/prts_ui/icon_back.png'),
        );
        bg = EditorAsset.create('custom_bg.jpg', bgBytes, width: 100, height: 100);
        final audioBytes = Uint8List.fromList([0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00]);
        bgm = EditorAsset.create('custom_bgm.mp3', audioBytes);
        final project = EditorProject.create('自定义素材播放').copyWith(
          assets: {
            portrait.key: portrait,
            bg.key: bg,
            bgm.key: bgm,
          },
          scenes: [
            EditorScene('第一幕', [
              StoryBeat('分镜 1', [
                EditCommand('background', {'image': bg.key, 'fadetime': '0'}),
                EditCommand('playmusic', {'key': bgm.key}),
                EditCommand('charslot', {'name': portrait.key, 'slot': 'l'}),
                const EditCommand('dialogue', {'name': '博士', 'text': '你好'}),
              ]),
            ]),
          ],
        );

        prepared = await prepareEditorPlayback(project, store);
        final resolvedAudio = await prepared.story.audioResolver!(bgm.uri);
        expect(resolvedAudio.scheme, 'file');
      });
      addTearDown(() async => prepared.audioFiles.dispose());

      expect(requests, isEmpty);
      expect(prepared.story.warnings, isEmpty);
      expect(prepared.story.localBytes[portrait.uri], isNotNull);
      expect(prepared.story.localBytes[bg.uri], isNotNull);
      expect(prepared.story.localBytes[bgm.uri], isNotNull);
      expect(prepared.story.catalog.character(portrait.key), isNotNull);
      expect(store.peek(portrait.uri), isNull);

      await tester.runAsync(() async {
        await tester.pumpWidget(
          MaterialApp(
            home: StoryPlayer(story: prepared.story, audio: SilentStoryAudio()),
          ),
        );
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (find.text('开始播放').evaluate().isEmpty &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
      expect(find.text('开始播放'), findsOneWidget);
      await tester.tap(find.text('开始播放'));
      await tester.pump();
      final stage = tester.widget<StoryStage>(find.byType(StoryStage));
      expect(stage.textures.containsKey(portrait.uri), isTrue);
      expect(stage.textures.containsKey(bg.uri), isTrue);
      expect(stage.engine.warnings, isEmpty);
    },
  );

  test('prepareEditorPlayback 混用本地立绘与 PRTS 背景时只预加载远端资源', () async {
    final png = Uint8List.sublistView(
      await rootBundle.load('assets/images/slide_mask.png'),
    );
    final portrait = EditorAsset.create(
      'custom.png',
      png,
      width: 64,
      height: 64,
    );
    final remoteBg = Uri.parse(
      'https://torappu.prts.wiki/assets/avg/background/bg_rhodes.png',
    );
    final requests = <Uri>[];
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((request) async {
        requests.add(request.url);
        if (request.url == remoteBg) {
          return http.Response.bytes(png, 200);
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(store.close);
    final project = EditorProject.create('混合素材').copyWith(
      assets: {portrait.key: portrait},
      scenes: [
        EditorScene('第一幕', [
          StoryBeat('分镜 1', [
            const EditCommand('background', {
              'image': 'bg_rhodes',
              'fadetime': '0',
            }),
            EditCommand('charslot', {'name': portrait.key, 'slot': 'l'}),
          ]),
        ]),
      ],
    );
    final prepared = await prepareEditorPlayback(
      project,
      store,
      loadCatalog: () async => MediaCatalog(
        variables: const {},
        characters: const {},
        backgroundPpu: const {},
      ),
    );
    addTearDown(prepared.audioFiles.dispose);

    expect(requests, [remoteBg]);
    expect(prepared.story.warnings, isEmpty);
    expect(prepared.story.localBytes[portrait.uri], isNotNull);
    expect(store.peek(remoteBg), isNotNull);
    expect(store.peek(portrait.uri), isNull);
  });
}

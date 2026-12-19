import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/panels/editor_materials.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/editor_storage_fake.dart';
import '../helpers/memory_cache.dart';

// 此处只测试模拟的分页和两条背景，不能让随包全量目录改变它们所在的页码。
class _OnlineOnlyBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async => throw StateError('无随包目录');
}

void main() {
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

  testWidgets('素材选择器按分类筛选并显示中文名与规范键', (tester) async {
    final store = AssetStore(
      cache: MemoryCache(),
      client: MockClient((request) async {
        if (request.url.path.endsWith('story_variables.json')) {
          return http.Response('{}', 200);
        }
        if (request.url.path.endsWith('character.json')) {
          return http.Response('{}', 200);
        }
        if (request.url.path.endsWith('background.json')) {
          return http.Response(
            jsonEncode({'bg_corridor': 1, 'bg_lungmen_n': 1}),
            200,
          );
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(store.close);
    final resources = EditorPreviewResources(
      store,
      bundle: _OnlineOnlyBundle(),
      materialIndex: Future.value(
        EditorMaterialIndex(
          data: const EditorMaterialIndexData(
            backgrounds: {
              'bg_corridor': MaterialMetadata(
                label: '罗德岛走廊',
                category: '室内·建筑',
              ),
              'bg_lungmen_n': MaterialMetadata(
                label: '龙门夜景街角',
                category: '城邦·街景',
              ),
            },
          ),
        ),
      ),
    );
    addTearDown(resources.dispose);
    (String, EditorAsset?)? selected;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                selected = await showDialog<(String, EditorAsset?)>(
                  context: context,
                  builder: (_) => EditorMaterialPicker(
                    field: const EditorField('bg', '背景', FieldType.background),
                    current: '',
                    resources: resources,
                    assets: const {},
                    storage: EditorStorageFake(),
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('罗德岛走廊'), findsOneWidget);
    expect(find.text('bg_corridor'), findsOneWidget);
    expect(find.text('龙门夜景街角'), findsOneWidget);
    await tester.tap(find.widgetWithText(AkChip, '城邦·街景'));
    await tester.pump();
    expect(find.text('龙门夜景街角'), findsOneWidget);
    expect(find.text('罗德岛走廊'), findsNothing);
    await tester.tap(find.text('龙门夜景街角'));
    await tester.pumpAndSettle();
    expect(selected?.$1, 'bg_lungmen_n');

    await tester.pumpWidget(const SizedBox.shrink());
  });

  group('素材引用与批量替换', () {
    EditorProject sample() => EditorProject(
      id: '44444444444444444444444444444444',
      title: '批量替换测试',
      scenes: [
        EditorScene('第一幕', [
          StoryBeat('分镜一', [
            EditCommand('background', {'image': 'bg_1_night'}),
            EditCommand('playmusic', {'key': 'm_bat_1'}),
            EditCommand('charslot', {'name': 'char_002_ace#2\$1', 'slot': 'm'}),
          ]),
          StoryBeat('分镜二', [
            EditCommand('background', {'image': 'bg_1_night', 'fadetime': '1'}),
            EditCommand('charslot', {'name': 'char_002_ace#3\$2'}),
          ]),
        ]),
      ],
    );

    test('referencedMaterials 汇总素材类型与引用次数', () {
      final references = sample().referencedMaterials();
      final byKey = {for (final item in references) item.key: item};
      expect(byKey.keys, containsAll(['bg_1_night', 'm_bat_1']));
      expect(byKey['bg_1_night']!.type, FieldType.background);
      expect(byKey['bg_1_night']!.commandCount, 2);
      expect(byKey['bg_1_night']!.beatCount, 2);
      expect(byKey['bg_1_night']!.sceneCount, 1);
      expect(byKey['m_bat_1']!.type, FieldType.music);
      expect(byKey['m_bat_1']!.commandCount, 1);
      expect(
        references.where((item) => item.type == FieldType.character).length,
        2,
      );
    });

    test('previewMaterialReplace 只改目标素材并统计影响范围', () {
      final preview = sample().previewMaterialReplace(
        from: 'bg_1_night',
        to: 'bg_2_dawn',
      );
      expect(preview.commandCount, 2);
      expect(preview.beatCount, 2);
      expect(preview.sceneCount, 1);
      final replaced = sample().applyMaterialReplace(preview);
      final first = replaced.scenes.first.beats.first.commands.first;
      expect(first.value('image'), 'bg_2_dawn');
      // 其他参数与其它指令保持原样
      expect(
        replaced.scenes.first.beats.last.commands.first.value('fadetime'),
        '1',
      );
      expect(
        replaced.scenes.first.beats.first.commands[1].value('key'),
        'm_bat_1',
      );
    });

    test('立绘按基础键替换时保留差分，缺差分回落默认表情', () {
      final known = {
        'char_1001_amiya2#2\$1',
        'char_1001_amiya2#3\$9',
        'char_002_ace',
      };
      final preview = sample().previewMaterialReplace(
        from: 'char_002_ace',
        to: 'char_1001_amiya2',
        characterBase: true,
        knownCharacters: known,
      );
      expect(preview.commandCount, 2);
      final replaced = sample().applyMaterialReplace(preview);
      final names = [
        for (final beat in replaced.scenes.first.beats)
          for (final command in beat.commands)
            if (command.tag == 'charslot') command.value('name'),
      ];
      expect(names, ['char_1001_amiya2#2\$1', 'char_1001_amiya2']);
    });

    test('applyMaterialReplace 可同时替换素材表', () {
      final asset = EditorAsset.create('bg_2_dawn.mp3', Uint8List(4));
      final replaced = sample().applyMaterialReplace(
        sample().previewMaterialReplace(from: 'bg_1_night', to: asset.key),
        assets: {asset.key: asset},
      );
      expect(replaced.assets[asset.key]?.name, 'bg_2_dawn.mp3');
    });

    test('recentMaterials 向后兼容：旧草稿缺省为空列表', () async {
      final legacy = sample();
      expect(legacy.recentMaterials, isEmpty);
      final restored = await EditorProject.decodeDraft(
        legacy.encodeDraft(),
        (_) async => null,
      );
      expect(restored.recentMaterials, isEmpty);

      final withRecent = legacy.copyWith(recentMaterials: const ['m_bat_1']);
      final encoded = jsonDecode(utf8.decode(withRecent.encodeDraft())) as Map;
      expect(encoded['recentMaterials'], ['m_bat_1']);
      final again = await EditorProject.decodeDraft(
        withRecent.encodeDraft(),
        (_) async => null,
      );
      expect(again.recentMaterials, ['m_bat_1']);
    });
  });
}

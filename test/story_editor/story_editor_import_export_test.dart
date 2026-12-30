import 'dart:convert';
import 'dart:typed_data';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/panels/editor_import.dart';
import 'package:arknights_story_player/story_editor/platform/editor_export_name.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/story_editor_page.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/editor_storage_fake.dart';
import '../helpers/story_editor_fixtures.dart';

void main() {
  testWidgets('粘贴脚本实时预览，支持按段与按句切换并创建作品', (tester) async {
    EditorProject? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showDialog<EditorProject>(
                  context: context,
                  builder: (_) =>
                      EditorScriptImportDialog(pickFile: () async => null),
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
    await tester.enterText(find.widgetWithText(AkInput, '作品标题'), '测试导入');
    await tester.enterText(
      find.widgetWithText(AkInput, '剧本文本'),
      '[background(image="bg_corridor")]\n[name="阿米娅"]你好\n[custom(value="x")]\n',
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.textContaining('识别到 3 条指令'), findsOneWidget);
    expect(find.textContaining('1 幕 / 1 个分镜'), findsOneWidget);
    expect(find.textContaining('1 条高级指令保留原文'), findsOneWidget);
    expect(find.text('Raw 高级指令 1 条'), findsOneWidget);
    expect(find.byKey(const Key('import-structure-preview')), findsOneWidget);

    // 切换到「按句精细」后立即重新拆镜预览。
    await tester.tap(find.byKey(const Key('import-split-sentence')));
    await tester.pumpAndSettle();
    expect(find.textContaining('1 幕 / 2 个分镜'), findsOneWidget);

    final create = tester.widget<AkButton>(
      find.widgetWithText(AkButton, '创建作品'),
    );
    expect(create.onPressed, isNotNull);
    await tester.tap(find.text('创建作品'));
    await tester.pumpAndSettle();
    expect(result?.title, '测试导入');
    expect(result?.scenes.expand((s) => s.beats).length, 2);
    expect(result?.compile().script.commands.map((command) => command.tag), [
      'background',
      'dialogue',
      'custom',
    ]);
  });

  testWidgets('导入预览显示中文场景名并仅展开前 3 幕', (tester) async {
    final index = EditorMaterialIndex(
      data: const EditorMaterialIndexData(
        backgrounds: {
          'bg_a': MaterialMetadata(label: '罗德岛舰桥', category: '室内·建筑'),
          'bg_b': MaterialMetadata(label: '龙门街区', category: '城邦·街景'),
          'bg_c': MaterialMetadata(label: '切尔诺伯格', category: '废墟·战场'),
          'bg_d': MaterialMetadata(label: '卡兹戴尔', category: '城邦·街景'),
        },
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                await showDialog<EditorProject>(
                  context: context,
                  builder: (_) => EditorScriptImportDialog(
                    pickFile: () async => null,
                    materialIndex: index,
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
    await tester.enterText(
      find.widgetWithText(AkInput, '剧本文本'),
      [
        '[background(image="bg_a")]',
        '[name="阿米娅"]第一幕台词',
        '[blocker(a=1)]',
        '[background(image="bg_b")]',
        '[name="陈"]第二幕台词',
        '[blocker(a=1)]',
        '[background(image="bg_c")]',
        '[name="凯尔希"]第三幕台词',
        '[blocker(a=1)]',
        '[background(image="bg_d")]',
        '[name="特蕾西娅"]第四幕台词',
      ].join('\n'),
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.text('结构预览（前 3 幕）'), findsOneWidget);
    expect(find.textContaining('第 1 幕 · 罗德岛舰桥'), findsOneWidget);
    expect(find.textContaining('第 2 幕 · 龙门街区'), findsOneWidget);
    expect(find.textContaining('第 3 幕 · 切尔诺伯格'), findsOneWidget);
    expect(find.textContaining('第 4 幕 · 卡兹戴尔'), findsNothing);
    expect(find.text('……另有 1 幕未展开'), findsOneWidget);
  });

  testWidgets('解析错误会阻止创建，txt 文件按 UTF-8 导入', (tester) async {
    final bytes = Uint8List.fromList(utf8.encode('[name="阿米娅"]文件台词'));
    EditorProject? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showDialog<EditorProject>(
                  context: context,
                  builder: (_) =>
                      EditorScriptImportDialog(pickFile: () async => bytes),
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
    await tester.enterText(find.widgetWithText(AkInput, '作品标题'), '文件导入');
    await tester.enterText(
      find.widgetWithText(AkInput, '剧本文本'),
      '[dialogue(text=',
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.textContaining('第 1 行指令缺少 ]'), findsOneWidget);
    expect(
      tester
          .widget<AkButton>(find.widgetWithText(AkButton, '创建作品'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('选择 .txt 文件'));
    await tester.pumpAndSettle();
    expect(find.textContaining('识别到 1 条指令'), findsOneWidget);
    expect(
      tester
          .widget<AkInput>(find.widgetWithText(AkInput, '剧本文本'))
          .controller!
          .text,
      '[name="阿米娅"]文件台词',
    );
    await tester.tap(find.text('创建作品'));
    await tester.pumpAndSettle();
    expect(result?.title, '文件导入');
  });


  group('台本 TXT / CSV / SRT 导出', () {
    test('台本 TXT / CSV / SRT 导出内容准确', () {
      final project = phase2SampleProject();
      final txt = exportScriptTxt(project);
      final csv = exportScriptCsv(project);
      final srt = exportScriptSrt(project);

      expect(txt, contains('第二期测试作品'));
      expect(txt, contains('阿米娅：博士，天快亮了。'));
      expect(txt, contains('可露希尔：我来接管雷达！'));

      expect(csv.startsWith('\uFEFF'), isTrue);
      expect(csv, contains('幕,分镜,序号,类型,说话人,台词'));
      expect(csv, contains('阿米娅'));

      expect(srt, contains('1\n00:00:00,000 --> '));
      expect(srt, contains('阿米娅：博士，天快亮了。'));
      expect(srt, contains('博士：终于到了。'));
    });

    test('SRT 边界：空文本不生成条目，非空条目时长恒为正且不重叠', () {
      final project = EditorProject(
        id: '4444444444444444444444444444444',
        title: 'SRT 边界作品',
        updatedAt: DateTime.utc(2026, 11, 26, 12, 0),
        scenes: [
          EditorScene('第一幕', [
            StoryBeat('分镜一', [
              // 空对白与纯空白字幕：不应生成条目，但按估算推进 cursor。
              EditCommand('dialogue', {'name': '阿米娅', 'text': ''}),
              EditCommand('subtitle', {'text': '   '}),
              EditCommand('dialogue', {'name': '陈', 'text': '嗯'}),
              // 估时为 0 的指令：不生成条目，也不应造成后续条目零时长或重叠。
              EditCommand('blocker', {
                'a': '0.5',
                'r': '0',
                'g': '0',
                'b': '0',
                'fadetime': '0',
              }),
              EditCommand('subtitle', {'text': '好'}),
              // 超长字幕：取 6 秒估算上限。
              EditCommand('subtitle', {'text': '长' * 100}),
            ]),
          ]),
        ],
      );

      final srt = exportScriptSrt(project);
      final blocks = srt.trim().split('\n\n');
      expect(blocks, hasLength(3));
      // 空文本对白/纯空白字幕未生成任何条目。
      expect(srt, isNot(contains('阿米娅')));

      final pattern = RegExp(
        r'(\d{2}):(\d{2}):(\d{2}),(\d{3}) --> (\d{2}):(\d{2}):(\d{2}),(\d{3})',
      );
      int msAt(int h, int m, int s, int ms) =>
          ((h * 60 + m) * 60 + s) * 1000 + ms;
      final entries = <(int, int)>[];
      for (final block in blocks) {
        final lines = block.split('\n');
        expect(lines[0], matches(RegExp(r'^\d+$')));
        final m = pattern.firstMatch(lines[1]);
        expect(m, isNotNull, reason: lines[1]);
        entries.add((
          msAt(
            int.parse(m!.group(1)!),
            int.parse(m.group(2)!),
            int.parse(m.group(3)!),
            int.parse(m.group(4)!),
          ),
          msAt(
            int.parse(m.group(5)!),
            int.parse(m.group(6)!),
            int.parse(m.group(7)!),
            int.parse(m.group(8)!),
          ),
        ));
      }

      // 非空对白/字幕估算均有正数下限，不存在零时长条目。
      for (final (start, end) in entries) {
        expect(end - start, greaterThan(1500));
      }
      // 相邻条目时间轴不重叠（穿插零估时指令也不受影响）。
      for (var i = 1; i < entries.length; i++) {
        expect(entries[i].$1, greaterThanOrEqualTo(entries[i - 1].$2));
      }
      // 单字对白/字幕取下限、超长字幕取 6 秒上限。
      expect(entries[0].$2 - entries[0].$1, 1680);
      expect(entries[1].$2 - entries[1].$1, 1580);
      expect(entries[2].$2 - entries[2].$1, 6000);
    });
  });

  test('导出文件名追加本地时间戳，避免同名覆盖', () {
    final name = editorExportFileName(
      '第二期/测试作品',
      'json',
      DateTime(2026, 12, 19, 21, 5),
    );
    expect(name, '第二期_测试作品_20261219-2105.json');
  });

  testWidgets('导出菜单按发布分享与数据格式分组（P2 S-08）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = EditorStorageFake();
    final project = EditorProject.create('导出菜单作品');
    storage.projects[project.id] = project;
    final store = AssetStore();
    addTearDown(store.close);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StoryEditorPage(storage: storage, store: store),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('导出菜单作品'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('作品操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导出…'));
    await tester.pumpAndSettle();

    expect(find.text('发布与分享'), findsOneWidget);
    expect(find.text('导出阅读台本（.txt）'), findsOneWidget);
    expect(find.text('纯对白文稿，适合阅读与校对'), findsOneWidget);
    expect(find.text('数据与高级格式'), findsOneWidget);
    expect(find.text('导出指令源码（.txt）'), findsOneWidget);
    expect(find.text('原版引擎指令格式，用于重新导入编辑器'), findsOneWidget);
    expect(find.text('导出台本 TXT'), findsNothing);
    expect(find.text('导出纯脚本'), findsNothing);
  });
}

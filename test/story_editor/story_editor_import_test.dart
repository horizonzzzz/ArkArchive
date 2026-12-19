import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/panels/editor_import.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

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
}

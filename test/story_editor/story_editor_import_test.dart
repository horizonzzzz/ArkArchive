import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/panels/editor_import.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

void main() {
  testWidgets('粘贴脚本实时预览，标题确认后创建作品', (tester) async {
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
    expect(find.textContaining('1 条高级指令保留原文'), findsOneWidget);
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

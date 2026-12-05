import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

import '../helpers/story_editor_fixtures.dart';

EditorProject _stageProject() => EditorProject.create('播放头验证').copyWith(
  scenes: const [
    EditorScene('第一幕', [
      StoryBeat('分镜 1', [
        EditCommand('subtitle', {'text': '序章', 'x': '100', 'y': '100'}),
        EditCommand('dialogue', {'name': '阿米娅', 'text': '第一句台词'}),
        EditCommand('subtitle', {'text': '终章', 'x': '100', 'y': '200'}),
        EditCommand('dialogue', {'name': '陈', 'text': '第二句台词'}),
      ]),
    ]),
  ],
);

void main() {
  group('剧本台对白表格与连续对白', () {
    testWidgets('Ctrl+Enter 在台词输入框追加并聚焦下一句', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());
      await tester.tap(find.text('对白：保持冷静，注意航线。'));
      await tester.pumpAndSettle();
      final fields = find.byType(TextFormField);
      await tester.tap(fields.last);
      await tester.enterText(fields.last, '保持冷静，准备出发。');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));

      final commands =
          storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands[2].value('text'), '保持冷静，准备出发。');
      expect(commands[3].tag, 'dialogue');
      expect(commands[3].value('name'), '凯尔希');
    });

    testWidgets('连续对白快捷入口插入下一句并继承说话人', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());
      await tester.tap(find.text('对白：保持冷静，注意航线。'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('continue-dialogue')));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();

      final commands =
          storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands, hasLength(6));
      expect(commands[3].tag, 'dialogue');
      expect(commands[3].value('name'), '凯尔希');
      expect(commands[3].value('text'), isEmpty);
      expect(find.byType(TextFormField), findsWidgets);
    });

    testWidgets('剧本台粘贴多行对白批量追加并继承说话人', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());
      await tester.tap(find.text('剧本台'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('script-paste-dialogues')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('script-dialogue-paste-input')),
        '阿米娅：先走一步\n：注意前方\n陈:收到:继续\n继续前进',
      );
      await tester.tap(
        find.byKey(const ValueKey('script-dialogue-paste-confirm')),
      );
      await tester.pumpAndSettle();

      await tester.pump(const Duration(milliseconds: 600));

      final beats = storage.projects.values.single.scenes[0].beats;
      expect(beats, hasLength(6));
      expect(beats[2].commands.single.value('name'), '阿米娅');
      expect(beats[2].commands.single.value('text'), '先走一步');
      expect(beats[3].commands.single.value('name'), '阿米娅');
      expect(beats[3].commands.single.value('text'), '注意前方');
      expect(beats[4].commands.single.value('name'), '陈');
      expect(beats[4].commands.single.value('text'), '收到:继续');
      expect(beats[5].commands.single.value('name'), '陈');
      expect(beats[5].commands.single.value('text'), '继续前进');
    });

    testWidgets('剧本台搜索、仅当前幕、行内改台词、批量替换说话人与导出 SRT', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());

      await tester.tap(find.text('剧本台'));
      await tester.pumpAndSettle();

      // 搜索过滤
      await tester.enterText(find.byKey(const ValueKey('script-search')), '雷达');
      await tester.pumpAndSettle();
      expect(find.textContaining('已选 0 / 1 条'), findsOneWidget);

      // 搜索不存在内容出现空态文案
      await tester.enterText(
        find.byKey(const ValueKey('script-search')),
        '完全不存在的文本',
      );
      await tester.pumpAndSettle();
      expect(find.text('没有匹配的台词'), findsOneWidget);

      // 清空搜索，全选并批量替换说话人
      await tester.enterText(find.byKey(const ValueKey('script-search')), '');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('script-select-all')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('script-batch-speaker')),
        '全员广播',
      );
      await tester.tap(find.byKey(const ValueKey('script-batch-apply')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));

      final rows = collectScriptRows(storage.projects.values.single)
          .where((r) => r.isDialogue)
          .toList();
      expect(rows.every((r) => r.speaker == '全员广播'), isTrue);

      final beforeAppend = storage.projects.values.single.beatCount;
      await tester.ensureVisible(
        find.byKey(const ValueKey('script-append-dialogue')),
      );
      await tester.tap(find.byKey(const ValueKey('script-append-dialogue')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 500));
      expect(storage.projects.values.single.beatCount, beforeAppend + 1);
      expect(
        collectScriptRows(storage.projects.values.single).last.speaker,
        '全员广播',
      );

      // 导出 SRT 验证字节输出
      await tester.tap(find.text('导出台本'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('导出字幕 (.srt)'));
      await tester.pumpAndSettle();
      expect(storage.exported, hasLength(1));
      expect(storage.exported.single.$2, 'srt');
      expect(utf8.decode(storage.exported.single.$3), contains('全员广播'));
    });

    testWidgets('剧本台逐行缓存输入，确认后提交', (tester) async {
      final storage = await pumpStoryEditor(tester, _stageProject());
      await tester.tap(find.text('剧本台').last);
      await tester.pumpAndSettle();
      final cells = find.byWidgetPredicate((widget) {
        return switch (widget.key) {
          ValueKey(value: ('script-cell', String _, false)) => true,
          _ => false,
        };
      });
      expect(find.byType(TextFormField), findsNothing);
      await tester.tap(cells.last);
      await tester.pumpAndSettle();
      expect(find.byType(TextFormField), findsOneWidget);
      final lastField = find.byType(TextFormField).last;
      await tester.enterText(lastField, '已提交台词');
      expect(
        storage.projects.values.single.compile().script.commands.any(
          (command) => command.text == '已提交台词',
        ),
        isFalse,
      );

      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        storage.projects.values.single.compile().script.commands.any(
          (command) => command.text == '已提交台词',
        ),
        isTrue,
      );

      await tester.tap(cells.last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '切换后保留台词');
      await tester.tap(find.text('演出台').last);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(
        storage.projects.values.single.compile().script.commands.last.text,
        '切换后保留台词',
      );
    });
  });
}

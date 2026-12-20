import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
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

EditorProject _branchAndMultiSceneProject() =>
    EditorProject.create('分支与查找替换验证').copyWith(
      scenes: const [
        EditorScene('第一幕', [
          StoryBeat('分镜 A', [
            EditCommand('label', {'name': 'intro_start'}),
            EditCommand('dialogue', {'name': '阿米娅', 'text': '博士，请检查雷达。'}),
            EditCommand('decision', {'options': '出发;留守', 'values': '1;2'}),
            EditCommand('predicate', {'references': '1'}),
            EditCommand('dialogue', {'name': '陈', 'text': '立刻出发，注意雷达。'}),
            EditCommand('predicate', {'references': '2'}),
            EditCommand('dialogue', {'name': '凯尔希', 'text': '留守甲板。'}),
            EditCommand('predicate', {'references': ''}),
          ]),
        ]),
        EditorScene('第二幕', [
          StoryBeat('分镜 B', [
            EditCommand('dialogue', {'name': '阿米娅', 'text': '第二幕雷达信号稳定。'}),
            EditCommand('dialogue', {'name': '雷达员', 'text': '收到报告。'}),
          ]),
        ]),
      ],
    );

/// 两幕共 82 行对白，整表超过逐屏渲染阈值，并让全部行都命中同一关键词。
EditorProject _longCrossSceneProject() {
  EditorScene scene(String title, int start, int count) => EditorScene(title, [
    StoryBeat('分镜', [
      for (var i = 0; i < count; i++)
        EditCommand('dialogue', {
          'name': '阿米娅',
          'text': '第 ${start + i} 句信号台词',
        }),
    ]),
  ]);
  return EditorProject.create('长列表查找替换验证')
      .copyWith(scenes: [scene('第一幕', 1, 80), scene('第二幕', 81, 2)]);
}

void main() {
  group('剧本台纯函数与数据结构（L-04）', () {
    test('collectScriptTableEntries 纳入结构提示行并保持 collectScriptRows 兼容', () {
      final project = _branchAndMultiSceneProject();
      final rows = collectScriptRows(project);
      expect(rows, hasLength(5));

      final entries = collectScriptTableEntries(project);
      expect(
        entries.where((e) => e.kind == ScriptTableEntryKind.beatBreak),
        hasLength(2),
      );
      expect(
        entries
            .singleWhere((e) => e.kind == ScriptTableEntryKind.label)
            .summary,
        '跳转标签：intro_start',
      );
      expect(
        entries
            .singleWhere((e) => e.kind == ScriptTableEntryKind.decision)
            .summary,
        '分支选项：出发 / 留守',
      );
      final predicates = entries
          .where((e) => e.kind == ScriptTableEntryKind.predicate)
          .toList();
      expect(predicates, hasLength(3));
      expect(predicates[0].summary, '分支条件：选项 1（出发）');
      expect(predicates[1].summary, '分支条件：选项 2（留守）');
      expect(predicates[2].summary, '分支汇合');
    });

    test('findScriptMatches 与 applyScriptReplaceAll 支持作用域与字段过滤', () {
      final project = _branchAndMultiSceneProject();

      final allHits = findScriptMatches(
        project,
        '雷达',
        scope: ScriptReplaceScope.project,
        field: ScriptReplaceField.all,
      );
      expect(allHits, hasLength(4));

      final scene0Hits = findScriptMatches(
        project,
        '雷达',
        scope: ScriptReplaceScope.currentScene,
        field: ScriptReplaceField.text,
        sceneIndex: 0,
      );
      expect(scene0Hits, hasLength(2));

      final speakerHits = findScriptMatches(
        project,
        '雷达',
        scope: ScriptReplaceScope.project,
        field: ScriptReplaceField.speaker,
      );
      expect(speakerHits, hasLength(1));
      expect(speakerHits.single.inSpeaker, isTrue);

      final replaced = applyScriptReplaceAll(
        project,
        '雷达',
        '声呐',
        scope: ScriptReplaceScope.project,
        field: ScriptReplaceField.text,
      );
      expect(replaced.replacedCount, 3);
      expect(replaced.affectedRows, 3);
      expect(replaced.previewSamples, hasLength(3));
      expect(collectScriptRows(replaced.project).last.speaker, '雷达员');
    });

    test('parseScriptPaste 支持 4 种成镜策略并标记继承与异常行', () {
      const sample = '阿米娅：先走一步\n：注意前方\n陈：\n\n陈:收到:继续\n继续前进';

      final byBlank = parseScriptPaste(
        sample,
        mode: ScriptPasteSplitMode.blankLine,
      );
      expect(byBlank, hasLength(2));
      expect(byBlank[0].lines, hasLength(3));
      expect(byBlank[0].lines[1].inheritedSpeaker, isTrue);
      expect(byBlank[0].lines[1].resolvedSpeaker, '阿米娅');
      expect(byBlank[0].lines[2].isWarning, isTrue);
      expect(byBlank[1].lines[1].inheritedSpeaker, isTrue);
      expect(byBlank[1].lines[1].resolvedSpeaker, '陈');

      final byCurrent = parseScriptPaste(
        sample,
        mode: ScriptPasteSplitMode.currentBeat,
      );
      expect(byCurrent, hasLength(1));
      expect(byCurrent.single.lines, hasLength(5));

      final byN = parseScriptPaste(
        sample,
        mode: ScriptPasteSplitMode.everyNLines,
        linesPerBeat: 2,
      );
      expect(byN, hasLength(3));
      expect(byN[0].lines, hasLength(2));
      expect(byN[1].lines, hasLength(2));
      expect(byN[2].lines, hasLength(1));

      final byMarker = parseScriptPaste(
        '【甲板】\n阿米娅：准备起航\n【舰桥\n【终场】\n凯尔希：出发。',
        mode: ScriptPasteSplitMode.marker,
      );
      expect(byMarker, hasLength(2));
      expect(byMarker[0].title, '甲板');
      expect(byMarker[0].lines[1].isWarning, isTrue);
      expect(byMarker[1].title, '终场');
    });
  });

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

    testWidgets('剧本台粘贴多行对白实时预览、支持自动成镜与「仅看本次导入」', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());
      await tester.tap(find.text('剧本台'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('script-paste-dialogues')));
      await tester.pumpAndSettle();

      // 含空行分隔的两段对白、继承行与异常空台词行
      await tester.enterText(
        find.byKey(const ValueKey('script-dialogue-paste-input')),
        '阿米娅：先走一步\n：注意前方\n\n陈:收到:继续\n继续前进',
      );
      await tester.pumpAndSettle();

      expect(find.text('实时解析预览（4 句 · 2 个分镜）'), findsOneWidget);
      expect(find.text('继承 2 行'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('script-dialogue-paste-confirm')),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));

      final beats = storage.projects.values.single.scenes[0].beats;
      expect(beats, hasLength(4));
      expect(beats[2].commands, hasLength(2));
      expect(beats[2].commands[0].value('name'), '阿米娅');
      expect(beats[2].commands[0].value('text'), '先走一步');
      expect(beats[2].commands[1].value('name'), '阿米娅');
      expect(beats[2].commands[1].value('text'), '注意前方');
      expect(beats[3].commands, hasLength(2));
      expect(beats[3].commands[0].value('name'), '陈');
      expect(beats[3].commands[0].value('text'), '收到:继续');
      expect(beats[3].commands[1].value('name'), '陈');
      expect(beats[3].commands[1].value('text'), '继续前进');

      // 导入后不静默强制开启「仅当前幕」，而是在顶部展示导入提示条并可切换「仅看本次导入」
      expect(
        find.byKey(const ValueKey('script-import-banner')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('script-import-filter-btn')));
      await tester.pumpAndSettle();
      expect(find.textContaining('已选 0 / 4 条'), findsOneWidget);
    });

    testWidgets('剧本台查找与替换支持计数、预览批量替换与单步撤销', (tester) async {
      final storage = await pumpStoryEditor(
        tester,
        _branchAndMultiSceneProject(),
      );
      await tester.tap(find.text('剧本台'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('script-replace-toggle')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('script-search')), '雷达');
      await tester.enterText(
        find.byKey(const ValueKey('script-replace-input')),
        '声呐',
      );
      await tester.pumpAndSettle();

      expect(find.text('第 1 / 4 处'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('script-replace-next')));
      await tester.pumpAndSettle();
      expect(find.text('第 2 / 4 处'), findsOneWidget);

      // 切换字段为仅台词
      await tester.tap(find.byKey(const ValueKey('script-replace-field-text')));
      await tester.pumpAndSettle();
      expect(find.text('第 1 / 3 处'), findsOneWidget);

      // 预览并全部替换
      await tester.tap(
        find.byKey(const ValueKey('script-replace-all-preview')),
      );
      await tester.pumpAndSettle();
      expect(find.text('预览并全部替换'), findsWidgets);
      await tester.tap(
        find.byKey(const ValueKey('script-replace-all-confirm')),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));

      final afterRows = collectScriptRows(storage.projects.values.single);
      expect(afterRows.where((r) => r.text.contains('声呐')), hasLength(3));
      expect(afterRows.last.speaker, '雷达员');

      // 撤销条一键撤销全部替换
      expect(find.byKey(const ValueKey('script-undo-banner')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('script-undo-btn')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));

      final restoredRows = collectScriptRows(storage.projects.values.single);
      expect(restoredRows.where((r) => r.text.contains('雷达')), hasLength(3));
    });

    testWidgets('剧本台跨两幕长列表：上一处回绕到隐藏命中时自动解除仅当前幕并滚动定位', (tester) async {
      final storage = await pumpStoryEditor(tester, _longCrossSceneProject());
      await tester.tap(find.text('剧本台'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('script-replace-toggle')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('script-search')), '信号');
      await tester.pumpAndSettle();

      expect(find.text('第 1 / 82 处'), findsOneWidget);
      expect(find.textContaining('搜索范围：整部作品'), findsOneWidget);
      expect(find.textContaining('表格仅显示当前幕'), findsOneWidget);
      final onlyScene = find.byKey(const ValueKey('script-only-scene'));
      expect(tester.widget<AkChip>(onlyScene).selected, isTrue);
      // 第二幕的命中行被「仅当前幕」隐藏，尚未构建。
      expect(
        find.byKey(const ValueKey(('script-match', '1:0:1'))),
        findsNothing,
      );

      // 从第 1 处向上回绕到第 82 处（第二幕末行），应自动解除「仅当前幕」并滚动定位。
      await tester.tap(find.byKey(const ValueKey('script-replace-prev')));
      await tester.pumpAndSettle();

      expect(find.text('第 82 / 82 处'), findsOneWidget);
      expect(tester.widget<AkChip>(onlyScene).selected, isFalse);
      expect(find.textContaining('表格仅显示当前幕'), findsNothing);
      final scrollable = tester.state<ScrollableState>(
        find
            .descendant(
              of: find.byKey(const ValueKey('script-table-list')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(scrollable.position.pixels, greaterThan(0));
      expect(
        find.byKey(const ValueKey(('script-match', '1:0:1'))).hitTestable(),
        findsOneWidget,
      );

      await tester.enterText(
        find.byKey(const ValueKey('script-replace-input')),
        '声呐',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('script-replace-one')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));

      final replaced = collectScriptRows(storage.projects.values.single);
      expect(replaced.where((r) => r.text.contains('声呐')), hasLength(1));
      expect(replaced.last.text, '第 82 句声呐台词');

      await tester.tap(find.byKey(const ValueKey('script-undo-btn')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      final restored = collectScriptRows(storage.projects.values.single);
      expect(restored.where((r) => r.text.contains('信号')), hasLength(82));
    });

    testWidgets('剧本台命中行被当前幕隐藏时禁用替换当前，跳转后解除筛选', (tester) async {
      final storage = await pumpStoryEditor(
        tester,
        _branchAndMultiSceneProject(),
      );
      await tester.tap(find.text('剧本台'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('script-only-scene')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('script-replace-toggle')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('script-search')),
        '第二幕雷达',
      );
      await tester.enterText(
        find.byKey(const ValueKey('script-replace-input')),
        '声呐',
      );
      await tester.pumpAndSettle();

      expect(find.text('第 1 / 1 处'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('script-replace-hidden-hint')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<AkButton>(find.byKey(const ValueKey('script-replace-one')))
            .onPressed,
        isNull,
      );

      // 跳转到命中项时解除冲突筛选，目标行随之进入可见列表。
      await tester.tap(find.byKey(const ValueKey('script-replace-next')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('script-replace-hidden-hint')),
        findsNothing,
      );
      expect(
        tester
            .widget<AkChip>(find.byKey(const ValueKey('script-only-scene')))
            .selected,
        isFalse,
      );
      expect(
        find.byKey(const ValueKey(('script-match', '1:0:0'))).hitTestable(),
        findsOneWidget,
      );
      expect(
        tester
            .widget<AkButton>(find.byKey(const ValueKey('script-replace-one')))
            .onPressed,
        isNotNull,
      );

      await tester.tap(find.byKey(const ValueKey('script-replace-one')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        collectScriptRows(storage.projects.values.single)
            .where((r) => r.text.contains('声呐')),
        hasLength(1),
      );

      await tester.tap(find.byKey(const ValueKey('script-undo-btn')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        collectScriptRows(storage.projects.values.single)
            .any((r) => r.text == '第二幕雷达信号稳定。'),
        isTrue,
      );
    });

    testWidgets('剧本台显示分支结构行，点击跳转演出台定位编辑', (tester) async {
      await pumpStoryEditor(tester, _branchAndMultiSceneProject());
      await tester.tap(find.text('剧本台'));
      await tester.pumpAndSettle();

      expect(find.text('分支选项：出发 / 留守'), findsOneWidget);
      expect(find.text('分支条件：选项 1（出发）'), findsOneWidget);
      expect(find.text('分支汇合'), findsOneWidget);
      expect(find.text('跳转标签：intro_start'), findsOneWidget);

      await tester.tap(find.text('分支选项：出发 / 留守'));
      await tester.pumpAndSettle();

      // 已跳转至演出台并选中 decision 指令
      expect(find.byKey(const ValueKey('script-search')), findsNothing);
      expect(find.text('选项：出发 / 留守'), findsWidgets);
    });

    testWidgets('剧本台切工作区保留筛选、替换展开态与勾选集合', (tester) async {
      await pumpStoryEditor(tester, _branchAndMultiSceneProject());
      await tester.tap(find.text('剧本台'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const ValueKey('script-search')), '雷达');
      await tester.tap(find.byKey(const ValueKey('script-replace-toggle')));
      await tester.tap(find.byKey(const ValueKey('script-select-all')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('script-replace-bar')), findsOneWidget);
      expect(find.textContaining('已选 4 / 4 条'), findsOneWidget);

      // 切换至编排台再切回剧本台
      await tester.tap(find.text('编排台'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('剧本台'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('script-replace-bar')), findsOneWidget);
      final searchField = tester.widget<TextField>(
        find.descendant(
          of: find.byKey(const ValueKey('script-search')),
          matching: find.byType(TextField),
        ),
      );
      expect(searchField.controller?.text, '雷达');
      expect(find.textContaining('已选 4 / 4 条'), findsOneWidget);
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

    testWidgets('剧本台逐行缓存输入，确认后提交并显示撤销反馈条（无变更不触发）', (tester) async {
      final storage = await pumpStoryEditor(tester, _stageProject());
      await tester.tap(find.text('剧本台').last);
      await tester.pumpAndSettle();
      final cells = find.byWidgetPredicate((widget) {
        return switch (widget.key) {
          ValueKey(value: ('script-cell', String _, false)) => true,
          _ => false,
        };
      });

      // 点开再直接完成（无变更）不应触发撤销提示条
      await tester.tap(cells.last);
      await tester.pumpAndSettle();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('script-undo-banner')), findsNothing);

      // 修改后确认提交，写入作品并显示撤销提示条
      await tester.tap(cells.last);
      await tester.pumpAndSettle();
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
      expect(find.byKey(const ValueKey('script-undo-banner')), findsOneWidget);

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

    testWidgets('剧本台手动滚走后，替换当前先滚回视口高亮而不盲改，确认可见后再替换', (tester) async {
      final project = EditorProject.create('视口替换保护').copyWith(
        scenes: [
          EditorScene('幕一', [
            StoryBeat('镜一', [
              for (var i = 0; i < 85; i++)
                EditCommand('dialogue', {'name': '甲', 'text': '关键词$i'}),
            ]),
          ]),
        ],
      );
      final storage = await pumpStoryEditor(tester, project);
      await tester.tap(find.text('剧本台'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('script-replace-toggle')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('script-search')), '关键词');
      await tester.enterText(
        find.byKey(const ValueKey('script-replace-input')),
        '改了',
      );
      await tester.pumpAndSettle();

      // 手动将列表滚离第一行，使首条命中完全离开屏幕视口。
      await tester.drag(
        find.byKey(const ValueKey('script-table-list')),
        const Offset(0, -2000),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey(('script-match', '0:0:0'))).hitTestable(),
        findsNothing,
      );

      // 第一次点「替换当前」：只滚动回视口并高亮，不修改台词。
      await tester.tap(find.byKey(const ValueKey('script-replace-one')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        storage.projects[project.id]!.scenes.first.beats.first.commands.first
            .value('text'),
        '关键词0',
      );
      expect(
        find.byKey(const ValueKey(('script-match', '0:0:0'))).hitTestable(),
        findsOneWidget,
      );

      // 目标行已在视口内可见后，再次点击「替换当前」才真正执行替换。
      await tester.tap(find.byKey(const ValueKey('script-replace-one')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        storage.projects[project.id]!.scenes.first.beats.first.commands.first
            .value('text'),
        '改了0',
      );
    });
  });
}

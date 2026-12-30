import 'package:arknights_story_player/story_editor/panels/editor_inspector.dart';
import 'package:arknights_story_player/story_editor/panels/editor_structure.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/story_editor_page.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/story_editor_fixtures.dart';

void main() {
  group('结构树、面包屑、全局搜索、导航历史与重开恢复', () {
    testWidgets('面包屑与 Alt+←/→ 历史回退，全局搜索直达第二幕，重开恢复上次位置', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());

      // 打开全局搜索并搜索“终于到了”（含 150ms 防抖）
      await tester.tap(find.byTooltip('全局搜索'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '终于到了');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('终于到了').last);
      await tester.pumpAndSettle();

      // 已跳转到第二幕分镜三
      expect(find.text('对白：终于到了。'), findsOneWidget);
      // 推进防抖保存，确认 lastPosition 已持久化
      await tester.pump(const Duration(milliseconds: 600));
      expect(storage.positions.values.single.scene, 1);
      expect(storage.positions.values.single.beat, 0);
      expect(storage.contentWrites, 1);

      // 点击面包屑后退按钮回到第一幕分镜一
      await tester.tap(find.byTooltip('后退（Alt+←）'));
      await tester.pumpAndSettle();
      expect(find.text('对白：博士，天快亮了。'), findsOneWidget);

      // 再前进回第二幕
      await tester.tap(find.byTooltip('前进（Alt+→）'));
      await tester.pumpAndSettle();
      expect(find.text('对白：终于到了。'), findsOneWidget);
      expect(storage.contentWrites, 1);
    });

    test('searchProjectContent 返回总数/截断并支持前缀过滤（S-09）', () {
      final manyCommands = [
        for (var i = 0; i < 230; i++)
          EditCommand('dialogue', {'name': '阿米娅', 'text': '重复台词 #$i'}),
      ];
      final project = EditorProject.create('搜索上限测试').copyWith(
        scenes: [
          EditorScene(
            '第一幕',
            [
              StoryBeat(
                '分镜一',
                manyCommands,
                const EditorMarker(color: 'cyan', note: '待复查长备注内容'),
              ),
            ],
            const EditorMarker(color: 'amber', note: '幕备注关键词'),
          ),
        ],
      );

      final result = searchProjectContent(project, '重复台词');
      expect(result.hits, hasLength(200));
      expect(result.totalCount, 230);
      expect(result.truncated, isTrue);

      final bySpeaker = searchProjectContent(project, '说话人:阿米娅');
      expect(bySpeaker.totalCount, 230);
      expect(bySpeaker.hits, hasLength(200));

      final byTag = searchProjectContent(project, 'tag:dialogue');
      expect(byTag.totalCount, 230);

      final byNote = searchProjectContent(project, '备注:待复查');
      expect(byNote.totalCount, 1);
      expect(byNote.hits.single.kind, '分镜');
    });

    testWidgets('全局搜索保留当前工作区、输入框内 Ctrl+K 不误触、切幕保留其余幕展开态（S-09）', (
      tester,
    ) async {
      final project = phase2SampleProject().copyWith(
        scenes: [
          EditorScene('第一幕：黎明', [
            StoryBeat(
              '分镜一：甲板',
              const [
                EditCommand('dialogue', {'name': '阿米娅', 'text': '你好'}),
              ],
              const EditorMarker(color: 'cyan', note: '这是分镜备注摘要'),
            ),
          ]),
          const EditorScene('第二幕：抵达', [
            StoryBeat('分镜二：港口', [
              EditCommand('dialogue', {'name': '凯尔希', 'text': '目标台词'}),
              EditCommand('label', {'name': 'port_entry'}),
            ]),
          ]),
        ],
      );
      await pumpStoryEditor(tester, project);

      // 结构树显示分镜备注摘要
      expect(find.text('这是分镜备注摘要'), findsOneWidget);

      // 切到第二幕后，第一幕仍保持展开（其分镜可见）
      await tester.tap(find.text('第二幕：抵达'));
      await tester.pumpAndSettle();
      expect(find.text('分镜一：甲板'), findsOneWidget);

      // 切到剧本台后搜索对白，回车跳转应保留在剧本台
      await tester.tap(find.text('剧本台'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('全局搜索'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '目标台词');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.text('共 1 处匹配'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.textContaining('已选 0 /'), findsOneWidget);

      // 在剧本台搜索非对白指令 label，应自动切回演出台
      await tester.tap(find.byTooltip('全局搜索'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'port_entry');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('标签：port_entry'), findsOneWidget);

      // 聚焦指令文本框时按 Ctrl+K 不弹出命令面板
      await tester.tap(find.text('对白：目标台词'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(TextFormField).first);
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.text('命令面板'), findsNothing);
    });
  });


  group('选择集、批量条、剪贴板与命令面板', () {
    for (final target in ['剧本台', '分镜二', '打开另一作品']) {
      testWidgets('多选输入后直接操作「$target」只修改原分镜', (tester) async {
        final project = EditorProject.create('多选提交').copyWith(
          scenes: const [
            EditorScene('第一幕', [
              StoryBeat('分镜一', [
                EditCommand('dialogue', {'name': '甲', 'text': '第一句'}),
                EditCommand('dialogue', {'name': '乙', 'text': '第二句'}),
              ]),
              StoryBeat('分镜二', [
                EditCommand('dialogue', {'name': '丙', 'text': '第三句'}),
              ]),
            ]),
          ],
        );
        final storage = await pumpStoryEditor(tester, project);
        await tester.tap(find.byTooltip('选择与批量'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('全选指令（Ctrl+A）'));
        await tester.pumpAndSettle();
        final fields = find.descendant(
          of: find.byType(EditorInspector),
          matching: find.byType(TextFormField),
        );
        await tester.enterText(fields.first, '新说话人');
        await tester.pump();
        if (target == '打开另一作品') {
          final page = tester.widget<StoryEditorPage>(
            find.byType(StoryEditorPage),
          );
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: StoryEditorPage(
                  storage: storage,
                  store: page.store,
                  incoming: phase2SampleProject(),
                ),
              ),
            ),
          );
        } else {
          await tester.tap(
            target == '本地作品' ? find.byTooltip(target) : find.text(target).first,
          );
        }
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 600));

        List<String> speakers() => [
          for (final beat in storage.projects[project.id]!.scenes.single.beats)
            for (final command in beat.commands) command.value('name'),
        ];
        expect(speakers(), ['新说话人', '新说话人', '丙']);
        if (target == '打开另一作品') {
          final other = storage.projects[phase2SampleProject().id]!;
          expect(
            other.scenes.first.beats.first.commands[1].value('name'),
            '阿米娅',
          );
          return;
        }
        if (target == '本地作品') return;
        await tester.tap(find.byTooltip('撤销'));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 600));
        expect(speakers(), ['甲', '乙', '丙']);
      });
    }

    testWidgets('全选 → 批量条内容 + 复制跨分镜粘贴 + 快捷键撤销', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());

      // 通过「选择与批量」菜单全选当前分镜指令
      await tester.tap(find.byTooltip('选择与批量'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全选指令（Ctrl+A）'));
      await tester.pumpAndSettle();

      // 批量条出现并展示已选条数
      expect(find.byKey(const ValueKey('editor-batch-bar')), findsOneWidget);
      expect(find.text('已选 5 条'), findsWidgets);

      // 多选状态下检查器进入多选编辑模式
      expect(find.textContaining('批量属性'), findsOneWidget);

      // 批量条统一为复制、创建副本、删除、取消多选；不再内置说话人输入与剧本台引导（E1）。
      final batchBar = find.byKey(const ValueKey('editor-batch-bar'));
      expect(
        find.descendant(of: batchBar, matching: find.text('复制')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: batchBar, matching: find.text('创建副本')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: batchBar, matching: find.text('删除')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: batchBar, matching: find.text('取消多选')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('batch-speaker-input')), findsNothing);
      expect(find.text('前往剧本台'), findsNothing);

      // 右键已选指令行复制所选，切换到分镜二并粘贴
      await tester.tapAt(
        tester.getCenter(find.text('对白：博士，天快亮了。')),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('复制').last);
      await tester.pumpAndSettle();

      // 在结构树点击分镜二
      await tester.tap(find.text('分镜二：舰桥继承'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('选择与批量'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('粘贴到播放头后（5）'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));

      final afterPaste = storage.projects.values.single;
      expect(afterPaste.scenes[0].beats[1].commands.length, 7);

      // 撤销恢复分镜二粘贴
      await tester.tap(find.byTooltip('撤销'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        storage.projects.values.single.scenes[0].beats[1].commands.length,
        2,
      );
    });

    testWidgets('Ctrl+K 打开命令面板并可切换到剧本台', (tester) async {
      await pumpStoryEditor(tester, phase2SampleProject());
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(find.text('命令面板'), findsOneWidget);
      await tester.tap(find.text('切换到剧本台（对白表格）'));
      await tester.pumpAndSettle();

      expect(find.textContaining('已选 0 / 6 条'), findsOneWidget);
    });

    testWidgets('纯鼠标悬停勾选多选、非连续创建副本按各自位置插入与批量条删除/取消（S-05）', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await tester.pump();

      // 悬停第 0 行前先记录手柄与标题坐标，验证悬停显示多选框时零 UI 跳动。
      final row0 = find.byKey(const ValueKey('command-0'));
      final handleFinder = find.descendant(
        of: row0,
        matching: find.byIcon(Icons.drag_handle),
      );
      final titleFinder = find
          .descendant(of: row0, matching: find.byType(Text))
          .first;
      final handleBefore = tester.getTopLeft(handleFinder);
      final titleBefore = tester.getTopLeft(titleFinder);

      // 悬停第 0 行并勾选左侧 AkCheckbox
      await mouse.moveTo(tester.getCenter(row0));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('command-checkbox-0')), findsOneWidget);
      expect(tester.getTopLeft(handleFinder), handleBefore);
      expect(tester.getTopLeft(titleFinder), titleBefore);

      await tester.tap(find.byKey(const ValueKey('command-checkbox-0')));
      await tester.pumpAndSettle();

      // 悬停第 2 行并勾选，纯鼠标进入多选态
      await mouse.moveTo(tester.getCenter(find.byKey(const ValueKey('command-2'))));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('command-checkbox-2')));
      await tester.pumpAndSettle();

      final batchBar = find.byKey(const ValueKey('editor-batch-bar'));
      expect(batchBar, findsOneWidget);
      expect(find.text('已选 2 条'), findsWidgets);

      final beforeTags = storage.projects.values.single.scenes[0].beats[0].commands
          .map((c) => c.tag)
          .toList();

      // 非连续多选创建副本：各副本紧跟原项插入
      await tester.tap(
        find.descendant(of: batchBar, matching: find.text('创建副本')),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      final afterDup = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(afterDup, hasLength(beforeTags.length + 2));
      expect(afterDup[0].tag, beforeTags[0]);
      expect(afterDup[1].tag, beforeTags[0]);
      expect(afterDup[2].tag, beforeTags[1]);
      expect(afterDup[3].tag, beforeTags[2]);
      expect(afterDup[4].tag, beforeTags[2]);

      // 点击批量条删除按钮移除刚选中的 2 条副本
      await tester.tap(
        find.descendant(of: batchBar, matching: find.text('删除')),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        storage.projects.values.single.scenes[0].beats[0].commands,
        hasLength(beforeTags.length),
      );
    });

    testWidgets('桌面端单击选中第 0 行后按 Ctrl 点击第 2 行，保留第 0 行形成 2 条累加多选', (tester) async {
      await pumpStoryEditor(tester, phase2SampleProject());
      await tester.tap(find.byKey(const ValueKey('command-0')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('editor-batch-bar')), findsNothing);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.tap(find.byKey(const ValueKey('command-2')));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('editor-batch-bar')), findsOneWidget);
      expect(find.text('已选 2 条'), findsWidgets);
    });
  });
}

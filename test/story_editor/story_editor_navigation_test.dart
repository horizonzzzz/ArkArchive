import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/story_editor/panels/editor_structure.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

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
}

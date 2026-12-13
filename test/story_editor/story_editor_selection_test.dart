import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/story_editor_fixtures.dart';

void main() {
  group('选择集、批量条、剪贴板与命令面板', () {
    testWidgets('全选 → 批量条改说话人 + 复制跨分镜粘贴 + 快捷键撤销', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());

      // 通过「选择与批量」菜单全选当前分镜指令
      await tester.tap(find.byTooltip('选择与批量'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全选指令（Ctrl+A）'));
      await tester.pumpAndSettle();

      // 批量条出现并展示已选条数
      expect(find.byKey(const ValueKey('editor-batch-bar')), findsOneWidget);
      expect(find.text('已选 5 条'), findsWidgets);

      // 批量替换说话人并应用
      await tester.enterText(
        find.byKey(const ValueKey('batch-speaker-input')),
        '罗德岛通讯员',
      );
      await tester.tap(find.text('应用'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));

      final afterBatch = storage.projects.values.single;
      final beat0Dialogues = afterBatch.scenes[0].beats[0].commands
          .where((c) => c.tag == 'dialogue')
          .toList();
      expect(beat0Dialogues, hasLength(2));
      expect(beat0Dialogues.every((c) => c.value('name') == '罗德岛通讯员'), isTrue);

      // 多选状态下检查器进入多选编辑模式
      expect(find.textContaining('批量属性'), findsOneWidget);

      // 桌面宽屏批量条仅保留批量修改说话人，复制/副本/删除归口至右键菜单。
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('editor-batch-bar')),
          matching: find.text('复制'),
        ),
        findsNothing,
      );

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
  });
}

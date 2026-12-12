import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/story_editor_fixtures.dart';

void main() {
  group('检查器高频控件与分组', () {
    testWidgets('遮罩色板预设、音量 dB 滑杆、字幕居中/重置与高级折叠生效', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());

      // 选中播放音乐，检查音量滑杆 + dB + 静音按钮
      await tester.tap(find.text('播放音乐：local_bgm'));
      await tester.pumpAndSettle();
      expect(find.textContaining('dB'), findsOneWidget);
      await tester.tap(find.byTooltip('静音'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        storage.projects.values.single.scenes[0].beats[0].commands[3].value(
          'volume',
        ),
        '0',
      );

      // 选中遮罩，检查预设色板（白场）
      await tester.drag(
        find.byType(ReorderableListView),
        const Offset(0, -240),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('blocker'));
      await tester.pumpAndSettle();
      expect(find.text('黑场'), findsOneWidget);
      expect(find.text('白场'), findsOneWidget);
      await tester.tap(find.text('白场'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      final blocker =
          storage.projects.values.single.scenes[0].beats[0].commands[4];
      expect(blocker.value('r'), '1');
      expect(blocker.value('g'), '1');
      expect(blocker.value('b'), '1');

      // 滚回顶部并选中字幕，验证坐标居中按钮和枚举分段按钮
      await tester.drag(find.byType(ReorderableListView), const Offset(0, 240));
      await tester.pumpAndSettle();
      await tester.tap(find.text('文字：序幕文字'));
      await tester.pumpAndSettle();
      final centerChip = find.widgetWithText(AkChip, '居中');
      expect(centerChip, findsOneWidget);
      expect(find.byType(AkSegmentedControl<String>), findsOneWidget);
      await tester.tap(centerChip);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        storage.projects.values.single.scenes[0].beats[0].commands[0].value(
          'x',
        ),
        '320',
      );
      expect(
        storage.projects.values.single.scenes[0].beats[0].commands[0].value(
          'y',
        ),
        '300',
      );
    });

    testWidgets('指令选择器可新增镜头与混音指令，检查器预设与负时长保护生效', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());

      // 打开指令选择器，验证「镜头」分组与新建镜头滤镜
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('镜头'),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('镜头'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('镜头滤镜'),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('镜头滤镜'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));

      var commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.tag, 'cameraeffect');
      expect(commands.last.value('keep'), 'true');

      // 点击「轻度褪色」预设
      await tester.tap(find.widgetWithText(AkChip, '轻度褪色'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.value('amount'), '0.5');

      // 再新增镜头震动并切换到「持续震动」（duration=-1）
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('镜头震动'),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('镜头震动'));
      await tester.pumpAndSettle();
      expect(find.textContaining('有限时长震动不在静止预览停留'), findsOneWidget);
      // 初始 duration=0.5，有 0-5s 时长滑杆
      expect(find.byType(AkSlider), findsOneWidget);
      await tester.tap(find.widgetWithText(AkChip, '持续震动'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.tag, 'camerashake');
      expect(commands.last.value('duration'), '-1');
      // 负时长时不渲染 0-5s 滑杆
      expect(find.byType(AkSlider), findsNothing);

      // 新增背景运镜并应用「缓慢推进」预设
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('背景运镜'),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('背景运镜'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AkChip, '缓慢推进'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.tag, 'backgroundtween');
      expect(commands.last.value('xscaleto'), '1.15');
      expect(commands.last.value('duration'), '2');
    });
  });
}

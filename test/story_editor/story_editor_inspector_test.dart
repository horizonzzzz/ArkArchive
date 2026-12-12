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
      // 预设清空的起点缩放键必须被省略，避免序列化输出 xscalefrom=""。
      expect(commands.last.args.containsKey('xscalefrom'), isFalse);
      expect(commands.last.args.containsKey('yscalefrom'), isFalse);
      expect(commands.last.source, isNot(contains('=""')));
    });

    testWidgets('分支行编辑器、条件/标签快捷芯片、切入与滑动遮罩/立绘预设生效', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());

      // 1. 新增「分支选项」并通过行编辑器增删与切换禁用
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('分支选项'),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('分支选项'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));

      var commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.tag, 'decision');
      expect(commands.last.value('options'), '选项一;选项二');
      expect(commands.last.value('values'), '1;2');

      // 点击「添加选项」追加第 3 项，再将第 2 项设为禁用
      await tester.tap(find.byKey(const ValueKey('decision-add-option')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.value('values'), '1;2;3');
      expect(commands.last.value('options'), '选项一;选项二;选项 3');

      await tester.tap(find.byTooltip('设为禁用（&前缀）').at(1));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.value('options'), '选项一;&选项二;选项 3');

      // 2. 新增「分支条件」，点击前置选项芯片切换 references，再点「全部汇合」清空
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('分支条件'),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('分支条件'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AkChip, '1 · 选项一'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.tag, 'predicate');
      expect(commands.last.value('references'), '1');

      await tester.tap(find.widgetWithText(AkChip, '全部汇合（放行）'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.value('references'), '');
      expect(commands.last.args.containsKey('references'), isFalse);
      expect(commands.last.source, '[predicate()]');

      // 3. 新增「跳转标签」命名后，新增「跳转至标签」并通过快捷芯片一键选择
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('跳转标签'),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('跳转标签'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, '标签名称'),
        'route_end',
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));

      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('跳转至标签'),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('跳转至标签'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AkChip, 'route_end'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.tag, 'warp');
      expect(commands.last.value('name'), 'route_end');

      // 4. 新增「立绘切入」并点击「水平展开」预设
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('立绘切入'),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('立绘切入'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AkChip, '水平展开'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.tag, 'charactercutin');
      expect(commands.last.value('widgetid'), '1');
      expect(commands.last.value('fadestyle'), 'horiz_expand_center');
      expect(commands.last.value('width'), '220');

      // 5. 新增「立绘」并点击「拉近 1.2×」预设
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      final charslotInDialog = find.descendant(
        of: find.byType(AkDialog),
        matching: find.text('charslot'),
      );
      await tester.scrollUntilVisible(
        charslotInDialog,
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(charslotInDialog);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AkChip, '拉近 1.2×'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.tag, 'charslot');
      expect(commands.last.value('action'), 'zoom');
      expect(commands.last.value('scale'), '1.2');
      expect(commands.last.value('poszoom'), '0.5,0.5');

      // 点击「清除动作」后空值可选键应全部移除，不残留 scale=""。
      await tester.tap(find.widgetWithText(AkChip, '清除动作'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.args.containsKey('action'), isFalse);
      expect(commands.last.args.containsKey('scale'), isFalse);
      expect(commands.last.args.containsKey('poszoom'), isFalse);
      expect(commands.last.source, isNot(contains('=""')));

      // 6. 新增「遮罩」并点击「左滑黑幕」预设
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      final blockerInDialog = find.descendant(
        of: find.byType(AkDialog),
        matching: find.text('blocker'),
      );
      await tester.scrollUntilVisible(
        blockerInDialog,
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.ensureVisible(blockerInDialog);
      await tester.pumpAndSettle();
      await tester.tap(blockerInDialog);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AkChip, '左滑黑幕'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.tag, 'blocker');
      expect(commands.last.value('style'), 'slider');
      expect(commands.last.value('inverse'), 'false');
      expect(commands.last.value('afrom'), '0');
      expect(commands.last.value('a'), '1');

      // 7. 新增「方向幕布」并点「清除全部」，direction 键应省略且检查器回显为「清除全部」。
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('方向幕布'),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('方向幕布'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AkChip, '清除全部'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.tag, 'curtain');
      expect(commands.last.args.containsKey('direction'), isFalse);
      expect(commands.last.source, isNot(contains('=""')));
      expect(find.text('清除全部'), findsWidgets);
    });
  });
}

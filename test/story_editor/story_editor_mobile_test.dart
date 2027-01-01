import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/panels/editor_structure.dart';

import '../helpers/story_editor_fixtures.dart';

void main() {
  group('移动端轻量化形态', () {
    testWidgets('390×844 窄屏不展示桌面剧本台入口，保留轻量分镜切换与无溢出布局', (tester) async {
      await pumpStoryEditor(
        tester,
        phase2SampleProject(),
        size: const Size(390, 844),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('剧本台'), findsNothing);
      expect(find.text('演出'), findsOneWidget);
      expect(find.text('分镜'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('mobile-workspace-switcher')),
        findsOneWidget,
      );
      expect(find.text('长按多选'), findsOneWidget);
      expect(find.textContaining('Shift 连选'), findsNothing);

      // 切到移动端分镜切换页，点击卡片直接回到演出台
      await tester.tap(find.text('分镜'));
      await tester.pumpAndSettle();
      expect(find.textContaining('轻分镜列表'), findsOneWidget);
      expect(find.text('可视化轨道'), findsNothing);
      await tester.tap(find.text('分镜三：黎明港口'));
      await tester.pumpAndSettle();
      expect(find.text('对白：终于到了。'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('320×640 极窄屏顶栏不溢出，结构树由顶栏抽屉呼出并在跳转后关闭', (tester) async {
      await pumpStoryEditor(
        tester,
        phase2SampleProject(),
        size: const Size(320, 640),
      );

      expect(tester.takeException(), isNull);
      expect(find.byTooltip('全局搜索'), findsOneWidget);
      expect(find.byType(EditorStructureTree), findsNothing);
      final switcher = find.byKey(const ValueKey('mobile-workspace-switcher'));
      expect(switcher, findsOneWidget);
      expect(tester.getTopRight(switcher).dx, lessThanOrEqualTo(320));
      expect(find.text('演出'), findsOneWidget);
      expect(find.text('分镜'), findsOneWidget);

      await tester.tap(find.byTooltip('结构树'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(EditorStructureTree), findsOneWidget);
      expect(find.byTooltip('关闭结构树'), findsOneWidget);

      // 抽屉内完整复用结构树，点击分镜跳转后自动关闭。
      await tester.tap(
        find.descendant(
          of: find.byType(EditorStructureTree),
          matching: find.text('分镜二：舰桥继承'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('关闭结构树'), findsNothing);
      expect(find.text('对白：前方发现不明信号。'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('390×844 窄屏顶栏保留全局搜索入口并可直达台词', (tester) async {
      await pumpStoryEditor(
        tester,
        phase2SampleProject(),
        size: const Size(390, 844),
      );

      await tester.tap(find.byTooltip('全局搜索'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '终于到了');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('终于到了').last);
      await tester.pumpAndSettle();

      expect(find.text('对白：终于到了。'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('390×844 窄屏经作品操作菜单跨分镜批量替换说话人', (tester) async {
      final project = phase2SampleProject();
      final storage = await pumpStoryEditor(
        tester,
        project,
        size: const Size(390, 844),
      );

      await tester.tap(find.byTooltip('作品操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('批量替换对白说话人'));
      await tester.pumpAndSettle();

      // 默认选中首个说话人「阿米娅」，全作品共 2 句对白，实时预览影响句数。
      expect(find.text('将替换 2 句对白（整部作品）'), findsOneWidget);
      // 换选「博士」只有 1 句；「当前幕」落在第二幕之外，预览提示无对白。
      await tester.tap(find.widgetWithText(AkButton, '博士'));
      await tester.pumpAndSettle();
      expect(find.text('将替换 1 句对白（整部作品）'), findsOneWidget);
      await tester.tap(find.text('当前幕'));
      await tester.pumpAndSettle();
      expect(find.text('当前范围内没有该说话人的对白'), findsOneWidget);

      // 回到整部作品与「阿米娅」，跨分镜一次替换。
      await tester.tap(find.text('整部作品'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AkButton, '阿米娅'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '陈');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AkButton, '替换'));
      await tester.pumpAndSettle();
      // 推进自动保存防抖后核对落盘内容。
      await tester.pump(const Duration(milliseconds: 700));

      expect(storage.contentWrites, greaterThan(0));
      final saved = storage.projects[project.id]!;
      expect(
        saved.scenes.first.beats.first.commands[1].value('name'),
        '陈',
      );
      expect(
        saved.scenes.first.beats[1].commands.first.value('name'),
        '陈',
      );
      expect(
        saved.scenes[1].beats.first.commands.first.value('name'),
        '博士',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('390×844 轻点指令行只切播放头不内联展开，编辑走底部属性抽屉，长按进入多选', (tester) async {
      await pumpStoryEditor(
        tester,
        phase2SampleProject(),
        size: const Size(390, 844),
      );

      const first = '对白：博士，天快亮了。';
      const second = '对白：保持冷静，注意航线。';
      final batchBar = find.byKey(const ValueKey('editor-batch-bar'));
      final sheet = find.byKey(const ValueKey('mobile-inspector-sheet'));
      final stage = find.byTooltip('全屏试播');
      final stageTopBefore = tester.getTopLeft(stage);

      // 轻点一行只切换当前指令与播放头，列表保持紧凑、不内联展开表单。
      await tester.tap(find.text(first));
      await tester.pumpAndSettle();
      expect(batchBar, findsNothing);
      expect(sheet, findsNothing);
      expect(find.byKey(const ValueKey('command-checkbox-1')), findsNothing);
      expect(find.byKey(const ValueKey('command-edit-1')), findsOneWidget);
      expect(find.byType(TextFormField), findsNothing);

      // 再次轻点选中行打开页内底部属性抽屉，顶部预览区保持固定不动。
      await tester.tap(find.text(first));
      await tester.pumpAndSettle();
      expect(sheet, findsOneWidget);
      expect(find.byType(TextFormField), findsWidgets);
      expect(find.text('对白 · 第 2 条'), findsOneWidget);
      expect(tester.getTopLeft(stage), stageTopBefore);

      // 抽屉内点击下一条按钮可实时切换当前指令并保持抽屉打开。
      await tester.tap(find.byTooltip('下一条指令'));
      await tester.pumpAndSettle();
      expect(sheet, findsOneWidget);
      expect(find.text('对白 · 第 3 条'), findsOneWidget);

      // 关闭抽屉后列表依然紧凑，且保留当前选中项与属性按钮。
      await tester.tap(find.byKey(const ValueKey('mobile-inspector-close')));
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(find.byType(TextFormField), findsNothing);
      expect(find.byKey(const ValueKey('command-edit-2')), findsOneWidget);

      // 从行内属性按钮亦可一键打开抽屉，随后收起。
      await tester.tap(find.byKey(const ValueKey('command-edit-2')));
      await tester.pumpAndSettle();
      expect(sheet, findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('mobile-inspector-close')));
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);

      // 长按同一行进入多选，隐藏属性按钮并显示精简批量条。
      await tester.ensureVisible(find.text(second));
      await tester.pumpAndSettle();
      await tester.longPress(find.text(second));
      await tester.pumpAndSettle();
      expect(batchBar, findsOneWidget);
      expect(find.text('已选 1 条'), findsOneWidget);
      expect(find.byKey(const ValueKey('command-checkbox-2')), findsOneWidget);
      expect(find.byKey(const ValueKey('command-edit-2')), findsNothing);
      for (final label in ['复制', '创建副本', '删除', '取消多选']) {
        expect(
          find.descendant(of: batchBar, matching: find.text(label)),
          findsOneWidget,
        );
      }

      // 取消多选立即隐藏批量条，当前选中指令仍保持紧凑且不自动弹出抽屉。
      await tester.tap(
        find.descendant(of: batchBar, matching: find.text('取消多选')),
      );
      await tester.pumpAndSettle();
      expect(batchBar, findsNothing);
      expect(sheet, findsNothing);
      expect(find.byKey(const ValueKey('command-checkbox-2')), findsNothing);
      expect(find.text(second), findsOneWidget);
      expect(find.byType(TextFormField), findsNothing);
      expect(find.byKey(const ValueKey('command-edit-2')), findsOneWidget);
      // 行尾拖拽手柄仍保留，可继续排序。
      expect(find.byIcon(Icons.drag_handle), findsNWidgets(5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('320×780 有警告的试播控制栏零溢出，切倍速后退出按钮中心点仍可点击', (tester) async {
      final base = phase2SampleProject();
      final firstBeat = base.scenes.first.beats.first;
      final project = base.copyWith(
        scenes: [
          base.scenes.first.copyWith(
            beats: [
              firstBeat.copyWith(
                commands: [
                  for (final command in firstBeat.commands)
                    // 清空音乐键让试播前校验产生一条可定位警告。
                    command.tag == 'playmusic'
                        ? command.withArgs({'key': ''})
                        : command,
                ],
              ),
              ...base.scenes.first.beats.skip(1),
            ],
          ),
          ...base.scenes.skip(1),
        ],
      );
      await pumpStoryEditor(tester, project, size: const Size(320, 780));

      await tester.tap(find.byTooltip('全屏试播'));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byTooltip('退出试播'), findsOneWidget);
      expect(find.byIcon(Icons.warning_amber), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 播放/暂停按钮中心点可点击：暂停后按钮切换为「继续播放」。
      await tester.tapAt(tester.getCenter(find.byTooltip('暂停')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byTooltip('继续播放'), findsOneWidget);
      expect(tester.takeException(), isNull);
      // 连续切换倍速，布局仍不溢出。
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.byTooltip('切换试播倍速'));
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
      }

      // 退出按钮完整落在屏内，中心点可点击并正常关闭试播。
      final exitCenter = tester.getCenter(find.byTooltip('退出试播'));
      expect(exitCenter.dx, lessThanOrEqualTo(320));
      await tester.tapAt(exitCenter);
      await tester.pumpAndSettle();
      expect(find.byTooltip('退出试播'), findsNothing);
      expect(find.textContaining('试播失败'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}

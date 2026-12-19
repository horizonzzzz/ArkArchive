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
  });
}

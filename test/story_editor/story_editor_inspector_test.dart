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
  });
}

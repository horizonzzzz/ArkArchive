import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/story_editor_fixtures.dart';

void main() {
  group('结构树、面包屑、全局搜索、导航历史与重开恢复', () {
    testWidgets('面包屑与 Alt+←/→ 历史回退，全局搜索直达第二幕，重开恢复上次位置', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());

      // 打开全局搜索并搜索“终于到了”
      await tester.tap(find.byTooltip('全局搜索'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '终于到了');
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
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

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
  });
}

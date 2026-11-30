import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:arknights_story_player/app/app.dart';

void main() {
  testWidgets('入口从 PRTS 目录选择剧情，不内置关卡输入框', (tester) async {
    await tester.pumpWidget(const MyApp());
    expect(find.byKey(const Key('story-search')), findsOneWidget);
    expect(find.text('正在从 PRTS 读取剧情目录…'), findsOneWidget);
    expect(find.byKey(const Key('story-source')), findsNothing);
    // 测试环境的 HTTP 一律返回 400，等待首次目录请求落定，避免留下未完成的异步。
    await tester.pump(const Duration(seconds: 1));
  });
}

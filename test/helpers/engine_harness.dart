import 'package:flutter_test/flutter_test.dart';
import 'package:arknights_story_player/story_player/runtime/story_engine.dart';
import 'package:arknights_story_player/story_player/script.dart';

/// 管理测试用 [StoryEngine] 的生命周期。
///
/// `addTearDown` 晚于 `testWidgets` 的 pending timer 校验，因此引擎的 16ms
/// 周期 ticker 必须在测试体内的 `finally` 中同步释放。
class EngineHarness {
  final List<StoryEngine> _engines = <StoryEngine>[];

  void test(String name, WidgetTesterCallback body) {
    testWidgets(name, (tester) async {
      try {
        await body(tester);
      } finally {
        for (final engine in _engines) {
          engine.dispose();
        }
        _engines.clear();
      }
    });
  }

  StoryEngine create(
    WidgetTester tester,
    String source, {
    double? autoWaitSeconds,
  }) {
    final initial = tester.binding.clock.now();
    final engine = StoryEngine(
      StoryScript.parse(source),
      elapsed: () => tester.binding.clock.now().difference(initial),
      autoWaitSeconds: autoWaitSeconds,
    );
    _engines.add(engine);
    return engine;
  }
}

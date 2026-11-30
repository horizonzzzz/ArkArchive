import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:arknights_story_player/story_player/script.dart';
import 'package:arknights_story_player/story_player/runtime/story_engine.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_player/ui/story_stage.dart';

void main() {
  testWidgets('点击先补全当前文本，再推进到下一句，最后结束', (tester) async {
    final start = tester.binding.clock.now();
    final engine = StoryEngine(
      StoryScript.parse('[name="测试角色"]甲乙丙\n这是旁白'),
      elapsed: () => tester.binding.clock.now().difference(start),
    );
    try {
      await engine.start();
      await tester.pumpWidget(
        MaterialApp(
          home: StoryStage(
            engine: engine,
            catalog: MediaCatalog(
              variables: {},
              characters: {},
              backgroundPpu: {},
            ),
            textures: const {},
          ),
        ),
      );
      expect(engine.state.speaker, '测试角色');
      expect(engine.state.revealed, 0);
      await tester.tap(find.byKey(const Key('story-stage')));
      await tester.pump();
      expect(engine.state.revealed, 3);
      await tester.tap(find.byKey(const Key('story-stage')));
      await tester.pump();
      expect(engine.state.speaker, '');
      expect(engine.state.text, '这是旁白');
      await engine.advance();
      await engine.advance();
      expect(engine.finished, isTrue);
    } finally {
      engine.dispose();
    }
  });
}

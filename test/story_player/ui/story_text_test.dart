import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:arknights_story_player/story_player/ui/story_text.dart';

void main() {
  test('富文本隐藏字仍保留排版，颜色和粗体不会丢失', () {
    final spans = storyTextSpans(
      '<color=#ff0000>甲<b>乙</b></color>丙',
      1,
      const TextStyle(color: Colors.white),
    ).cast<TextSpan>();
    expect(spans.map((s) => s.text).join(), '甲乙丙');
    expect(spans.first.style!.color, const Color(0xffff0000));
    expect(spans.elementAt(1).style!.color, Colors.transparent);
    expect(spans.elementAt(1).style!.fontWeight, FontWeight.bold);
  });
}

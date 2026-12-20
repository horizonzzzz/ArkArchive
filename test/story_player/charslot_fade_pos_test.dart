import 'dart:async';

import 'package:arknights_story_player/story_player/runtime/story_engine.dart';
import 'package:arknights_story_player/story_player/script.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('charslot 阻塞淡入时与 posfrom/posto 同步并行生效', () async {
    final script = StoryScript.parse('''
[charslot(slot="m", name="local_demo", posfrom="0,720", posto="0,720", duration="2", afrom="0", ato="1", isblock="true")]
[dialogue(name="博士", text="完成")]
''');
    final engine = StoryEngine(script, manualClock: true);
    addTearDown(engine.dispose);

    unawaited(engine.start());
    await engine.drainMicrotasks();

    // 第 1 帧：posfrom 已立即生效，透明度从 0 开始，尚未推进到对白。
    expect(engine.state.characters, hasLength(1));
    final node = engine.state.characters.single;
    expect(node.actionY, 720);
    expect(node.contentAlpha, closeTo(0, 1e-6));
    expect(engine.state.speaker, isEmpty);

    // 步进至 1.0s：透明度约 0.5，位置保持在 720，仍被 isblock 阻塞。
    await engine.stepFrame(const Duration(milliseconds: 1000));
    expect(node.actionY, 720);
    expect(node.contentAlpha, closeTo(0.5, 0.02));
    expect(engine.state.speaker, isEmpty);

    // 步进至 2.0s：淡入完成并立即进入对白，不会再额外等待 2 秒。
    await engine.stepFrame(const Duration(milliseconds: 2000));
    expect(node.actionY, 720);
    expect(node.contentAlpha, closeTo(1.0, 1e-6));
    expect(engine.state.speaker, '博士');
    expect(engine.state.text, '完成');
  });

  test('charslot 同时存在旧立绘淡出与新立绘位移淡入时，不提前清空目标节点', () async {
    final script = StoryScript.parse('''
[charslot(slot="m", name="avg_doc_1", duration="0", isblock="true")]
[charslot(slot="m", name="local_demo", posfrom="0,100", posto="0,500", duration="2", afrom="0", ato="1", isblock="true")]
[dialogue(name="博士", text="就位")]
''');
    final engine = StoryEngine(script, manualClock: true);
    addTearDown(engine.dispose);

    unawaited(engine.start());
    await engine.drainMicrotasks();
    await engine.stepFrame(const Duration(milliseconds: 1000));

    final current = engine.state.characters.firstWhere((c) => c.name == 'local_demo');
    expect(current.actionY, closeTo(300, 5));
    expect(current.contentAlpha, closeTo(0.5, 0.02));
    expect(engine.state.speaker, isEmpty);

    await engine.stepFrame(const Duration(milliseconds: 2000));
    expect(engine.state.characters.where((c) => c.name == 'avg_doc_1'), isEmpty);
    expect(current.actionY, closeTo(500, 1e-6));
    expect(current.contentAlpha, closeTo(1.0, 1e-6));
    expect(engine.state.speaker, '博士');
  });
}

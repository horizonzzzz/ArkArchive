import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:arknights_story_player/story_player/script.dart';
import 'package:arknights_story_player/story_player/runtime/story_engine.dart';
import 'package:arknights_story_player/story_player/runtime/story_engine_observer.dart';

class _RecordingObserver implements StoryEngineObserver {
  final List<(int, double, int)> starts = [];
  final List<(int, double, bool, int)> returns = [];
  final List<(int, double, String)> skipped = [];
  final List<(int, String, String, double)> dialogue = [];
  final List<(int, List<String>, String?, double)> decisions = [];

  @override
  void onCommandStart(
    int commandIndex,
    StoryCommand command,
    double timeMs,
    int reentryCount,
  ) {
    starts.add((commandIndex, timeMs, reentryCount));
  }

  @override
  void onCommandReturn(
    int commandIndex,
    StoryCommand command,
    double timeMs,
    bool blocking,
    int reentryCount,
  ) {
    returns.add((commandIndex, timeMs, blocking, reentryCount));
  }

  @override
  void onCommandSkipped(
    int commandIndex,
    StoryCommand command,
    double timeMs,
    String reason,
  ) {
    skipped.add((commandIndex, timeMs, reason));
  }

  @override
  void onDialogueChanged(
    int commandIndex,
    String speaker,
    String text,
    double timeMs,
  ) {
    dialogue.add((commandIndex, speaker, text, timeMs));
  }

  @override
  void onDecisionReached(
    int commandIndex,
    List<String> choices,
    String? chosenValue,
    double timeMs,
  ) {
    decisions.add((
      commandIndex,
      List<String>.of(choices),
      chosenValue,
      timeMs,
    ));
  }
}

Future<void> _step(
  StoryEngine engine,
  double totalMs, {
  double frameMs = 50,
}) async {
  // totalMs 与 frameMs 均以毫秒计。
  var elapsed = 0.0;
  while (elapsed < totalMs - 0.001) {
    elapsed += frameMs;
    await engine.stepFrame(Duration(microseconds: (elapsed * 1000).round()));
    await engine.drainMicrotasks();
    if (engine.state.choices.isNotEmpty && !engine.running) {
      unawaited(engine.choose(engine.state.choices.first.value));
      await engine.drainMicrotasks();
    }
  }
}

void main() {
  testWidgets('静止引擎停用 ticker，播放时按需启用', (tester) async {
    final engine = StoryEngine(
      StoryScript.parse('[name="甲"]甲乙'),
      typingInterval: const Duration(milliseconds: 80),
    );
    addTearDown(engine.dispose);
    expect(engine.hasActiveTicker, isFalse);
    await engine.start();
    expect(engine.hasActiveTicker, isTrue);
    await engine.setPaused(true);
    expect(engine.hasActiveTicker, isFalse);
  });
  test('播放设置作用于手动和普通自动速度', () {
    final engine = StoryEngine(
      StoryScript.parse('对白'),
      typingInterval: const Duration(milliseconds: 60),
      autoWaitSeconds: 3,
    );
    addTearDown(engine.dispose);
    expect(engine.currentSpeed.typingMs, 60);
    engine.setAutoMode('button_auto');
    expect(engine.currentSpeed.typingMs, 60);
    expect(engine.currentSpeed.autoWaitBase, 3);
    expect(engine.currentSpeed.autoWaitPerChar, 0);
    engine.setSpeedLevel(1);
    expect(engine.currentSpeed.typingMs, 15);
    expect(engine.currentSpeed.autoWaitBase, 1);
  });

  testWidgets('通讯窗口波形绑定当前发言角色并随暂停冻结', (tester) async {
    final initial = tester.binding.clock.now();
    final engine = StoryEngine(
      StoryScript.parse('''
[interlude(maskid="group_interclude_square_common", channel=3, char="伯塔尼")]
[interlude(channel=3, type=3, name="portrait")]
[name="伯塔尼"]报告正在推进
[name="其他角色"]收到
'''),
      elapsed: () => tester.binding.clock.now().difference(initial),
    );
    try {
      await engine.start();
      final frame = engine.state.interludes['3']!;
      expect(frame.voiceActive, isTrue);
      await tester.pump(const Duration(milliseconds: 64));
      expect(frame.voicePhase, greaterThan(0));
      await engine.setPaused(true);
      final pausedPhase = frame.voicePhase;
      await tester.pump(const Duration(milliseconds: 64));
      expect(frame.voicePhase, pausedPhase);
      await engine.setPaused(false);
      await engine.advance();
      await engine.advance();
      expect(engine.state.speaker, '其他角色');
      expect(frame.voiceActive, isFalse);
    } finally {
      engine.dispose();
    }
  });

  testWidgets('通讯窗口在角色切换时保持可见直到显式关闭', (tester) async {
    final engine = StoryEngine(
      StoryScript.parse('''
[interlude(maskid="group_interclude_square_common", channel=4, char="Raidian")]
[interlude(channel=4, type=3, name="portrait")]
[name="Raidian"]保持通讯
[interlude(channel=4, switch=false)]
[name="阿洛伊泽"]我还在通话
[interlude(channel=4, clear=true, tsduration=0)]
[name="阿洛伊泽"]通讯已关闭
'''),
    );
    try {
      await engine.start();
      final frame = engine.state.interludes['4']!;
      await engine.advance();
      await engine.advance();
      expect(engine.state.speaker, '阿洛伊泽');
      expect(frame.visible, isTrue);
      expect(engine.state.interludes['4'], same(frame));
      await engine.advance();
      await engine.advance();
      await tester.pump();
      expect(engine.state.speaker, '阿洛伊泽');
      expect(engine.state.interludes, isNot(contains('4')));
    } finally {
      engine.dispose();
    }
  });
  testWidgets('自动播放在逐字完成后等待配置时长', (tester) async {
    final initial = tester.binding.clock.now();
    final engine = StoryEngine(
      StoryScript.parse('[name="甲"]甲乙\n[name="甲"]第二句'),
      typingInterval: const Duration(milliseconds: 80),
      autoWaitSeconds: 2,
      elapsed: () => tester.binding.clock.now().difference(initial),
    );
    try {
      await engine.start();
      engine.setAutoMode('button_auto');
      await tester.pump(const Duration(milliseconds: 80));
      expect(engine.state.revealed, 1);
      await tester.pump(const Duration(milliseconds: 96));
      expect(engine.state.revealed, 2);
      await tester.pump(const Duration(milliseconds: 1900));
      expect(engine.state.text, '甲乙');
      await tester.pump(const Duration(milliseconds: 200));
      expect(engine.state.text, '第二句');
    } finally {
      engine.dispose();
    }
  });
  testWidgets('阻塞遮罩先完成；非阻塞背景动画与对白并行', (tester) async {
    final initial = tester.binding.clock.now();
    final engine = StoryEngine(
      StoryScript.parse('''
[Blocker(a=1, fadetime=0.1, block=true)]
[Background(image="snow", fadetime=1, block=false)]
[name="甲"]测试
'''),
      elapsed: () => tester.binding.clock.now().difference(initial),
    );
    try {
      final running = engine.start();
      await tester.pump(const Duration(milliseconds: 50));
      expect(engine.state.text, isEmpty);
      expect(engine.state.blockerAlpha, closeTo(.48, .001));
      await tester.pump(const Duration(milliseconds: 70));
      await running;
      expect(engine.state.text, '测试');
      expect(engine.state.blockerAlpha, 1);
      expect(engine.state.backgrounds.single.alpha, lessThan(1));
      await tester.pump(const Duration(milliseconds: 500));
      expect(engine.state.backgrounds.single.alpha, closeTo(.5, .03));
    } finally {
      engine.dispose();
    }
  });

  testWidgets('非阻塞移动与后续遮罩并行', (tester) async {
    final start = tester.binding.clock.now();
    final engine = StoryEngine(
      StoryScript.parse('''
[Character(name="left",name2="right")]
[CharacterAction(name="left",type="move",xpos=160,fadetime=0.3,block=false)]
[CharacterAction(name="right",type="move",xpos=50,fadetime=1,block=false)]
[Blocker(a=1,fadetime=0.1,block=true)]
结束
'''),
      elapsed: () => tester.binding.clock.now().difference(start),
    );
    try {
      final ready = engine.start();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(engine.state.blockerAlpha, 1);
      expect(engine.state.text, '结束');
      await ready;
      final right = engine.state.characters.singleWhere((c) => c.slot == 'r');
      expect(right.actionX, inExclusiveRange(0, 50));
      await tester.pump(const Duration(seconds: 1));
      expect(right.actionX, closeTo(50, .001));
    } finally {
      engine.dispose();
    }
  });
  testWidgets('暂停冻结动画，重播取消旧的等待，不会串到新剧情', (tester) async {
    final initial = tester.binding.clock.now();
    final engine = StoryEngine(
      StoryScript.parse('[Delay(time=1)]\n[name="甲"]结束'),
      elapsed: () => tester.binding.clock.now().difference(initial),
    );
    try {
      final original = engine.start();
      await tester.pump(const Duration(milliseconds: 200));
      await engine.setPaused(true);
      await tester.pump(const Duration(seconds: 2));
      expect(engine.state.text, isEmpty);
      await engine.setPaused(false);
      final replay = engine.restart();
      await tester.pump();
      await original;
      expect(engine.state.history, isEmpty);
      await tester.pump(const Duration(milliseconds: 1100));
      await replay;
      expect(engine.state.history, hasLength(1));
      expect(engine.state.text, '结束');
    } finally {
      engine.dispose();
    }
  });

  test('分支只执行所选值，空 Predicate 恢复公共剧情', () async {
    final engine = StoryEngine(
      StoryScript.parse('''
[Decision(options="左;右",values="1;2")]
[Predicate(references="1")]
[name="甲"]左边
[Predicate(references="2")]
[name="乙"]右边
[Predicate]
共同结尾
'''),
      typingInterval: Duration.zero,
    );
    addTearDown(engine.dispose);
    await engine.start();
    expect(engine.state.choices, hasLength(2));
    await engine.choose('2');
    expect(engine.state.text, '右边');
    await engine.advance();
    await engine.advance();
    expect(engine.state.text, '共同结尾');
    expect(engine.state.history.any((l) => l.text == '左边'), isFalse);
  });

  test('可注册扩展处理器，未知指令诊断后继续', () async {
    final engine = StoryEngine(
      StoryScript.parse('[NewEffect]\n[Extension]\n旁白'),
    );
    addTearDown(engine.dispose);
    var called = false;
    engine.register('extension', (_) async {
      called = true;
    });
    await engine.start();
    expect(called, isTrue);
    expect(engine.state.text, '旁白');
    expect(engine.warnings.single, contains('neweffect'));
  });

  testWidgets('旧版 Character 与新式 charslot 共享槽位和焦点', (tester) async {
    final engine = StoryEngine(
      StoryScript.parse('''
[Character(name="a",name2="b",focus=1,fadetime=0)]
[name="甲"]对话
[charslot(slot="right", focus="n")]
旁白
'''),
    );
    try {
      await engine.start();
      expect(engine.state.characters.map((c) => c.slot), ['l', 'r']);
      expect(engine.state.characters.last.brightness, .5);
      await engine.advance();
      await engine.advance();
      expect(engine.state.characters.every((c) => c.brightness == .5), isTrue);
      expect(engine.state.speaker, isEmpty);
    } finally {
      engine.dispose();
    }
  });

  testWidgets('charslot 的 isblock 等待位移动画结束', (tester) async {
    final start = tester.binding.clock.now();
    final engine = StoryEngine(
      StoryScript.parse('''
[charslot(slot="m", name="char_a")]
[charslot(slot="m", posto="100,0", duration=.2, isblock=true)]
[name="甲"]到达
'''),
      typingInterval: Duration.zero,
      elapsed: () => tester.binding.clock.now().difference(start),
    );
    // addTearDown 晚于 testWidgets 的 pending timer 校验，
    // 引擎的 16ms 周期 ticker 必须在测试体内 dispose（同文件其他用例）。
    try {
      final playback = engine.start();
      await tester.pump(const Duration(milliseconds: 100));
      expect(engine.state.text, isEmpty);
      expect(engine.state.characters.single.actionX, lessThan(100));

      await tester.pump(const Duration(milliseconds: 150));
      await playback;
      expect(engine.state.characters.single.actionX, 100);
      expect(engine.state.text, '到达');
    } finally {
      engine.dispose();
    }
  });

  test('charslot char_empty 只清除指定槽位', () async {
    final engine = StoryEngine(
      StoryScript.parse('''
[charslot(slot="l", name="char_l")]
[charslot(slot="m", name="char_m")]
[charslot(slot="m", name="char_empty")]
[name="甲"]继续
'''),
      typingInterval: Duration.zero,
    );
    addTearDown(engine.dispose);

    await engine.start();
    expect(engine.state.characters.map((character) => character.slot), ['l']);
  });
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

    final current = engine.state.characters.firstWhere(
      (c) => c.name == 'local_demo',
    );
    expect(current.actionY, closeTo(300, 5));
    expect(current.contentAlpha, closeTo(0.5, 0.02));
    expect(engine.state.speaker, isEmpty);

    await engine.stepFrame(const Duration(milliseconds: 2000));
    expect(
      engine.state.characters.where((c) => c.name == 'avg_doc_1'),
      isEmpty,
    );
    expect(current.actionY, closeTo(500, 1e-6));
    expect(current.contentAlpha, closeTo(1.0, 1e-6));
    expect(engine.state.speaker, '博士');
  });

  test('停顿点可索引，并在 seek 时重建默认分支状态', () async {
    final engine = StoryEngine(
      StoryScript.parse('''
[name="甲"]第一句
[Decision(options="左;&禁用;右",values="1;2;3")]
[Predicate(references="1")]
[name="乙"]左分支
[Predicate(references="3")]
[name="丙"]右分支
[Predicate]
[name="丁"]结尾
'''),
      typingInterval: Duration.zero,
    );
    addTearDown(engine.dispose);

    expect(engine.stopPoints.map((point) => point.kind), [
      'dialogue',
      'choice',
      'dialogue',
      'dialogue',
      'dialogue',
    ]);
    expect(engine.progress, 0);

    final reached = await engine.seekToStop(engine.stopPoints.last);

    expect(reached, isTrue);
    expect(engine.state.text, '结尾');
    expect(engine.state.history.map((line) => line.text), ['第一句', '左分支', '结尾']);
    expect(engine.state.choices, isEmpty);
    expect(engine.progress, closeTo(1, 1 / 8));
  });
  test('停顿点预扫描会随剧情推进更新背景与立绘', () {
    final engine = StoryEngine(
      StoryScript.parse('''
[Background(image="room_a")]
[Character(name="char_a")]
[name="甲"]第一句
[Background(image="room_b")]
[Character(name="char_b")]
[name="乙"]第二句
'''),
      typingInterval: Duration.zero,
    );
    addTearDown(engine.dispose);

    final points = engine.stopPoints;
    expect(points.map((point) => point.background), ['room_a', 'room_b']);
    expect(points.first.characters.single.name, 'char_a');
    expect(points.last.characters.single.name, 'char_b');
  });

  test('A1 回归：BackgroundTween 不清空缩影背景', () {
    final engine = StoryEngine(
      StoryScript.parse('''
[Background(image="room_a", screenadapt="showall")]
[name="甲"]第一句
[BackgroundTween(duration=1)]
[name="乙"]第二句
'''),
      typingInterval: Duration.zero,
    );
    addTearDown(engine.dispose);

    final points = engine.stopPoints;
    expect(points, hasLength(2));
    expect(points.last.background, 'room_a');
    expect(points.last.backgroundFit, 'showall');
  });

  test('A2 回归：default 模式可 seek 到 endtip 停顿点', () async {
    final engine = StoryEngine(
      StoryScript.parse('[name="甲"]正文\n[endtip]尾句'),
      typingInterval: Duration.zero,
    );
    addTearDown(engine.dispose);
    expect(engine.autoMode, 'default');

    final endtipPoint = engine.stopPoints.last;
    expect(endtipPoint.text, '尾句');
    expect(await engine.seekToStop(endtipPoint), isTrue);
    expect(engine.state.text, '尾句');
    expect(engine.state.dialogueVisible, isTrue);
  });

  test('A3 回归：seek 穿过 warp 回环时中止并返回 false', () async {
    final engine = StoryEngine(
      StoryScript.parse('''
[label(name="loop")]
[name="甲"]第一句
[warp(name="loop")]
[name="乙"]结束
'''),
      typingInterval: Duration.zero,
    );
    addTearDown(engine.dispose);

    final target = engine.stopPoints.last;
    expect(target.text, '结束');
    // 回跳型 warp 会让重放永不收敛；步数上限兜底，不挂死、如实失败。
    expect(await engine.seekToStop(target), isFalse);
  });

  test('无阻塞 warp 回跳死循环在有限步内安全中止且轨迹有界', () async {
    final engine = StoryEngine(
      StoryScript.parse('''
[label(name="loop")]
[warp(name="loop")]
'''),
      typingInterval: Duration.zero,
    );
    addTearDown(engine.dispose);

    await engine.start();
    expect(engine.advanceLoopAborted, isTrue);
    expect(engine.running, isFalse);
    expect(engine.finished, isFalse);
    expect(engine.waitingInput, isFalse);
    expect(engine.warnings, contains('检测到可能的跳转死循环，已中止继续推进'));
    expect(engine.executedCommandIndices.length, lessThanOrEqualTo(2000));

    final traceLength = engine.executedCommandIndices.length;
    await engine.advance();
    expect(engine.executedCommandIndices.length, traceLength);
  });

  test('死循环中止后跳过节点可恢复后续对白', () async {
    final engine = StoryEngine(
      StoryScript.parse('''
[label(name="loop")]
[warp(name="loop")]
[skipnode]
[name="甲"]恢复后的对白
'''),
      typingInterval: Duration.zero,
    );
    addTearDown(engine.dispose);

    await engine.start();
    expect(engine.advanceLoopAborted, isTrue);
    expect(engine.state.dialogueVisible, isFalse);
    expect(engine.canSkipNode, isTrue);

    await engine.skipNode();
    await pumpEventQueue();
    expect(engine.advanceLoopAborted, isFalse);
    expect(engine.state.dialogueVisible, isTrue);
    expect(engine.state.text, '恢复后的对白');
  });

  test('seek 可回退到已读停顿点并重建历史', () async {
    final engine = StoryEngine(
      StoryScript.parse('[name="甲"]第一句\n[name="乙"]第二句\n[name="丙"]第三句'),
      typingInterval: Duration.zero,
    );
    addTearDown(engine.dispose);

    expect(await engine.seekToStop(engine.stopPoints.last), isTrue);
    expect(engine.state.text, '第三句');
    expect(await engine.seekToStop(engine.stopPoints.first), isTrue);
    expect(engine.state.text, '第一句');
    expect(engine.state.history.map((line) => line.text), ['第一句']);
    expect(engine.progress, closeTo(1 / 3, .01));
  });

  test('seek 后生成的断点可保存并沿 trace 往返恢复', () async {
    final script = StoryScript.parse(
      '[name="甲"]第一句\n[Decision(options="右;左",values="2;1")]\n[Predicate(references="2")]\n[name="乙"]右边\n[Predicate]\n[name="丙"]结尾',
    );
    final engine = StoryEngine(script, typingInterval: Duration.zero);
    final restored = StoryEngine(script, typingInterval: Duration.zero);
    addTearDown(engine.dispose);
    addTearDown(restored.dispose);

    expect(await engine.seekToStop(engine.stopPoints.last), isTrue);
    expect(engine.state.text, '结尾');
    final checkpoint = engine.checkpoint;
    expect(checkpoint, isNotNull);

    await restored.restore(checkpoint!);
    expect(restored.state.text, '结尾');
    expect(restored.state.history.map((line) => line.text), [
      '第一句',
      '右边',
      '结尾',
    ]);
  });

  test('重放路径上的全禁用 decision 使 seek 失败返回 false', () async {
    final engine = StoryEngine(
      StoryScript.parse('''
[name="甲"]第一句
[Decision(options="&锁甲;锁乙",values="1;2")]
[Predicate(references="1")]
[name="乙"]第二句
'''),
      typingInterval: Duration.zero,
    );
    addTearDown(engine.dispose);

    final target = engine.stopPoints.last;
    expect(target.text, '第二句');
    // 目标在 decision 之后，重放路径上没有可选分支，如实失败。
    expect(await engine.seekToStop(target), isFalse);
  });

  test('multiline 停顿点可 seek 并重放到首段', () async {
    final engine = StoryEngine(
      StoryScript.parse('''
[name="甲"]引导句
[multiline(name="甲")]多行第一段
[multiline(name="甲", end=true)]多行第二段
[name="甲"]收尾句
'''),
      typingInterval: Duration.zero,
    );
    addTearDown(engine.dispose);

    final multilinePoint = engine.stopPoints.firstWhere(
      (p) => p.kind == 'multiline',
    );
    expect(multilinePoint.text, '多行第一段');
    expect(await engine.seekToStop(multilinePoint), isTrue);
    expect(engine.state.text, '多行第一段');
    expect(engine.state.dialogueVisible, isTrue);
  });

  test('摘要记录黑幕标记、focus 压暗与序号', () {
    final engine = StoryEngine(
      StoryScript.parse('''
[Blocker(a=1)]
[name="甲"]黑幕中
[Blocker(a=0)]
[Character(name="a",name2="b",focus=1,fadetime=0)]
[name="乙"]聚光句
'''),
      typingInterval: Duration.zero,
    );
    addTearDown(engine.dispose);

    final points = engine.stopPoints;
    expect(points, hasLength(2));
    expect(points.first.blockerDark, isTrue);
    expect(points.last.blockerDark, isFalse);
    // focus=1：左亮右暗（旧版 Character 语义）。
    expect(points.last.characters.map((c) => '${c.slot}:${c.brightness}'), [
      'l:1.0',
      'r:0.5',
    ]);
    expect(points.first.ordinal, 1);
    expect(points.last.ordinal, 2);
  });

  group('StoryEngineObserver 回调契约', () {
    const source = '''
[delay(time=0.2)]
[name="甲"]你好
[decision(options="A;B", values="1;2")]
[name="阿米娅"]结束
''';

    test('观察者按逻辑时间记录指令、对白与分支，且重入次数随重建递增', () async {
      final observer = _RecordingObserver();
      final engine = StoryEngine(
        StoryScript.parse(source),
        manualClock: true,
        typingInterval: Duration.zero,
        autoWaitSeconds: 0,
        observer: observer,
      );
      addTearDown(engine.dispose);
      engine.setAutoMode('button_auto');
      unawaited(engine.start());
      await engine.drainMicrotasks();
      await _step(engine, 1200);

      expect(
        observer.starts.map((e) => e.$1),
        containsAllInOrder([0, 1, 2, 3]),
      );
      expect(
        observer.dialogue.map((e) => e.$2),
        containsAllInOrder(['甲', '阿米娅']),
      );
      expect(observer.dialogue.first.$3, '你好');
      expect(observer.dialogue.first.$4, closeTo(200, 60));

      final delayReturn = observer.returns.firstWhere((e) => e.$1 == 0);
      expect(delayReturn.$2, closeTo(200, 60));
      expect(delayReturn.$3, isFalse);
      expect(delayReturn.$4, 1);

      final decisionEvents = observer.decisions
          .where((e) => e.$1 == 2)
          .toList();
      expect(decisionEvents.length, 2);
      expect(decisionEvents.first.$2, ['1', '2']);
      expect(decisionEvents.first.$3, isNull);
      expect(decisionEvents.last.$3, '1');

      final dialogueReturn = observer.returns.where((e) => e.$1 == 1).last;
      expect(dialogueReturn.$3, isTrue, reason: '对白应标记为阻塞等待');
      expect(engine.finished, isTrue);

      // 重建到 index 1 会重放 index 0，并触发递增的 reentryCount。
      final rebuilt = await engine.rebuildBefore(1);
      expect(rebuilt, isTrue);
      final replayed = observer.starts.where((e) => e.$1 == 0).toList();
      expect(replayed.last.$3, 2);
      final replayedReturn = observer.returns.where((e) => e.$1 == 0).last;
      expect(replayedReturn.$4, 2);
    });

    test('未知标签触发 onCommandSkipped 且不改变既有执行结果', () async {
      final observer = _RecordingObserver();
      final script = StoryScript.parse('''
[name="甲"]前
[unknownthing(foo="bar")]
[name="乙"]后
''');
      final engine = StoryEngine(
        script,
        manualClock: true,
        typingInterval: Duration.zero,
        autoWaitSeconds: 0,
        observer: observer,
      );
      addTearDown(engine.dispose);
      engine.setAutoMode('button_auto');
      unawaited(engine.start());
      await engine.drainMicrotasks();
      await _step(engine, 1500);

      expect(observer.skipped.length, 1);
      expect(observer.skipped.single.$1, 1);
      expect(observer.skipped.single.$3, 'unsupported_tag');
      expect(engine.finished, isTrue);
    });

    test('无观察者与有观察者的引擎最终状态一致', () async {
      Future<(bool, int, String)> run(StoryEngineObserver? observer) async {
        final engine = StoryEngine(
          StoryScript.parse(source),
          manualClock: true,
          typingInterval: Duration.zero,
          autoWaitSeconds: 0,
          observer: observer,
        );
        engine.setAutoMode('button_auto');
        unawaited(engine.start());
        await engine.drainMicrotasks();
        await _step(engine, 1200);
        final result = (engine.finished, engine.cursor, engine.state.text);
        engine.dispose();
        return result;
      }

      final plain = await run(null);
      final watched = await run(_RecordingObserver());
      expect(watched, plain);
    });
  });
}

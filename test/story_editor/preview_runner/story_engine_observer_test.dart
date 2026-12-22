import 'dart:async';

import 'package:arknights_story_player/story_editor/preview_runner/story_engine_observer.dart';
import 'package:arknights_story_player/story_player/runtime/story_engine.dart';
import 'package:arknights_story_player/story_player/script.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingObserver implements StoryEngineObserver {
  final List<String> events = [];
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
    events.add('start:$commandIndex:${command.tag}:$reentryCount');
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
    events.add('return:$commandIndex:$blocking:$reentryCount');
    returns.add((commandIndex, timeMs, blocking, reentryCount));
  }

  @override
  void onCommandSkipped(
    int commandIndex,
    StoryCommand command,
    double timeMs,
    String reason,
  ) {
    events.add('skip:$commandIndex:$reason');
    skipped.add((commandIndex, timeMs, reason));
  }

  @override
  void onDialogueChanged(
    int commandIndex,
    String speaker,
    String text,
    double timeMs,
  ) {
    events.add('dialogue:$commandIndex:$speaker:$text');
    dialogue.add((commandIndex, speaker, text, timeMs));
  }

  @override
  void onDecisionReached(
    int commandIndex,
    List<String> choices,
    String? chosenValue,
    double timeMs,
  ) {
    events.add('decision:$commandIndex:$choices:$chosenValue');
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

    expect(observer.starts.map((e) => e.$1), containsAllInOrder([0, 1, 2, 3]));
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

    final decisionEvents = observer.decisions.where((e) => e.$1 == 2).toList();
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
      await _step(engine, 1.2);
      final result = (engine.finished, engine.cursor, engine.state.text);
      engine.dispose();
      return result;
    }

    final plain = await run(null);
    final watched = await run(_RecordingObserver());
    expect(watched, plain);
  });
}

import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/timeline/editor_timeline.dart';
import 'package:arknights_story_player/story_player/script.dart';
import 'package:flutter_test/flutter_test.dart';

const _background = (kind: TrackKind.background, id: '');
const _music = (kind: TrackKind.music, id: '');
const _left = (kind: TrackKind.character, id: 'l');
const _sound = (kind: TrackKind.sound, id: 'weather');
const _effect = (kind: TrackKind.effect, id: '2');

void main() {
  test('官方格式导入按指令列还原背景、BGM、差分、分支和等待', () {
    final project = EditorProject.fromScript(
      '轨道',
      StoryScript.parse('''
[Background(image="scene_a", x=4)]
[PlayMusic(key="theme_a")]
[CharSlot(slot="l", name="actor#1")]
[name="甲"]出发。
[CharSlot(slot="l", name="actor#2", posto="30,0")]
[BackgroundTween(xto=12)]
[Delay(time=1)]
[Decision(options="前进;停留", values="1;2")]
[StopMusic(fadetime=2)]
[Background(image="scene_b")]
[name="乙"]到了。
'''),
    );
    final timeline = EditorTimeline.of(project, 0);
    final compiled = project.compile();
    expect(
      timeline.columns.map((column) => column.globalEnd),
      List.generate(11, (i) => i + 1),
    );
    for (final column in timeline.columns) {
      final address = column.address;
      expect(
        column.globalEnd,
        compiled.ranges[(address.scene, address.beat)]!.$1 +
            address.command +
            1,
      );
    }
    expect(
      timeline.tracks[_background]!.map(
        (span) => (span.start, span.end, span.initial.label),
      ),
      [(0, 5, 'scene_a'), (5, 9, 'scene_a'), (9, 11, 'scene_b')],
    );
    expect(timeline.spanAt(_background, 6)!.at(6).command.value('x'), '12');
    expect(timeline.tracks[_music]!.map((span) => (span.start, span.end)), [
      (1, 8),
    ]);
    expect(timeline.tracks[_left]!.single.markers.single.$1, 4);
    expect(timeline.spanAt(_left, 4)!.at(4).label, 'actor#2');
    expect(timeline.ticks.map((tick) => tick.column), [3, 6, 7, 10]);
    expect(timeline.ticks.first.speaker, '甲');
    expect(identical(timeline, EditorTimeline.of(project, 0)), isTrue);
  });

  test('导入的旁白、多段对白、结束提示和对白框清除均有刻度', () {
    final project = EditorProject.fromScript(
      '轨道',
      StoryScript.parse('''
[Aside]旁白
[Multiline(name="甲", end=true)]多段对白
[EndTip]结束提示内容
[Dialog(name="乙")]对白
[Dialog]
'''),
    );
    final timeline = EditorTimeline.of(project, 0);
    expect(
      timeline.ticks.map((tick) => (tick.column, tick.label, tick.speaker)),
      [
        (0, '旁白', ''),
        (1, '多段对白', '甲'),
        (2, '结束提示内容', ''),
        (3, '对白', '乙'),
        (4, '清除对白框', ''),
      ],
    );
  });
  test('跨幕继承、空分镜、按通道/图层清除和固化', () {
    final project = EditorProject.create('轨道').copyWith(
      scenes: const [
        EditorScene('前幕', [
          StoryBeat('建立状态', [
            EditCommand('background', {'image': 'scene_a'}),
            EditCommand('playmusic', {'key': 'theme_a'}),
            EditCommand('playsound', {
              'key': 'wind',
              'channel': 'weather',
              'loop': 'true',
            }),
            EditCommand('bgeffect', {'name': 'rain', 'layer': '2'}),
          ]),
        ]),
        EditorScene('当前幕', [
          StoryBeat('空镜'),
          StoryBeat('更新状态', [
            EditCommand('playsound', {'key': 'rumble', 'channel': 'weather'}),
            EditCommand('bgeffect', {'layer': '2'}),
            EditCommand('background', {'image': 'scene_b'}),
          ]),
        ]),
      ],
    );
    final timeline = EditorTimeline.of(project, 1);
    const source = (scene: 0, beat: 0, command: 0);
    expect(timeline.columns.first.globalEnd, 4);
    expect(timeline.insertAfter(0), (scene: 1, beat: 0, command: 0));
    expect(timeline.incoming[_background]!.source, source);
    expect(timeline.stateBeforeBeat(1)[_background]!.source, source);
    expect(timeline.affectedBeats(source), {0, 1});
    expect(timeline.spanAt(_sound, 0)!.initial.label, 'wind');
    expect(timeline.spanAt(_sound, 1), isNull);
    expect(timeline.events[_sound]!.single.$2.label, 'rumble');
    expect(timeline.spanAt(_effect, 2), isNull);
    expect(timeline.spanAt(_music, 3)!.initial.label, 'theme_a');
    expect(clearTrack(_effect)!.args, {'layer': '2'});

    final frozen = timeline.freeze(0);
    final updated = project.copyWith(
      scenes: [
        project.scenes[0],
        EditorScene('当前幕', [
          StoryBeat('空镜', frozen),
          project.scenes[1].beats[1],
        ]),
      ],
    );
    final rebuilt = EditorTimeline.of(updated, 1);
    final column = rebuilt.columnOf(0, -1);
    for (final slot in [_background, _music, _sound, _effect]) {
      expect(
        rebuilt.spanAt(slot, column)!.at(column).label,
        timeline.incoming[slot]!.label,
      );
      expect(rebuilt.spanAt(slot, column)!.at(column).source.scene, 1);
    }
  });

  test('固化跨幕立绘时保留聚焦和位置', () {
    final project = EditorProject.create('立绘').copyWith(
      scenes: const [
        EditorScene('前幕', [
          StoryBeat('入场', [
            EditCommand('character', {'name': 'actor_a', 'name2': 'actor_b'}),
            EditCommand('charslot', {
              'slot': 'l',
              'posto': '40,20',
              'focus': 'l',
            }),
            EditCommand('charslot', {'slot': 'r', 'focus': 'r'}),
          ]),
        ]),
        EditorScene('当前幕', [StoryBeat('继承')]),
      ],
    );
    final timeline = EditorTimeline.of(project, 1);
    final frozen = timeline.freeze(0);
    final characters = frozen.where(
      (c) => c.tag == 'charslot' && c.value('name').isNotEmpty,
    );
    expect(
      characters.map(
        (c) => (
          c.value('slot'),
          c.value('name'),
          c.value('posto'),
          c.value('focus'),
        ),
      ),
      [('l', 'actor_a', '40,20', 'r'), ('r', 'actor_b', '', 'r')],
    );
  });

  test('镜头滤镜、持续/瞬时震动、景深与幕布的轨道投影、裁尾与跨幕固化', () {
    const graySlot = (kind: TrackKind.camera, id: 'grayscale');
    const inverseSlot = (kind: TrackKind.camera, id: 'inverse');
    const shakeSlot = (kind: TrackKind.camera, id: 'shake');
    const focusBgSlot = (kind: TrackKind.camera, id: 'focus:bg');
    const topCurtainSlot = (kind: TrackKind.curtain, id: '0');

    final project = EditorProject.create('镜头轨道').copyWith(
      scenes: const [
        EditorScene('前幕', [
          StoryBeat('建立镜头状态', [
            EditCommand('cameraeffect', {
              'effect': 'Grayscale',
              'amount': '0.8',
              'keep': 'true',
              'fadetime': '0.4',
            }),
            EditCommand('cameraeffect', {
              'effect': 'Colorinverse',
              'keep': 'true',
            }),
            EditCommand('camerashake', {
              'duration': '-1',
              'xstrength': '15',
              'ystrength': '15',
            }),
            EditCommand('focusout', {
              'type': 'bg',
              'from': '0',
              'to': '0.75',
              'duration': '0.5',
            }),
            EditCommand('curtain', {
              'direction': '0',
              'fillfrom': '0',
              'fillto': '0.15',
              'fadetime': '0.4',
            }),
          ]),
        ]),
        EditorScene('当前幕', [
          StoryBeat('继承与清除', [
            EditCommand('camerashake', {'stop': 'true'}),
            EditCommand('camerashake', {'duration': '0.5', 'xstrength': '20'}),
            EditCommand('focusout', {
              'type': 'bg',
              'to': '0',
              'duration': '0.3',
            }),
            EditCommand('curtain', {'fadetime': '0.4'}),
          ]),
        ]),
      ],
    );

    final timeline = EditorTimeline.of(project, 1);
    expect(trackSlotLabel(graySlot), '镜头 灰度');
    expect(trackSlotLabel(focusBgSlot), '景深 背景');
    expect(trackSlotLabel(topCurtainSlot), '幕布 上');

    expect(timeline.incoming[graySlot]!.label, '灰度 80%');
    expect(timeline.incoming[inverseSlot]!.label, '反色');
    expect(timeline.incoming[shakeSlot]!.label, '持续震动');
    expect(timeline.incoming[focusBgSlot]!.label, '模糊 75%');
    expect(timeline.incoming[topCurtainSlot]!.label, '占比 15%');

    // 列 0 停止震动，列 1 产生有限震动事件，列 2 恢复清晰，列 3 清除全部幕布
    expect(timeline.spanAt(shakeSlot, 0), isNull);
    expect(timeline.events[shakeSlot]!.map((e) => e.$2.label), [
      '停止震动',
      '震动 0.5s',
    ]);
    expect(timeline.spanAt(focusBgSlot, 2), isNull);
    expect(timeline.spanAt(topCurtainSlot, 3), isNull);

    // 裁尾清除指令正确生成
    expect(clearTrack(graySlot)!.args['keep'], 'false');
    expect(clearTrack(inverseSlot)!.args['effect'], 'Colorinverse');
    expect(clearTrack(shakeSlot)!.args['stop'], 'true');
    expect(clearTrack(focusBgSlot)!.args, {
      'type': 'bg',
      'to': '0',
      'duration': '0',
    });
    expect(clearTrack(topCurtainSlot)!.args['fillto'], '0');

    // 固化在列 0 前（仍处于跨幕继承态，在列 0 执行了 stop shake，故仅灰度/反色/景深/幕布活跃）
    final frozen = timeline.freeze(0);
    final frozenCurtain = frozen.lastWhere((c) => c.tag == 'curtain');
    expect(frozenCurtain.value('direction'), '0');
    expect(frozenCurtain.value('fillfrom'), '0.15');
    expect(frozenCurtain.value('fillto'), '0.15');
    expect(frozenCurtain.value('fadetime'), '0');
    final frozenGray = frozen.firstWhere(
      (c) => c.tag == 'cameraeffect' && c.value('effect') == 'Grayscale',
    );
    expect(frozenGray.value('fadetime'), '0');
    final frozenFocus = frozen.firstWhere((c) => c.tag == 'focusout');
    expect(frozenFocus.value('from'), isEmpty);
    expect(frozenFocus.value('duration'), '0');
    // 未激活的持续震动在固化时写入停止指令，防止上游泄露
    expect(
      frozen.any((c) => c.tag == 'camerashake' && c.value('stop') == 'true'),
      isTrue,
    );
  });

  test('立绘切入轨道投影、属性继承、裁尾与扩展参数固化', () {
    const cutin1 = (kind: TrackKind.cutin, id: '1');
    const cutin2 = (kind: TrackKind.cutin, id: '2');

    final project = EditorProject.create('切入与扩展参数').copyWith(
      scenes: const [
        EditorScene('前幕', [
          StoryBeat('创建切入与动作', [
            EditCommand('charactercutin', {
              'widgetid': '1',
              'name': 'char_002_amiya',
              'offsetx': '-100',
              'width': '220',
              'fadetime': '0.4',
            }),
            EditCommand('charactercutin', {
              'widgetid': '2',
              'name': 'char_003_kalts',
              'offsetx': '120',
              'fadetime': '0.4',
            }),
            EditCommand('charslot', {
              'slot': 'm',
              'name': 'char_002_amiya',
              'action': 'shake',
              'power': '15',
              'times': '8',
              'afrom': '0',
              'ato': '0.6',
              'duration': '0.5',
            }),
            EditCommand('blocker', {
              'style': 'slider',
              'inverse': 'true',
              'afrom': '0',
              'a': '0.8',
              'fadetime': '0.5',
            }),
          ]),
        ]),
        EditorScene('当前幕', [
          StoryBeat('更新与关闭', [
            EditCommand('charactercutin', {
              'widgetid': '1',
              'name': 'char_002_amiya#2',
            }),
            EditCommand('charactercutin', {'widgetid': '2', 'name': ''}),
          ]),
        ]),
      ],
    );

    final timeline = EditorTimeline.of(project, 1);
    expect(trackSlotLabel(cutin1), '切入 1');
    expect(timeline.incoming[cutin1]!.label, 'char_002_amiya');
    expect(timeline.incoming[cutin2]!.label, 'char_003_kalts');

    // 列 0 更新切入 1 保留前序 offsetx/width，列 1 关闭切入 2
    final updated = timeline.spanAt(cutin1, 0)!.at(0);
    expect(updated.label, 'char_002_amiya#2');
    expect(updated.command.value('offsetx'), '-100');
    expect(updated.command.value('width'), '220');
    expect(timeline.spanAt(cutin2, 1), isNull);

    // clearTrack 与 trackMaterialCommand
    expect(clearTrack(cutin1)!.args, {'widgetid': '1', 'fadetime': '0'});
    expect(
      trackMaterialCommand(cutin1, 'char_002_amiya')!.tag,
      'charactercutin',
    );

    // 固化在列 1：切入 1 保留且 fadetime=0，切入 2 输出关闭指令，
    // charslot 移除非 zoom 动作参数并把 afrom 固化为 ato，blocker 移除 afrom。
    final frozen = timeline.freeze(1);
    final activeCutin = frozen.firstWhere(
      (c) =>
          c.tag == 'charactercutin' &&
          c.value('widgetid') == '1' &&
          c.value('name').isNotEmpty,
    );
    expect(activeCutin.value('fadetime'), '0');
    expect(activeCutin.value('offsetx'), '-100');
    expect(
      frozen.any(
        (c) =>
            c.tag == 'charactercutin' &&
            c.value('widgetid') == '2' &&
            c.value('name').isEmpty,
      ),
      isTrue,
    );
    final settledChar = frozen.firstWhere(
      (c) => c.tag == 'charslot' && c.value('name').isNotEmpty,
    );
    expect(settledChar.value('action'), isEmpty);
    expect(settledChar.value('power'), isEmpty);
    expect(settledChar.value('times'), isEmpty);
    expect(settledChar.value('afrom'), '0.6');
    expect(settledChar.value('ato'), '0.6');

    final settledBlocker = frozen.firstWhere((c) => c.tag == 'blocker');
    expect(settledBlocker.value('style'), 'slider');
    expect(settledBlocker.value('inverse'), 'true');
    expect(settledBlocker.value('afrom'), isEmpty);
  });

  test('右柄可缩短、后移专属退场指令并保留参数，拉至幕尾或下一段前自动移除', () {
    final project = EditorProject.create('右柄拉长').copyWith(
      scenes: const [
        EditorScene('第一幕', [
          StoryBeat('第一镜', [
            EditCommand('playmusic', {'key': 'theme_a'}),
            EditCommand('dialogue', {'name': '甲', 'text': '句 1'}),
            EditCommand('stopmusic', {'fadetime': '2'}),
            EditCommand('dialogue', {'name': '甲', 'text': '句 2'}),
            EditCommand('dialogue', {'name': '甲', 'text': '句 3'}),
          ]),
        ]),
      ],
    );
    final timeline = EditorTimeline.of(project, 0);
    final span = timeline.tracks[_music]!.single;
    expect(span.start, 0);
    expect(span.end, 2);
    expect(span.endInfo.kind, SpanEndKind.dedicatedClear);

    // clearCol=2，跳过列 3（原地未动），合法边界为 1（左缩）、4（覆句 2）、5（移除退场至幕尾）
    final bounds = timeline.resizeBounds(span, TimelineResizeEdge.end);
    expect(bounds.validBoundaries, [1, 4, 5]);
    expect(bounds.canMoveLeft, isTrue);
    expect(bounds.canMoveRight, isTrue);

    // 左缩复用原 stopmusic（保留 fadetime=2）
    final shrinkPlan = timeline.planResize(span, TimelineResizeEdge.end, 1)!;
    expect(shrinkPlan.actionKind, TimelineResizeActionKind.moveClear);
    expect(shrinkPlan.removeAddress, (scene: 0, beat: 0, command: 2));
    expect(shrinkPlan.insertAddress, (scene: 0, beat: 0, command: 1));
    expect(shrinkPlan.insertCommand!.value('fadetime'), '2');
    expect(shrinkPlan.nextSelectedSource, (scene: 0, beat: 0, command: 0));

    // 右拉至列 4（覆盖句 2，后移退场指令）
    final extendPlan = timeline.planResize(span, TimelineResizeEdge.end, 4)!;
    expect(extendPlan.actionKind, TimelineResizeActionKind.moveClear);
    expect(extendPlan.removeAddress, (scene: 0, beat: 0, command: 2));
    expect(extendPlan.insertAddress, (scene: 0, beat: 0, command: 4));
    expect(extendPlan.insertCommand!.value('fadetime'), '2');
    expect(extendPlan.removesTimedClear, isFalse);

    // 拉至幕尾移除退场指令并标记 removesTimedClear
    final removePlan = timeline.planResize(span, TimelineResizeEdge.end, 5)!;
    expect(removePlan.actionKind, TimelineResizeActionKind.removeClear);
    expect(removePlan.removeAddress, (scene: 0, beat: 0, command: 2));
    expect(removePlan.insertAddress, isNull);
    expect(removePlan.removesTimedClear, isTrue);

    // 1 列短片段后紧跟退场指令且紧贴同轨下一段：右柄可用且右拖 1 格即移除退场无缝衔接
    final shortProject = EditorProject.create('短段拉长').copyWith(
      scenes: const [
        EditorScene('第一幕', [
          StoryBeat('第一镜', [
            EditCommand('background', {'image': 'bg_a'}),
            EditCommand('background', {'image': ''}),
            EditCommand('background', {'image': 'bg_b'}),
          ]),
        ]),
      ],
    );
    final shortTimeline = EditorTimeline.of(shortProject, 0);
    final shortSpan = shortTimeline.tracks[_background]!.first;
    final shortBounds = shortTimeline.resizeBounds(
      shortSpan,
      TimelineResizeEdge.end,
    );
    expect(shortBounds.canResize, isTrue);
    expect(shortBounds.validBoundaries, [2]);
    expect(shortBounds.blockedReasonFor(2.6), contains('同轨下一段'));
    final joinPlan = shortTimeline.planResize(
      shortSpan,
      TimelineResizeEdge.end,
      2,
    )!;
    expect(joinPlan.actionKind, TimelineResizeActionKind.removeClear);
    expect(joinPlan.removeAddress, (scene: 0, beat: 0, command: 1));
  });

  test('右柄遇多轨全清、同轨下一段、瞬时事件时阻挡延长并提示原因', () {
    final project = EditorProject.create('右柄阻挡').copyWith(
      scenes: const [
        EditorScene('第一幕', [
          StoryBeat('第一镜', [
            EditCommand('charslot', {'slot': 'l', 'name': 'actor_a'}),
            EditCommand('playsound', {
              'key': 'wind',
              'channel': 'weather',
              'loop': 'true',
            }),
            EditCommand('background', {'image': 'bg_a'}),
            EditCommand('charslot'),
            EditCommand('playsound', {'key': 'hit', 'channel': 'weather'}),
            EditCommand('background', {'image': 'bg_b'}),
            EditCommand('dialogue', {'name': '甲', 'text': '后续'}),
          ]),
        ]),
      ],
    );
    final timeline = EditorTimeline.of(project, 0);

    // 立绘被无参 charslot 全清截断：不可向右越过，但可向左缩短
    final charSpan = timeline.tracks[_left]!.single;
    expect(charSpan.endInfo.kind, SpanEndKind.sharedClear);
    final charBounds = timeline.resizeBounds(charSpan, TimelineResizeEdge.end);
    expect(charBounds.canMoveRight, isFalse);
    expect(charBounds.canMoveLeft, isTrue);
    expect(charBounds.blockedReasonFor(charSpan.end + 1.0), contains('全轨清除'));

    // 循环音效被同通道单次音效冲掉：不可向右越过
    final soundSpan = timeline.tracks[_sound]!.single;
    expect(soundSpan.endInfo.kind, SpanEndKind.trackEvent);
    final soundBounds = timeline.resizeBounds(
      soundSpan,
      TimelineResizeEdge.end,
    );
    expect(soundBounds.canMoveRight, isFalse);
    expect(soundBounds.blockedReasonFor(soundSpan.end + 1.0), contains('瞬时事件'));

    // 背景紧贴下一段背景：不可向右覆盖
    final bgSpan = timeline.tracks[_background]!.first;
    expect(bgSpan.endInfo.kind, SpanEndKind.nextSpan);
    final bgBounds = timeline.resizeBounds(bgSpan, TimelineResizeEdge.end);
    expect(bgBounds.canMoveRight, isFalse);
    expect(bgBounds.blockedReasonFor(bgSpan.end + 1.0), contains('下一段'));
  });

  test('左柄可提前/延后单轨起点、紧贴前段滚动编辑，并正确拦截非法依赖与跨幕继承', () {
    final project = EditorProject.create('左柄调整').copyWith(
      scenes: const [
        EditorScene('前幕', [
          StoryBeat('建立状态', [
            EditCommand('playmusic', {'key': 'theme_prev'}),
          ]),
        ]),
        EditorScene('当前幕', [
          StoryBeat('第一镜', [
            EditCommand('dialogue', {'name': '甲', 'text': '前导'}),
            EditCommand('background', {'image': 'bg_a'}),
            EditCommand('dialogue', {'name': '甲', 'text': '中段'}),
            EditCommand('background', {'image': 'bg_b'}),
            EditCommand('backgroundtween', {'xto': '20'}),
            EditCommand('dialogue', {'name': '甲', 'text': '尾声'}),
          ]),
          StoryBeat('第二镜', [
            EditCommand('charslot', {'slot': 'l', 'name': 'actor#1'}),
            EditCommand('dialogue', {'name': '甲', 'text': '立绘前'}),
            EditCommand('charslot', {'slot': 'l', 'name': 'actor#2'}),
            EditCommand('character', {'name': 'legacy_a', 'name2': 'legacy_b'}),
          ]),
        ]),
      ],
    );
    final timeline = EditorTimeline.of(project, 1);

    // 跨幕继承 BGM 禁用左柄
    final inheritedMusic = timeline.tracks[_music]!.single;
    expect(
      timeline.resizeBounds(inheritedMusic, TimelineResizeEdge.start).canResize,
      isFalse,
    );

    // bg_a（列 1..3）：可前移到列 0，也可右移到列 3（跳过列 2）
    final bgA = timeline.tracks[_background]![0];
    final bgABounds = timeline.resizeBounds(bgA, TimelineResizeEdge.start);
    expect(bgABounds.validBoundaries, [0, 3]);
    final moveEarly = timeline.planResize(bgA, TimelineResizeEdge.start, 0)!;
    expect(moveEarly.actionKind, TimelineResizeActionKind.moveSource);
    expect(moveEarly.nextSelectedSource, (scene: 1, beat: 0, command: 0));

    // bg_b（列 3..4，紧贴 bg_a）：向左可滚动吃进 bg_a 到列 2（不可越过 bg_a 起点列 1）
    final bgB = timeline.tracks[_background]![1];
    final bgBBounds = timeline.resizeBounds(bgB, TimelineResizeEdge.start);
    expect(bgBBounds.validBoundaries, [2]);
    final rollLeft = timeline.planResize(bgB, TimelineResizeEdge.start, 2)!;
    expect(rollLeft.adjacentPreviewStart, 1);
    expect(rollLeft.adjacentPreviewEnd, 2);

    // backgroundtween（列 4..10）：依赖 bg_b（列 3），不可早于列 4；可向右延后至 6..10
    final bgTween = timeline.tracks[_background]![2];
    final tweenBounds = timeline.resizeBounds(
      bgTween,
      TimelineResizeEdge.start,
    );
    expect(tweenBounds.canMoveLeft, isFalse);
    expect(tweenBounds.canMoveRight, isTrue);
    expect(tweenBounds.validBoundaries.first, 6);

    // 带立绘差分 marker 的 charslot（列 6..9，marker 在列 8）：左柄右移上限为列 8（不晚于 marker）
    final charSpan = timeline.tracks[_left]![0];
    expect(charSpan.start, 6);
    expect(charSpan.markers.single.$1, 8);
    final charStartBounds = timeline.resizeBounds(
      charSpan,
      TimelineResizeEdge.start,
    );
    expect(charStartBounds.validBoundaries.contains(8), isTrue);
    expect(charStartBounds.validBoundaries.contains(9), isFalse);

    // 旧版双人 character 指令（列 9）：禁用左柄
    final legacySpan = timeline.tracks[_left]![1];
    expect(
      timeline.resizeBounds(legacySpan, TimelineResizeEdge.start).canResize,
      isFalse,
    );

    // 双人指令右轨的来源槽位必须是 name2，替换右轨时不能写回左侧 name。
    final legacyRight =
        timeline.tracks[(kind: TrackKind.character, id: 'r')]!.single;
    expect(legacyRight.initial.mediaOrigin?.$2, 'name2');
    expect(legacySpan.initial.mediaOrigin?.$2, 'name');
  });

  test('跨越分支与跳转节点时标记 crossesBranch 警告', () {
    final project = EditorProject.create('分支警告').copyWith(
      scenes: const [
        EditorScene('第一幕', [
          StoryBeat('第一镜', [
            EditCommand('background', {'image': 'bg_a'}),
            EditCommand('background', {'image': ''}),
            EditCommand('decision', {'options': 'A;B', 'values': '1;2'}),
            EditCommand('dialogue', {'name': '甲', 'text': '分支内'}),
          ]),
        ]),
      ],
    );
    final timeline = EditorTimeline.of(project, 0);
    final span = timeline.tracks[_background]!.single;
    final plan = timeline.planResize(span, TimelineResizeEdge.end, 3)!;
    expect(plan.crossesBranch, isTrue);
  });
}

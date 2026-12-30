import 'dart:async';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/preview_runner/preview_runner.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:flutter_test/flutter_test.dart';
import '../shared/test_helpers.dart';

const _playback = PreviewPlaybackSettings(
  typingIntervalMs: 1,
  autoWaitSeconds: 0.02,
);

MediaCatalog _catalog() => MediaCatalog(
  variables: const {'bgm1': 'sound_beta_2/bgm/test'},
  characters: const {},
  backgroundPpu: const {},
);

EditorProject _singleBeatProject(
  String title,
  List<EditCommand> commands,
) => EditorProject(
  id: '0123456789abcdef0123456789abcdef',
  title: title,
  scenes: [
    EditorScene('第一幕', [StoryBeat('主体', commands)]),
  ],
  updatedAt: DateTime.utc(2026, 1, 1),
);

EditorProject _timingProject({required String delay}) => EditorProject(
  id: '0123456789abcdef0123456789abcdef',
  title: '时间检查',
  scenes: [
    EditorScene('第一幕', [
      StoryBeat('开场', [
        EditCommand('background', {'image': 'bg_room'}),
        EditCommand('dialogue', {'name': '凯尔希', 'text': '先确认状态。'}),
        EditCommand('dialogue', {'name': '', 'text': ''}),
        EditCommand('blocker', {
          'a': '0',
          'r': '0',
          'g': '0',
          'b': '0',
          'fadetime': '0.4',
          'block': 'true',
        }),
        EditCommand('delay', {'time': delay}),
        EditCommand('playmusic', {'key': r'$bgm1', 'crossfade': '0.2'}),
        EditCommand('dialogue', {'name': '阿米娅', 'text': '出发。'}),
        EditCommand('stopmusic', {'fadetime': '0.5'}),
      ]),
    ]),
  ],
  updatedAt: DateTime.utc(2026, 1, 1),
);

PreviewChecks _timingChecks() => const PreviewChecks(
  startGapMs: [
    PreviewStartGapCheck(
      fromCommandIndex: 3,
      toCommandIndex: 6,
      targetMs: 500,
      toleranceMs: 100,
    ),
  ],
  dialogueCleared: [PreviewDialogueClearedCheck(commandIndex: 2)],
  musicFadeMs: [
    PreviewMusicFadeCheck(commandIndex: 7, targetMs: 500, toleranceMs: 50),
  ],
  durationRangeMs: PreviewDurationRangeCheck(minMs: 300, maxMs: 5000),
  verbatimDialogue: true,
  audioStopped: true,
);

EditorProject _longLinearProject(int dialogs, {EditCommand? tail}) =>
    _singleBeatProject('线性长剧本', [
      ...List.generate(dialogs, (_) => const EditCommand('dialog', {})),
      ?tail,
    ]);

EditorProject frameProject() => EditorProject(
  id: '0123456789abcdef0123456789abcdef',
  title: '画面检查',
  scenes: [
    EditorScene('第一幕', [
      StoryBeat('第一镜', [
        EditCommand('background', {'image': 'bg_a'}),
        EditCommand('dialogue', {'name': '甲', 'text': '第一镜。'}),
        EditCommand('delay', {'time': '0.8'}),
        EditCommand('background', {'image': 'bg_b'}),
        EditCommand('dialogue', {'name': '乙', 'text': '第二镜。'}),
      ]),
    ]),
  ],
  updatedAt: DateTime.utc(2026, 1, 1),
);

void main() {

  EditorProject work(List<StoryBeat> beats) => EditorProject(
    id: '0123456789abcdef0123456789abcdef',
    title: '演出验收',
    scenes: [EditorScene('第一幕', beats)],
    updatedAt: DateTime.utc(2026, 1, 1),
  );

  test('位置分离的地点牌和画外对白可以同屏，正常继承与硬切只记录状态', () async {
    final service = StoryPreviewService();
    final report = await service.run(
      PreviewRequest(
        project: work([
          StoryBeat('地点牌', [
            EditCommand('background', {'image': 'bg_room'}),
            EditCommand('subtitle', {
              'text': '侦察站',
              'x': '16',
              'y': '24',
              'width': '500',
            }),
            EditCommand('dialogue', {'name': '画外广播', 'text': '灯亮了。'}),
          ]),
          StoryBeat('转到户外', [
            EditCommand('background', {'image': 'bg_yard', 'fadetime': '0'}),
            EditCommand('dialogue', {'text': '风停了。'}),
          ]),
        ]),
        beatRefByCoord: const {'0.0': 'b20', '0.1': 'b80'},
      ),
    );
    expect(report.verdict, PreviewVerdict.passed);
    expect(report.issues, isEmpty);
    expect(report.beatSummaries.first.subtitleStops, 1);
    expect(report.beatSummaries.first.speakers, {'画外广播'});
    final evidence = service.evidenceRead(report.reportId, beatRef: 'b80');
    final beat = evidence.beatSummaries.single;
    expect(beat.entryState['backgrounds'], ['bg_room']);
    expect(beat.exitState['backgrounds'], ['bg_yard']);
    expect(beat.entryState['subtitleVisible'], isTrue);
    expect(beat.narrationCount, 1);
    expect(evidence.trace.every((entry) => entry.beatRef == 'b80'), isTrue);
  });

  test('正常长停留超出预算时标为未覆盖，不把后续未跑的检查和分支视为故障', () async {
    final service = StoryPreviewService();
    final report = await service.run(
      PreviewRequest(
        project: work([
          StoryBeat('开场', [
            EditCommand('delay', {'time': '2'}),
            EditCommand('decision', {'options': '继续;稍等', 'values': '1;2'}),
            EditCommand('dialogue', {'text': '画面切回室内。'}),
          ]),
        ]),
        maxDurationMs: 100,
        route: const PreviewRoute(byCommandIndex: {1: '2'}),
        checks: const PreviewChecks(
          durationRangeMs: PreviewDurationRangeCheck(minMs: 2000),
        ),
      ),
    );
    expect(report.status, PreviewStatus.truncated);
    expect(report.verdict, PreviewVerdict.partial);
    expect(report.conditions, isEmpty);
    expect(report.toJson()['uncheckedConditions'], {
      'durationRangeMs': {'minMs': 2000},
    });
    expect(report.blockingIssues, isEmpty);
    expect(report.uncoveredDecisions.single.reached, isFalse);
  });

  test('非阻塞背景过渡等到目标时间再取帧', () async {
    final service = StoryPreviewService(
      renderer: FakePreviewFrameRenderer(uniqueBytes: true),
    );
    final report = await service.run(
      PreviewRequest(
        project: work([
          StoryBeat('淡入后停留', [
            EditCommand('background', {
              'image': 'bg_room',
              'fadetime': '0.5',
              'block': 'false',
            }),
            EditCommand('delay', {'time': '1'}),
          ]),
        ]),
        samples: const [PreviewSample.atCommand(0, offset: 500)],
        evidence: const {PreviewEvidenceKind.frames},
      ),
    );
    final frame = report.frames.single;
    expect(frame.actualMs, inInclusiveRange(500, 540));
    expect(
      frame.visibleObjects
          .singleWhere((object) => object.kind == 'background')
          .alpha,
      closeTo(1, 0.02),
    );
  });

  test('片尾音乐与同刻音轨命令：证据保留、停止约束与淡出检查绑定目标指令', () async {
    {
      final service = StoryPreviewService(catalog: _catalog());
      final project = work([
        StoryBeat('留画面', [
          EditCommand('playmusic', {'key': r'$bgm1'}),
          EditCommand('delay', {'time': '0.2'}),
        ]),
      ]);
      final report = await service.run(PreviewRequest(project: project));
      expect(report.verdict, PreviewVerdict.passed);
      expect(report.musicAtEnd.values.single, containsPair('state', 'playing'));
      final strict = await service.run(
        PreviewRequest(
          project: project,
          checks: const PreviewChecks(audioStopped: true),
        ),
      );
      expect(
        strict.blockingIssues.single.code,
        PreviewIssueCodes.audioNotStopped,
      );
    }
    {
      final report = await StoryPreviewService(catalog: _catalog()).run(
        PreviewRequest(
          project: work([
            StoryBeat('音乐淡出', [
              EditCommand('playmusic', {'key': r'$bgm1'}),
              EditCommand('stopmusic', {'fadetime': '0.5'}),
              EditCommand('musicvolume', {'volume': '0.8', 'fadetime': '0.1'}),
              EditCommand('delay', {'time': '0.2'}),
            ]),
          ]),
          commandRefByIndex: const {0: 'c10', 1: 'c25', 2: 'c40', 3: 'c50'},
          checks: const PreviewChecks(
            musicFadeMs: [PreviewMusicFadeCheck(commandIndex: 1, targetMs: 500)],
          ),
        ),
      );
      expect(report.verdict, PreviewVerdict.passed);
      expect(report.audioEvents.map((event) => event.commandRef), [
        'c10',
        'c25',
        'c40',
      ]);
      expect(report.musicAtEnd['music'], containsPair('commandRef', 'c25'));
      expect(report.musicAtEnd['music'], containsPair('state', 'fading'));
      expect(report.conditions.single.measuredMs, 500);
    }
  });

  group('时间与硬条件检查', () {

    test('换景阻塞加 delay(0.5) 使 startGapMs 超时，修订 delay 后通过', () async {
      final service = StoryPreviewService(catalog: _catalog());

      final failed = await service.run(
        PreviewRequest(
          project: _timingProject(delay: '0.5'),
          playback: _playback,
          checks: _timingChecks(),
        ),
      );
      expect(failed.status, PreviewStatus.completed);
      expect(failed.verdict, PreviewVerdict.failed);
      expect(failed.blockingIssues, isNotEmpty);
      expect(
        failed.issues.any(
          (issue) => issue.code == PreviewIssueCodes.timingMismatch,
        ),
        isTrue,
      );
      final gap = failed.conditions.firstWhere((c) => c.kind == 'startGapMs');
      expect(gap.passed, isFalse);
      expect(gap.measuredMs, closeTo(500 + 400, 120));
      expect(gap.targetMs, 500);
      final blocker = failed.trace.firstWhere((e) => e.commandIndex == 3);
      expect(blocker.blocking, isTrue);
      expect(blocker.reentryCount, 1);
      final musicFade = failed.conditions.firstWhere(
        (c) => c.kind == 'musicFadeMs',
      );
      expect(musicFade.passed, isTrue, reason: musicFade.detail);
      expect(musicFade.measuredMs, closeTo(500, 1));

      final passed = await service.run(
        PreviewRequest(
          project: _timingProject(delay: '0.1'),
          revision: 1,
          playback: _playback,
          checks: _timingChecks(),
        ),
      );
      expect(passed.status, PreviewStatus.completed);
      expect(
        passed.verdict,
        PreviewVerdict.passed,
        reason: () {
          return [
            for (final issue in passed.issues) '${issue.code}:${issue.message}',
            for (final c in passed.conditions)
              '${c.kind}:${c.passed}:${c.detail}',
          ].join(' | ');
        }(),
      );
      expect(passed.conditions.every((c) => c.passed), isTrue);
      expect(
        passed.conditions.any((c) => c.kind == 'dialogueCleared' && c.passed),
        isTrue,
      );
      expect(
        passed.conditions.any((c) => c.kind == 'verbatimDialogue' && c.passed),
        isTrue,
      );
      expect(
        passed.conditions.any((c) => c.kind == 'audioStopped' && c.passed),
        isTrue,
      );
      final clearTrace = passed.trace.firstWhere((e) => e.commandIndex == 2);
      expect(clearTrace.dialogueVisibleAtEnd, isFalse);
      expect(passed.dialogueIntervals.map((d) => d.speaker), contains('阿米娅'));
      expect(
        passed.audioEvents.any((e) => e.isMusic && e.action == 'play'),
        isTrue,
      );
      expect(
        passed.audioEvents.any((e) => e.isMusic && e.action == 'stop'),
        isTrue,
      );
      expect(passed.coveredBeats, contains('b0.0'));
      expect(passed.trace.length, greaterThanOrEqualTo(8));
      expect(passed.continuityMode, 'continuous');
      expect(passed.frames, isEmpty);
      expect(passed.toJson()['verdict'], 'passed');
    });

    test('musicFadeMs 不匹配与 durationRangeMs 越界均阻断通过', () async {
      final service = StoryPreviewService(catalog: _catalog());
      final report = await service.run(
        PreviewRequest(
          project: _timingProject(delay: '0.1'),
          playback: _playback,
          checks: const PreviewChecks(
            musicFadeMs: [
              PreviewMusicFadeCheck(
                commandIndex: 7,
                targetMs: 200,
                toleranceMs: 20,
              ),
            ],
            durationRangeMs: PreviewDurationRangeCheck(minMs: 10000),
          ),
        ),
      );
      expect(report.verdict, PreviewVerdict.failed);
      final fade = report.conditions.firstWhere((c) => c.kind == 'musicFadeMs');
      expect(fade.passed, isFalse);
      expect(fade.measuredMs, closeTo(500, 1));
      expect(
        report.issues.any((i) => i.code == PreviewIssueCodes.musicFadeMismatch),
        isTrue,
      );
      expect(
        report.issues.any(
          (i) => i.code == PreviewIssueCodes.durationOutOfRange,
        ),
        isTrue,
      );
    });

  });

  group('分支路线、截断与视频部分验证', () {
    EditorProject branchProject() => EditorProject(
      id: '0123456789abcdef0123456789abcdef',
      title: '分支检查',
      scenes: [
        EditorScene('第一幕', [
          StoryBeat('分支', [
            EditCommand('decision', {'options': '向左;向右', 'values': '1;2'}),
            EditCommand('dialogue', {'name': '阿米娅', 'text': '走左边。'}),
            EditCommand('warp', {'name': '跳过'}),
            EditCommand('decision', {'options': '秘密;离开', 'values': '3;4'}),
            EditCommand('label', {'name': '跳过'}),
            EditCommand('dialogue', {'name': '阿米娅', 'text': '到达。'}),
          ]),
        ]),
      ],
      updatedAt: DateTime.utc(2026, 1, 1),
    );

    test('分支路线按实际路线报告共用后续、禁用选项、原文检查与未覆盖分支', () async {
      {
        final service = StoryPreviewService();
        final report = await service.run(
          PreviewRequest(
            project: work([
              StoryBeat('选择与汇合', [
                EditCommand('decision', {
                  'options': '点头;继续观察;&禁用',
                  'values': '1;2;3',
                }),
                EditCommand('predicate', {'references': '1;2'}),
                EditCommand('dialogue', {'text': '门开了。'}),
                EditCommand('legacy_test', const {}, '[legacy_test]'),
              ]),
            ]),
          ),
        );
        expect(report.verdict, PreviewVerdict.partial);
        expect(report.blockingIssues, isEmpty);
        expect(report.coveredDecisions.single.chosenValue, '1');
        expect(report.coveredDecisions.single.disabledValues, ['3']);
        expect(report.uncoveredDecisions.single.uncoveredValues, ['2']);
        expect(report.issues.single.code, PreviewIssueCodes.unsupportedCommand);
        expect(report.dialogueIntervals.single.text, '门开了。');
        final skipped = report.trace.singleWhere(
          (entry) => entry.tag == 'legacy_test',
        );
        expect(skipped.reentryCount, 1);
        expect(skipped.skippedReason, 'unsupported_tag');
        expect(skipped.commandRef, report.issues.single.commandRef);
      }
      {
        final report = await StoryPreviewService().run(
          PreviewRequest(
            project: work([
              StoryBeat('两种回应', [
                EditCommand('decision', {'options': '点头;摆手', 'values': '1;2'}),
                EditCommand('predicate', {'references': '1'}),
                EditCommand('dialogue', {'text': '请进。'}),
                EditCommand('predicate', {'references': '2'}),
                EditCommand('dialogue', {'text': '请在原地稍等。'}),
              ]),
            ]),
            checks: const PreviewChecks(verbatimDialogue: true),
          ),
        );
        expect(report.verdict, PreviewVerdict.passed);
        expect(report.dialogueIntervals.single.text, '请进。');
        expect(report.conditions.single.passed, isTrue);
        expect(report.uncoveredDecisions.single.uncoveredValues, ['2']);
      }
      {
        final service = StoryPreviewService(catalog: _catalog());
        final report = await service.run(
          PreviewRequest(
            project: branchProject(),
            playback: _playback,
            route: const PreviewRoute(byCommandIndex: {0: '2'}),
          ),
        );
        expect(report.status, PreviewStatus.completed);
        expect(
          report.verdict,
          PreviewVerdict.passed,
          reason: report.toJson().toString(),
        );
        expect(report.coveredDecisions.length, 1);
        expect(report.coveredDecisions.single.commandIndex, 0);
        expect(report.coveredDecisions.single.chosenValue, '2');
        expect(report.coveredDecisions.single.choices, ['1', '2']);
        expect(
          report.uncoveredDecisions.any((d) => d.commandRef == 'c3'),
          isTrue,
          reason: 'warp 跳过的决策 c3 应列为未覆盖分支',
        );
        final uncovered = report.uncoveredDecisions.firstWhere(
          (d) => d.commandRef == 'c3',
        );
        expect(uncovered.reached, isFalse);
        expect(uncovered.uncoveredValues, ['3', '4']);
      }
    });

    test('指定不存在的路线值触发 ROUTE_UNREACHABLE 且不通过', () async {
      final service = StoryPreviewService(catalog: _catalog());
      final report = await service.run(
        PreviewRequest(
          project: branchProject(),
          playback: _playback,
          route: const PreviewRoute(byCommandIndex: {0: '9'}),
        ),
      );
      expect(report.verdict, PreviewVerdict.failed);
      expect(
        report.issues.any((i) => i.code == PreviewIssueCodes.routeUnreachable),
        isTrue,
      );
      expect(report.issues.any((i) => i.commandRef == 'c0'), isTrue);
    });

    test('warp 死循环参数化：无阻塞、含对白/delay 与大循环体均实时熔断且不得 passed', () async {
      final cases = <({
        String name,
        EditorProject project,
        double maxDurationMs,
        String? loopCommandRef,
        int? exactTraceLength,
        int maxTraceLength,
      })>[
        (
          name: '无阻塞',
          project: _singleBeatProject('无阻塞循环检查', [
            const EditCommand('label', {'name': 'loop'}),
            const EditCommand('warp', {'name': 'loop'}),
          ]),
          maxDurationMs: 60000.0,
          loopCommandRef: null,
          exactTraceLength: null,
          maxTraceLength: 20,
        ),
        (
          name: '含对白与 delay',
          project: _singleBeatProject('延迟循环检查', [
            const EditCommand('label', {'name': 'loop'}),
            const EditCommand('dialogue', {'name': '凯尔希', 'text': '再来一次。'}),
            const EditCommand('delay', {'time': '0.05'}),
            const EditCommand('warp', {'name': 'loop'}),
          ]),
          maxDurationMs: 60000.0,
          loopCommandRef: 'c3',
          exactTraceLength: null,
          maxTraceLength: 20000,
        ),
        (
          name: '大循环体',
          project: _singleBeatProject('大循环体', [
            const EditCommand('label', {'name': 'loop'}),
            ...List.generate(3000, (_) => const EditCommand('dialog', {})),
            const EditCommand('warp', {'name': 'loop'}),
          ]),
          maxDurationMs: 600000.0,
          loopCommandRef: null,
          exactTraceLength: 20000,
          maxTraceLength: 20000,
        ),
      ];
      for (final item in cases) {
        final report = await StoryPreviewService(catalog: _catalog()).run(
          PreviewRequest(
            project: item.project,
            playback: _playback,
            maxDurationMs: item.maxDurationMs,
          ),
        );
        expect(report.status, PreviewStatus.truncated, reason: item.name);
        expect(report.verdict, PreviewVerdict.failed, reason: item.name);
        expect(report.verdict, isNot(PreviewVerdict.passed), reason: item.name);
        expect(
          report.issues.any(
            (i) =>
                i.code == PreviewIssueCodes.playbackLoop &&
                i.severity == PreviewIssueSeverity.blocking &&
                (item.loopCommandRef == null ||
                    i.commandRef == item.loopCommandRef),
          ),
          isTrue,
          reason: item.name,
        );
        expect(
          report.issues.any(
            (i) =>
                i.code == PreviewIssueCodes.truncatedLimit &&
                i.severity == PreviewIssueSeverity.blocking,
          ),
          isTrue,
          reason: item.name,
        );
        if (item.exactTraceLength != null) {
          expect(
            report.trace.length,
            item.exactTraceLength,
            reason: item.name,
          );
        } else {
          expect(
            report.trace.length,
            lessThanOrEqualTo(item.maxTraceLength),
            reason: item.name,
          );
        }
      }
    });

    test('超长线性剧本与分段边界：trace 上限只报截断警告且不误报死循环', () async {
      final service = StoryPreviewService(catalog: _catalog());
      {
        final report = await service.run(
          PreviewRequest(
            project: _longLinearProject(20050),
            playback: _playback,
          ),
        );
        expect(
          report.issues.any((i) => i.code == PreviewIssueCodes.playbackLoop),
          isFalse,
        );
        final truncated = report.issues.where(
          (i) => i.code == PreviewIssueCodes.truncatedLimit,
        );
        expect(truncated, hasLength(1));
        expect(truncated.single.severity, PreviewIssueSeverity.warning);
        expect(report.status, PreviewStatus.truncated);
        expect(report.verdict, isNot(PreviewVerdict.failed));
        expect(report.trace.length, lessThanOrEqualTo(20000));
      }
      {
        final boundary = _longLinearProject(
          19999,
          tail: const EditCommand('dialogue', {
            'name': '阿米娅',
            'text': '边界对白',
          }),
        );
        final report = await service.run(
          PreviewRequest(
            project: boundary,
            playback: _playback,
            range: const PreviewRange(fromCommand: 19999, toCommand: 19999),
          ),
        );
        expect(
          report.issues.any((i) => i.code == PreviewIssueCodes.runFailed),
          isFalse,
        );
        expect(report.status, PreviewStatus.truncated);
      }
    });

    test('[Video] 命中时完成但标为部分验证并给出警告', () async {
      final service = StoryPreviewService(catalog: _catalog());
      final project = _singleBeatProject('视频检查', [
          EditCommand('dialogue', {'name': '阿米娅', 'text': '请看。'}),
          EditCommand('video', {'url': 'https://example.com/a.mp4'}),
          EditCommand('dialogue', {'name': '阿米娅', 'text': '结束了。'}),
      ]);
      final report = await service.run(
        PreviewRequest(project: project, playback: _playback),
      );
      expect(report.status, PreviewStatus.completed);
      expect(report.verdict, PreviewVerdict.partial);
      expect(report.partialVerification, isTrue);
      expect(report.skippedVideoCommands, ['c1']);
      expect(
        report.issues.any(
          (i) =>
              i.code == PreviewIssueCodes.videoSkipped &&
              i.severity == PreviewIssueSeverity.warning &&
              i.commandRef == 'c1',
        ),
        isTrue,
      );
      expect(report.blockingIssues, isEmpty);
    });

  });

  group('画面采样、静帧去重、接触表与复核状态', () {

    test('相同静帧省略并记录 omittedStaticRanges，接触表只含已发帧', () async {
      final renderer = FakePreviewFrameRenderer();
      final service = StoryPreviewService(
        renderer: renderer,
        catalog: _catalog(),
      );
      final report = await service.run(
        PreviewRequest(
          project: frameProject(),
          playback: _playback,
          samples: const [
            PreviewSample.atCommand(0),
            PreviewSample.atCommand(2, offset: 300),
            PreviewSample.atCommand(2, offset: 500),
          ],
          evidence: const {
            PreviewEvidenceKind.trace,
            PreviewEvidenceKind.frames,
            PreviewEvidenceKind.contactSheet,
          },
        ),
      );
      expect(report.status, PreviewStatus.completed);
      expect(report.frames.length, 3);
      final first = report.frames.first;
      expect(first.pngBytes, isNotNull);
      expect(first.imageOmitted, isFalse);
      expect(first.commandRef, 'c0');
      expect(first.visibleObjects.any((o) => o.kind == 'background'), isTrue);
      expect(report.frames[1].imageOmitted, isTrue);
      expect(report.frames[1].pngBytes, isNull);
      expect(report.frames[2].imageOmitted, isTrue);
      expect(report.omittedStaticRanges.length, 1);
      expect(report.omittedStaticRanges.single.startMs, closeTo(300, 80));
      expect(report.omittedStaticRanges.single.endMs, closeTo(500, 80));
      expect(report.sentFrameIds, {'f001'});
      expect(report.contactSheetFrameIds, ['f001']);
      expect(report.contactSheetPng, isNotNull);
      expect(renderer.sheetTileCount, 1);
      expect(report.framesPendingReview, isTrue);

      report.markFramesReviewed(['f001']);
      expect(report.reviewedFrameIds, {'f001'});
      expect(report.framesPendingReview, isFalse);
      expect(report.toJson()['sentFrameIds'], ['f001']);
      expect(report.toJson()['reviewedFrameIds'], ['f001']);
    });

    test('不同帧全部保留且接触表最多 6 张', () async {
      final renderer = FakePreviewFrameRenderer(uniqueBytes: true);
      final service = StoryPreviewService(
        renderer: renderer,
        catalog: _catalog(),
      );
      final report = await service.run(
        PreviewRequest(
          project: frameProject(),
          playback: _playback,
          samples: const [
            PreviewSample.atCommand(0),
            PreviewSample.atCommand(0, offset: 100),
            PreviewSample.atCommand(0, offset: 200),
            PreviewSample.atCommand(0, offset: 300),
            PreviewSample.atCommand(0, offset: 400),
            PreviewSample.atCommand(0, offset: 500),
            PreviewSample.atCommand(0, offset: 600),
            PreviewSample.atCommand(0, offset: 700),
          ],
          evidence: const {
            PreviewEvidenceKind.frames,
            PreviewEvidenceKind.contactSheet,
          },
        ),
      );
      expect(report.omittedStaticRanges, isEmpty);
      expect(report.sentFrameIds.length, 8);
      expect(report.contactSheetFrameIds.length, 6);
      expect(renderer.sheetTileCount, 6);
    });

    test('请求画面但未注入渲染器时注明待人工复核并降级为 partial', () async {
      final service = StoryPreviewService(catalog: _catalog());
      final report = await service.run(
        PreviewRequest(
          project: frameProject(),
          playback: _playback,
          samples: const [PreviewSample.atCommand(0)],
          evidence: const {PreviewEvidenceKind.frames},
        ),
      );
      expect(report.status, PreviewStatus.completed);
      expect(report.verdict, PreviewVerdict.partial);
      expect(report.sentFrameIds, isEmpty);
      expect(report.framesPendingReview, isTrue);
      expect(report.frames.single.pngBytes, isNull);
      expect(
        report.issues.any(
          (i) =>
              i.code == PreviewIssueCodes.framesPendingReview &&
              i.severity == PreviewIssueSeverity.warning,
        ),
        isTrue,
      );
      expect(report.warnings.any((w) => w.contains('待人工复核')), isTrue);
    });

    test('同时请求音频特征时从 WAV 字节提取声学特征', () async {
      final pcm = Float32List(16000);
      for (var i = 0; i < pcm.length; i++) {
        pcm[i] = i < 4000 ? 0 : (i < 12000 ? 0.5 : 0);
      }
      final service = StoryPreviewService(catalog: _catalog());
      final report = await service.run(
        PreviewRequest(
          project: _timingProject(delay: '0.1'),
          playback: _playback,
          evidence: const {
            PreviewEvidenceKind.trace,
            PreviewEvidenceKind.audioEvents,
            PreviewEvidenceKind.audioFeatures,
          },
          audioWavBytes: encodePcm16Wav(pcm, sampleRate: 16000),
        ),
      );
      final features = report.audioFeatures;
      expect(features, isNotNull);
      expect(features!.available, isTrue);
      expect(features.totalDurationMs, closeTo(1000, 1));
      expect(features.leadingSilenceMs, closeTo(250, 25));
      expect(features.trailingSilenceMs, closeTo(250, 25));
    });

  });

  group('stale 标记、局部证据查询、取消与并发', () {

    test('stale 报告保留证据、明确标记且不再维持 passed', () async {
      final service = StoryPreviewService(catalog: _catalog());
      final report = await service.run(
        PreviewRequest(
          project: _timingProject(delay: '0.1'),
          playback: _playback,
          checks: _timingChecks(),
        ),
      );
      expect(report.verdict, PreviewVerdict.passed);
      final id = report.reportId;
      service.markReportStale(id);
      expect(report.stale, isTrue);
      expect(report.verdict, isNot(PreviewVerdict.passed));
      expect(report.verdict, PreviewVerdict.partial);

      final early = service.evidenceRead(id, fromMs: 0, toMs: 250);
      expect(early.stale, isTrue);
      expect(early.reportId, id);
      expect(early.trace, isNotEmpty);
      expect(early.trace.every((e) => e.startMs <= 250), isTrue);

      final byCommand = service.evidenceRead(id, commandRef: 'c3');
      expect(byCommand.trace.length, 1);
      expect(byCommand.trace.single.commandIndex, 3);
      expect(
        service.evidenceRead(id, commandIndex: 6).trace.single.commandRef,
        'c6',
      );

      final audioSlice = service.evidenceRead(id, fromMs: 0, toMs: 10000);
      expect(audioSlice.audioEvents, isNotEmpty);
      final musicSlice = service.evidenceRead(id, commandRef: 'c5');
      expect(musicSlice.audioEvents.every((e) => e.commandRef == 'c5'), isTrue);
      expect(() => service.evidenceRead('missing'), throwsStateError);
      expect(service.report(id), same(report));
      expect(service.latestReport, same(report));
    });

    test('evidenceRead 可按帧号读取单帧并附带 PNG', () async {
      final service = StoryPreviewService(
        renderer: FakePreviewFrameRenderer(uniqueBytes: true),
        catalog: _catalog(),
      );
      final report = await service.run(
        PreviewRequest(
          project: _timingProject(delay: '0.1'),
          playback: _playback,
          samples: const [
            PreviewSample.atCommand(0),
            PreviewSample.atCommand(1),
          ],
          evidence: const {PreviewEvidenceKind.frames},
        ),
      );
      expect(report.frames.length, 2);
      final frameId = report.frames[1].frameId;
      final slice = service.evidenceRead(
        report.reportId,
        frameId: frameId,
        includePng: true,
      );
      expect(slice.frames.length, 1);
      expect(slice.frames.single.frameId, frameId);
      expect(slice.frames.single.commandRef, 'c1');
      expect(slice.frames.single.pngBytes, isNotNull);
      expect(
        slice.frames.single.timecode,
        matches(RegExp(r'^\d\d:\d\d\.\d{3}$')),
      );
      expect(
        service
            .evidenceRead(report.reportId, commandRef: 'c1')
            .frames
            .single
            .frameId,
        frameId,
      );
    });

    test('预取消与渲染中取消均在检查点中断且保留 cancelled 证据', () async {
      {
        final service = StoryPreviewService(catalog: _catalog());
        final token = PreviewCancellationToken()..cancel();
        final report = await service.run(
          PreviewRequest(
            project: _timingProject(delay: '0.1'),
            playback: _playback,
          ),
          cancelToken: token,
        );
        expect(token.isCancelled, isTrue);
        expect(report.status, PreviewStatus.cancelled);
        expect(report.verdict, PreviewVerdict.failed);
        expect(report.trace, isEmpty);
        expect(
          report.issues.any(
            (i) =>
                i.code == PreviewIssueCodes.cancelled &&
                i.severity == PreviewIssueSeverity.blocking,
          ),
          isTrue,
        );
      }
      {
        final token = PreviewCancellationToken();
        final renderer = FakePreviewFrameRenderer(
          uniqueBytes: true,
          onRender: (call) async {
            if (call == 1) token.cancel();
          },
        );
        final service = StoryPreviewService(
          renderer: renderer,
          catalog: _catalog(),
        );
        final report = await service.run(
          PreviewRequest(
            project: frameProject(),
            playback: _playback,
            samples: const [
              PreviewSample.atCommand(0),
              PreviewSample.atCommand(2, offset: 300),
              PreviewSample.atCommand(2, offset: 500),
            ],
            evidence: const {PreviewEvidenceKind.frames},
          ),
          cancelToken: token,
        );
        expect(report.status, PreviewStatus.cancelled);
        expect(report.verdict, PreviewVerdict.failed);
        expect(renderer.renderCalls, 1, reason: '取消后不再渲染后续帧');
        expect(
          report.issues.any((i) => i.code == PreviewIssueCodes.cancelled),
          isTrue,
        );
      }
    });

    test('单并发任务管理：运行中再次调用抛 StateError', () async {
      final gate = Completer<void>();
      final renderer = FakePreviewFrameRenderer(
        uniqueBytes: true,
        onRender: (call) => gate.future,
      );
      final service = StoryPreviewService(
        renderer: renderer,
        catalog: _catalog(),
      );
      final request = PreviewRequest(
        project: frameProject(),
        playback: _playback,
        samples: const [PreviewSample.atCommand(0)],
        evidence: const {PreviewEvidenceKind.frames},
      );
      final first = service.run(request);
      await Future<void>.delayed(Duration.zero);
      expect(service.isBusy, isTrue);
      await expectLater(service.run(request), throwsA(isA<StateError>()));
      gate.complete();
      final report = await first;
      expect(report.frames, isNotEmpty);
      expect(service.isBusy, isFalse);
    });

  });

  group('稳定引用与无纹理渲染', () {

    test('空纹理渲染器跳过全黑 PNG 并标记 framesRenderedWithAssets=false', () async {
      final service = StoryPreviewService(
        renderer: StagePreviewFrameRenderer.basic(),
        catalog: _catalog(),
      );
      final report = await service.run(
        PreviewRequest(
          project: frameProject(),
          playback: _playback,
          samples: const [PreviewSample.atCommand(0)],
          evidence: const {PreviewEvidenceKind.frames},
        ),
      );
      expect(report.framesRenderedWithAssets, isFalse);
      expect(report.frames.single.pngBytes, isNull);
      expect(report.frames.single.imageOmitted, isTrue);
      expect(report.sentFrameIds, isEmpty);
      expect(
        report.warnings.any(
          (warning) => warning.contains('可见纹理') && warning.contains('待人工复核'),
        ),
        isTrue,
      );
      expect(report.verdict, PreviewVerdict.partial);
    });

    test('稳定引用映射、顺序编号兼容与 evidenceRead 反向查找', () async {
      {
        final service = StoryPreviewService(
          renderer: FakePreviewFrameRenderer(),
          catalog: _catalog(),
        );
        final report = await service.run(
          PreviewRequest(
            project: frameProject(),
            playback: _playback,
            samples: const [
              PreviewSample.atCommand(0),
              PreviewSample.atCommand(1),
            ],
            evidence: const {PreviewEvidenceKind.frames},
            checks: const PreviewChecks(
              dialogueCleared: [PreviewDialogueClearedCheck(commandIndex: 1)],
            ),
            commandRefByIndex: const {0: 'c43', 1: 'c45'},
            beatRefByCoord: const {'0.0': 'b1'},
          ),
        );
        expect(report.framesRenderedWithAssets, isTrue);
        expect(report.frames.first.commandRef, 'c43');
        expect(report.frames.first.beatRef, 'b1');
        expect(report.trace.first.commandRef, 'c43');
        expect(report.conditions.single.commandRef, 'c45');
        final slice = service.evidenceRead(report.reportId, commandIndex: 0);
        expect(slice.frames.single.commandRef, 'c43');
        expect(slice.trace.single.commandRef, 'c43');
      }
      {
        final service = StoryPreviewService(
          renderer: FakePreviewFrameRenderer(),
          catalog: _catalog(),
        );
        final report = await service.run(
          PreviewRequest(
            project: frameProject(),
            playback: _playback,
            samples: const [PreviewSample.atCommand(0)],
            evidence: const {PreviewEvidenceKind.frames},
          ),
        );
        expect(report.frames.single.commandRef, 'c0');
        expect(report.frames.single.beatRef, 'b0.0');
        expect(report.trace.first.commandRef, 'c0');
      }
      {
        final service = StoryPreviewService(
          renderer: FakePreviewFrameRenderer(uniqueBytes: true),
          catalog: _catalog(),
        );
        final report = await service.run(
          PreviewRequest(
            project: frameProject(),
            playback: _playback,
            samples: const [
              PreviewSample.atCommand(0),
              PreviewSample.atCommand(1),
            ],
            evidence: const {PreviewEvidenceKind.frames},
            commandRefByIndex: const {0: 'c12', 1: 'c25'},
            beatRefByCoord: const {'0.0': 'b1'},
          ),
        );
        final first = service.evidenceRead(report.reportId, commandRef: 'c12');
        expect(first.trace.single.commandIndex, 0);
        expect(first.trace.single.commandRef, 'c12');
        expect(first.frames.single.commandRef, 'c12');

        final second = service.evidenceRead(report.reportId, commandRef: 'c25');
        expect(second.trace.single.commandIndex, 1);
        expect(second.trace.single.commandRef, 'c25');

        final missing = service.evidenceRead(report.reportId, commandRef: 'c1');
        expect(missing.trace, isEmpty);
        expect(missing.frames, isEmpty);
      }
    });

    test('stagePreparer 按需提供渲染器与资源并在试播结束后调用 onDispose', () async {
      var prepareCalls = 0;
      var disposed = false;
      final service = StoryPreviewService(
        stagePreparer: (request, token) async {
          prepareCalls++;
          return PreviewPreparedStage(
            renderer: FakePreviewFrameRenderer(uniqueBytes: true),
            catalog: _catalog(),
            onDispose: () => disposed = true,
          );
        },
      );
      final report = await service.run(
        PreviewRequest(
          project: frameProject(),
          playback: _playback,
          samples: const [PreviewSample.atCommand(0)],
          evidence: const {PreviewEvidenceKind.frames},
        ),
      );
      expect(prepareCalls, 1);
      expect(disposed, isTrue);
      expect(report.framesRenderedWithAssets, isTrue);
      expect(report.verdict, PreviewVerdict.passed);
      expect(report.frames.single.pngBytes, isNotNull);
    });

    test('字幕与焦点证据：合并提示、保留焦点证据且清空后不误报', () async {
      {
        final project = _singleBeatProject('演出检查', [
            EditCommand('charslot', const {
              'slot': 'l',
              'name': 'char_002_amiya_1',
              'focus': 'l',
            }),
            EditCommand('charslot', const {
              'slot': 'r',
              'name': 'char_017_homura_3',
              'focus': 'l',
            }),
            EditCommand('subtitle', const {
              'text': '旁白仍在屏幕上',
              'x': '382',
              'y': '626',
              'width': '800',
            }),
            EditCommand('dialogue', const {'name': '煌', 'text': '喂，轮到我说话了！'}),
            EditCommand('dialogue', const {'name': '煌', 'text': '我还没说完。'}),
            EditCommand('delay', const {'time': '0.5'}),
            EditCommand('subtitle', const {}),
            EditCommand('charslot', const {'slot': 'r', 'focus': 'r'}),
            EditCommand('dialogue', const {'name': '煌', 'text': '这次高亮对了。'}),
        ]);
        final service = StoryPreviewService(
          characterNameResolver: (key) => switch (key) {
            'char_002_amiya_1' => '阿米娅',
            'char_017_homura_3' => '煌',
            _ => null,
          },
        );
        final report = await service.run(
          PreviewRequest(
            project: project,
            playback: _playback,
            evidence: const {PreviewEvidenceKind.trace},
          ),
        );
        expect(report.verdict, PreviewVerdict.passed);
        expect(
          report.issues
              .singleWhere(
                (i) => i.code == PreviewIssueCodes.subtitleOverlapsDialogue,
              )
              .toJson(),
          containsPair('occurrences', 2),
        );
        expect(
          report.issues.where(
            (i) => i.code == PreviewIssueCodes.speakerFocusMismatch,
          ),
          hasLength(1),
        );
        expect(
          report.issues
              .singleWhere(
                (i) => i.code == PreviewIssueCodes.speakerFocusMismatch,
              )
              .message,
          contains('听者反应镜头可以保留'),
        );
        expect(report.fixedDelayMs, greaterThanOrEqualTo(490));
        expect(report.estimatedReadingSeconds, greaterThan(0));
        final json = report.toJson();
        expect(json['autoSweepMs'], json['totalDurationMs']);
        expect(json['fixedDelayMs'], greaterThanOrEqualTo(490));
        expect(json['estimatedReadingSeconds'], greaterThan(0));
      }
      {
        final project = _singleBeatProject('干净切换', [
            EditCommand('subtitle', const {
              'text': '先显示旁白',
              'x': '100',
              'y': '300',
              'width': '800',
            }),
            EditCommand('delay', const {'time': '0.3'}),
            EditCommand('subtitle', const {}),
            EditCommand('dialogue', const {'name': '阿米娅', 'text': '再说对白'}),
            EditCommand('dialog', const {}),
            EditCommand('subtitle', const {
              'text': '最后回旁白',
              'x': '100',
              'y': '300',
              'width': '800',
            }),
        ]);
        final service = StoryPreviewService();
        final report = await service.run(
          PreviewRequest(
            project: project,
            playback: _playback,
            evidence: const {PreviewEvidenceKind.trace},
          ),
        );
        expect(
          report.issues.where(
            (i) => i.code == PreviewIssueCodes.subtitleOverlapsDialogue,
          ),
          isEmpty,
        );
      }
    });

  });

}

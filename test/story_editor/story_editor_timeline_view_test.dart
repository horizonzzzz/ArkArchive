import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/character/character_archive_paths.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/timeline/editor_timeline.dart';
import 'package:arknights_story_player/story_editor/timeline/editor_timeline_materials.dart';
import 'package:arknights_story_player/story_editor/timeline/editor_timeline_view.dart';
import 'package:arknights_story_player/story_editor/workspaces/editor_board.dart';
import 'package:arknights_story_player/story_editor/workspaces/editor_stage.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/ui/story_stage.dart';

import '../helpers/editor_storage_fake.dart';
import '../helpers/story_editor_fixtures.dart';


EditorMaterialIndex _semanticMaterialIndex() => EditorMaterialIndex(
  data: const EditorMaterialIndexData(
    characterArt: {
      'avg_003_kalts_1': MaterialMetadata(
        personId: 'op:char_003_kalts',
        stories: ['第十四章'],
        scriptCount: 3,
      ),
    },
    backgrounds: {
      'bg_corridor': MaterialMetadata(
        label: '罗德岛走廊',
        stories: ['序章'],
        scriptCount: 3,
      ),
    },
  ),
  characters: CharacterIndex.fromJson({
    'schema': 1,
    'coverage': {'complete': true},
    'version': 'test',
    'people': [
      {
        'id': 'op:char_003_kalts',
        'name': '凯尔希',
        'kind': 'operator',
        'detailFile': characterDetailFilename('op:char_003_kalts'),
      },
    ],
    'stories': <String, dynamic>{},
  }),
);

void main() {
  testWidgets('编排台 40 分镜共享播放头、拖放背景和裁尾撤销', (tester) async {
    final asset = EditorAsset.create(
      '轨道测试.png',
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jXioAAAAASUVORK5CYII=',
      ),
      width: 1,
      height: 1,
    );
    final project = EditorProject.create('第三期轨道测试').copyWith(
      assets: {asset.key: asset},
      scenes: [
        EditorScene('测试幕', [
          for (var i = 0; i < 40; i++)
            StoryBeat('测试分镜 ${i + 1}', [
              EditCommand('subtitle', {
                'text': '画面 $i',
                'x': '200',
                'y': '400',
              }),
              EditCommand('dialogue', {'name': '角色 $i', 'text': '台词 $i'}),
            ]),
        ]),
      ],
    );
    final storage = await pumpStoryEditor(tester, project);
    await tester.tap(find.text('编排台'));
    await tester.pumpAndSettle();
    final timeline = find.byType(EditorTimelineView);
    final monitor = find.descendant(
      of: find.byKey(const ValueKey('timeline-monitor')),
      matching: find.byType(StoryStage),
    );
    expect(
      tester.widget<StoryStage>(monitor).engine.state.subtitle?.text,
      '画面 0',
    );
    final watch = Stopwatch()..start();
    await tester.tap(
      find.descendant(of: timeline, matching: find.text('角色 2')),
    );
    await tester.pumpAndSettle();
    // 单击先等待双击识别结束，再经过舞台预览的防抖。
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(milliseconds: 110));
    await tester.pumpAndSettle();
    debugPrint('40 分镜轨道定位并渲染舞台 ${watch.elapsedMilliseconds} ms');
    expect(
      tester.widget<StoryStage>(monitor).engine.state.subtitle?.text,
      '画面 2',
    );
    expect(storage.contentWrites, 1);

    final background = (kind: TrackKind.background, id: '');
    final trayItem = find.byKey(
      ValueKey(('timeline-material', FieldType.background, asset.key)),
    );
    final lane = find.byKey(ValueKey(('timeline-drop', background)));
    final laneRect = tester.getRect(lane);
    final dropPoint = Offset(laneRect.left + 38 * 6.5, laneRect.center.dy);
    final drag = await tester.startGesture(tester.getCenter(trayItem));
    await tester.pump(const Duration(milliseconds: 250));
    await drag.moveTo(dropPoint);
    await tester.pump();
    final insertion = find.byKey(
      ValueKey(('timeline-insertion', background, false)),
    );
    expect(tester.getRect(insertion).left, laneRect.left + 38 * 6);
    await drag.up();
    await tester.pump(const Duration(milliseconds: 600));
    // 图片解码依赖宿主线程，加载指示器持续调度帧。
    for (var i = 0; i < 20 && monitor.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    final saved = storage.projects[project.id]!;
    expect(
      saved.scenes.single.beats[2].commands.last.value('image'),
      asset.key,
      reason:
          'b2=${saved.scenes.single.beats[2].commands.map((c) => '${c.tag}:${c.args}')} b3=${saved.scenes.single.beats[3].commands.map((c) => '${c.tag}:${c.args}')}',
    );
    expect(storage.contentWrites, 2);

    final subtitle = (kind: TrackKind.subtitle, id: '');
    final trim = find.byKey(ValueKey(('timeline-trim', subtitle, 4)));
    await tester.ensureVisible(trim);
    await tester.pump();
    expect(trim.hitTestable(), findsOneWidget);
    final trimDrag = await tester.startGesture(tester.getCenter(trim));
    await trimDrag.moveBy(const Offset(-26, 0));
    await tester.pump();
    await trimDrag.moveBy(const Offset(-12, 0));
    await tester.pump();
    await trimDrag.up();
    await tester.pump();
    final trimmed = tester.widget<EditorTimelineView>(timeline).project;
    expect(trimmed.scenes.single.beats[2].commands.map((c) => c.tag), [
      'subtitle',
      'dialogue',
      'subtitle',
      'background',
    ]);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      storage.projects[project.id]!.scenes.single.beats[2].commands[2].value(
        'text',
      ),
      '',
    );
    await tester.tap(find.byTooltip('撤销'));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      storage.projects[project.id]!.scenes.single.beats[2].commands[1].value(
        'text',
      ),
      '台词 2',
    );
    await tester.ensureVisible(lane);
    await tester.pump();
    await tester.tapAt(
      Offset(tester.getRect(lane).left + 38 * 7.5, tester.getCenter(lane).dy),
    );
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('影响 38 个分镜'), findsOneWidget);

    final occupiedView = tester.widget<EditorTimelineView>(timeline);
    final span = occupiedView.timeline.spanAt(
      background,
      occupiedView.playhead,
    );
    expect(span, isNotNull);
    expect(occupiedView.timeline.spanAt(background, 1), isNull);
    final occupiedLaneRect = tester.getRect(lane);
    final rejectedDrag = await tester.startGesture(tester.getCenter(trayItem));
    await tester.pump(const Duration(milliseconds: 250));
    await rejectedDrag.moveTo(
      Offset(
        occupiedLaneRect.left + 38 * (occupiedView.playhead + .5),
        occupiedLaneRect.center.dy,
      ),
    );
    await tester.pump();
    expect(
      find.byKey(ValueKey(('timeline-insertion', background, true))),
      findsOneWidget,
    );
    await rejectedDrag.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('替换该片段素材（保留原位置与过渡）'), findsOneWidget);
    await tester.tapAt(const Offset(2, 2));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      tester.widget<EditorTimelineView>(timeline).project,
      same(occupiedView.project),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('角色被改名后恢复全部立绘轨，原始素材引用随分镜更新', (tester) async {
    final project = EditorProject.create('轨道筛选');
    final resources = EditorPreviewResources(AssetStore());
    addTearDown(resources.dispose);
    final storage = EditorStorageFake();
    final left = find.byKey(
      const ValueKey(('timeline-lane', (kind: TrackKind.character, id: 'l'))),
    );
    final right = find.byKey(
      const ValueKey(('timeline-lane', (kind: TrackKind.character, id: 'r'))),
    );
    final roleFilter = find.byWidgetPredicate(
      (widget) =>
          widget is AkSelect<String> &&
          widget.items.any((e) => e.label == '全部角色'),
    );
    final stopMusic = find.text('停止 BGM');

    Future<void> show(String role, String background) async {
      final current = project.copyWith(
        scenes: [
          EditorScene('测试幕', [
            StoryBeat('测试分镜', [
              EditCommand('charslot', {'slot': 'l', 'name': role}),
              const EditCommand('charslot', {'slot': 'r', 'name': 'another#1'}),
              EditCommand(
                'background',
                const {},
                '[Background(image="$background")]原文',
              ),
              const EditCommand('stopmusic', {'fadetime': '1'}),
            ]),
          ]),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EditorTimelineView(
              timeline: EditorTimeline.of(current, 0),
              project: current,
              playhead: 0,
              source: null,
              affectedCount: 0,
              missing: (_, _) => false,
              monitor: const SizedBox(),
              materials: TimelineMaterialBox(
                project: current,
                resources: resources,
                storage: storage,
              ),
              inspector: const SizedBox(),
              onSeek: (_) {},
              onSelectSource: (_, _) {},
              onOpen: (_) {},
              onInsert: (_, _, [asset]) {},
              onSplit: (_, _) {},
              onResize: (_) {},
              onReplace: (_, _, _) {},
              onFreeze: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await show('first#1', 'raw_bg');
    final oldMaterial = find.byKey(
      const ValueKey(('timeline-material', FieldType.background, 'raw_bg')),
    );
    final newMaterial = find.byKey(
      const ValueKey(('timeline-material', FieldType.background, 'raw_bg_new')),
    );
    expect(oldMaterial, findsOneWidget);
    expect(stopMusic, findsOneWidget);
    expect(
      find.byTooltip('停止 BGM\n测试幕 / 测试分镜 / 指令 4\nfadetime = 1'),
      findsOneWidget,
    );
    await tester.tap(roleFilter);
    await tester.pumpAndSettle();
    await tester.tap(find.text('first').last);
    await tester.pumpAndSettle();
    expect(right, findsNothing);

    await show('renamed#1', 'raw_bg_new');
    expect(tester.widget<AkSelect<String>>(roleFilter).value, '');
    expect(left, findsOneWidget);
    expect(right, findsOneWidget);
    expect(oldMaterial, findsNothing);
    expect(newMaterial, findsOneWidget);
  });

  testWidgets('窄屏可进入轨道、分割区间并回到故事板', (tester) async {
    final project = EditorProject.create('窄屏轨道').copyWith(
      scenes: const [
        EditorScene('第一幕', [
          StoryBeat('第一镜', [
            EditCommand('subtitle', {'text': '跨镜文字'}),
            EditCommand('dialogue', {'name': '角色', 'text': '对话'}),
          ]),
          StoryBeat('第二镜'),
        ]),
      ],
    );
    await pumpStoryEditor(tester, project, size: const Size(760, 320));
    await tester.tap(find.text('分镜切换'));
    await tester.pumpAndSettle();
    final timeline = find.byType(EditorTimelineView);
    expect(timeline, findsNothing);
    await tester.tap(find.text('可视化轨道'));
    await tester.pumpAndSettle();
    expect(timeline, findsOneWidget);
    final slot = (kind: TrackKind.subtitle, id: '');
    final lane = find.byKey(ValueKey(('timeline-lane', slot)));
    await tester.ensureVisible(lane);
    final rect = tester.getRect(lane);
    await tester.tapAt(Offset(rect.left + 19, rect.center.dy));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(milliseconds: 110));
    expect(find.text('修改来源会影响整段'), findsOneWidget);

    final split = find.byTooltip('在播放头后插入状态更新（分割区间）');
    await tester.scrollUntilVisible(
      split,
      90,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('timeline-toolbar')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pump();
    await tester.tap(split);
    await tester.pump();
    final view = tester.widget<EditorTimelineView>(timeline);
    expect(view.timeline.tracks[slot]!.map((span) => span.start), [0, 1]);
    expect(view.source, (scene: 0, beat: 0, command: 1));
    expect(
      view.project.scenes.single.beats.first.commands[1].value('text'),
      '跨镜文字',
    );

    await tester.tap(find.text('分镜卡片'));
    await tester.pumpAndSettle();
    expect(timeline, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('4K 宽屏右侧通栏检视面板、可调分栏比例持久化与监视器联动', (tester) async {
    final project = EditorProject.create('4K 轨道重构测试').copyWith(
      scenes: const [
        EditorScene('第一幕', [
          StoryBeat('第一镜', [
            EditCommand('blocker', {'a': '0.3', 'r': '0', 'g': '0', 'b': '0'}),
            EditCommand('subtitle', {'text': '标题字幕', 'x': '200', 'y': '400'}),
            EditCommand('dialogue', {'name': '阿米娅', 'text': '准备出发。'}),
          ]),
          StoryBeat('第二镜', [
            EditCommand('dialogue', {'name': '凯尔希', 'text': '注意观察。'}),
          ]),
        ]),
      ],
    );
    final store = AssetStore();
    addTearDown(store.close);
    await pumpStoryEditor(
      tester,
      project,
      size: const Size(2560, 1440),
      store: store,
    );
    await tester.tap(find.text('编排台'));
    await tester.pumpAndSettle();

    final panel = find.byKey(const ValueKey('timeline-inspector-panel'));
    final monitorBox = find.byKey(const ValueKey('timeline-monitor'));
    expect(panel, findsOneWidget);
    expect(monitorBox, findsOneWidget);
    final initialPanelRect = tester.getRect(panel);
    final initialMonitorRect = tester.getRect(monitorBox);
    expect(initialPanelRect.width, greaterThanOrEqualTo(400));
    expect(initialPanelRect.height, greaterThan(1000));
    expect(initialMonitorRect.height, greaterThanOrEqualTo(200));

    // 监视器不再被 IgnorePointer 屏蔽，可直接调用选中联动滑轨来源。
    final stageFinder = find.descendant(
      of: monitorBox,
      matching: find.byType(EditorStage),
    );
    expect(stageFinder, findsOneWidget);
    final stageWidget = tester.widget<EditorStage>(stageFinder);
    stageWidget.onSelectCommand?.call(1);
    await tester.pumpAndSettle();
    expect(find.text('修改来源会影响整段'), findsOneWidget);
    expect(find.text('定位来源'), findsOneWidget);
    expect(find.text('分割更新'), findsOneWidget);
    expect(find.text('裁尾'), findsOneWidget);

    // 拖拽水平与垂直分割条调整比例并持久化偏好。
    final boardFinder = find.byType(EditorBoardView);
    final initialBoardH = tester.getRect(boardFinder).height;
    final hSplitter = find.byKey(const ValueKey('board-timeline-splitter'));
    await tester.drag(hSplitter, const Offset(0, -140));
    await tester.pumpAndSettle();
    expect(tester.getRect(boardFinder).height, lessThan(initialBoardH));
    expect(store.playbackSettings.editorBoardTimelineRatio, lessThan(0.60));

    final vSplitter = find.byKey(const ValueKey('timeline-panel-splitter'));
    // 验证极小位移（小于传统 18px 拖动阈值）以及同一帧内多步拖动也能立即累计响应。
    final microDrag = await tester.startGesture(
      tester.getCenter(vSplitter),
      kind: PointerDeviceKind.mouse,
    );
    await microDrag.moveBy(const Offset(-6, 0));
    await microDrag.moveBy(const Offset(-6, 0));
    await tester.pump();
    expect(
      tester.getRect(panel).width,
      closeTo(initialPanelRect.width + 12, 0.5),
    );
    await microDrag.up();
    await tester.pumpAndSettle();

    await tester.drag(vSplitter, const Offset(-68, 0));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(panel).width,
      closeTo(initialPanelRect.width + 80, 1.0),
    );
    expect(store.playbackSettings.editorTimelinePanelWidth, isNotNull);

    // 双击垂直分割条恢复自适应宽度。
    await tester.tap(vSplitter);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(vSplitter);
    await tester.pumpAndSettle();
    expect(store.playbackSettings.editorTimelinePanelWidth, isNull);

    // 折叠与展开右侧检视面板，以及专注滑轨模式。
    await tester.tap(find.byKey(const ValueKey('timeline-panel-collapse')));
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(
      find.byKey(const ValueKey('timeline-panel-collapsed-strip')),
      findsOneWidget,
    );
    expect(store.playbackSettings.editorTimelinePanelCollapsed, isTrue);

    await tester.tap(find.byKey(const ValueKey('timeline-panel-expand')));
    await tester.pumpAndSettle();
    expect(panel, findsOneWidget);
    expect(store.playbackSettings.editorTimelinePanelCollapsed, isFalse);

    await tester.tap(find.byKey(const ValueKey('timeline-focus-toggle')));
    await tester.pumpAndSettle();
    expect(boardFinder, findsNothing);
    await tester.tap(find.byKey(const ValueKey('timeline-focus-toggle')));
    await tester.pumpAndSettle();
    expect(boardFinder, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('临界桌面宽度下轨道区保持外部检视面板不重复渲染缩略监视器', (tester) async {
    final project = EditorProject.create('临界宽度轨道').copyWith(
      scenes: const [
        EditorScene('第一幕', [
          StoryBeat('第一镜', [
            EditCommand('subtitle', {'text': '临界测试'}),
          ]),
        ]),
      ],
    );
    await pumpStoryEditor(tester, project, size: const Size(1120, 720));
    await tester.tap(find.text('编排台'));
    await tester.pumpAndSettle();

    expect(find.byType(EditorStage), findsOneWidget);
    expect(
      find.byKey(const ValueKey('timeline-inspector-panel')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('轨道双柄自由拖长/缩短、1 列恢复拉长、调起点、Esc 取消与保持选中态', (tester) async {
    final project = EditorProject.create('双柄轨道交互').copyWith(
      scenes: const [
        EditorScene('第一幕', [
          StoryBeat('第一镜', [
            EditCommand('dialogue', {'name': '甲', 'text': '前导'}),
            EditCommand('subtitle', {'text': '标题', 'x': '200', 'y': '400'}),
            EditCommand('subtitle', {'text': ''}),
            EditCommand('dialogue', {'name': '甲', 'text': '中段'}),
            EditCommand('dialogue', {'name': '甲', 'text': '尾声'}),
          ]),
        ]),
      ],
    );
    await pumpStoryEditor(tester, project, size: const Size(1440, 900));
    await tester.tap(find.text('编排台'));
    await tester.pumpAndSettle();

    const subtitle = (kind: TrackKind.subtitle, id: '');
    final timelineFinder = find.byType(EditorTimelineView);

    // 初始 subtitle 仅 1 列（列 1..2），紧跟清除指令（列 2）：右柄依然可见且可向右拉长
    final rightHandle = find.byKey(
      const ValueKey(('timeline-trim', subtitle, 1)),
    );
    await tester.ensureVisible(rightHandle);
    await tester.pump();
    expect(rightHandle.hitTestable(), findsOneWidget);

    // 拖动右柄到列 4（覆盖中段），期间显示幽灵预览和气泡提示
    final dragExtend = await tester.startGesture(tester.getCenter(rightHandle));
    await dragExtend.moveBy(const Offset(38 * 2, 0));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('timeline-resize-preview')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('timeline-resize-badge')), findsOneWidget);
    await dragExtend.up();
    await tester.pumpAndSettle();

    final afterExtend = tester.widget<EditorTimelineView>(timelineFinder);
    expect(
      afterExtend.project.scenes.single.beats.single.commands.map(
        (c) => '${c.tag}:${c.value('text')}',
      ),
      ['dialogue:前导', 'subtitle:标题', 'dialogue:中段', 'subtitle:', 'dialogue:尾声'],
    );
    // 4-A：右柄调整后保持选中当前片段来源（索引 1）
    expect(afterExtend.source, (scene: 0, beat: 0, command: 1));

    // 继续向右拖到幕尾（列 5）：自动移除退场指令
    final rightHandle2 = find.byKey(
      const ValueKey(('timeline-trim', subtitle, 1)),
    );
    final dragToEnd = await tester.startGesture(tester.getCenter(rightHandle2));
    await dragToEnd.moveBy(const Offset(38 * 2, 0));
    await tester.pump();
    await dragToEnd.up();
    await tester.pumpAndSettle();

    final afterRemove = tester.widget<EditorTimelineView>(timelineFinder);
    expect(
      afterRemove.project.scenes.single.beats.single.commands.map(
        (c) => '${c.tag}:${c.value('text')}',
      ),
      ['dialogue:前导', 'subtitle:标题', 'dialogue:中段', 'dialogue:尾声'],
    );
    expect(afterRemove.source, (scene: 0, beat: 0, command: 1));

    // 向左拖动左柄将 subtitle 提前到列 0（前导之前）
    final leftHandle = find.byKey(
      const ValueKey(('timeline-trim-start', subtitle, 1)),
    );
    expect(leftHandle.hitTestable(), findsOneWidget);
    final dragStart = await tester.startGesture(tester.getCenter(leftHandle));
    await dragStart.moveBy(const Offset(-38, 0));
    await tester.pump();
    await dragStart.up();
    await tester.pumpAndSettle();

    final afterStartMove = tester.widget<EditorTimelineView>(timelineFinder);
    expect(
      afterStartMove.project.scenes.single.beats.single.commands.map(
        (c) => '${c.tag}:${c.value('text')}',
      ),
      ['subtitle:标题', 'dialogue:前导', 'dialogue:中段', 'dialogue:尾声'],
    );
    // 来源跟随移动至新起点（索引 0）
    expect(afterStartMove.source, (scene: 0, beat: 0, command: 0));

    // 拖动右柄途中按 Esc 取消，项目保持不变
    final rightHandle3 = find.byKey(
      const ValueKey(('timeline-trim', subtitle, 0)),
    );
    final beforeEsc = afterStartMove.project;
    final dragCancel = await tester.startGesture(
      tester.getCenter(rightHandle3),
    );
    await dragCancel.moveBy(const Offset(-38 * 2, 0));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('timeline-resize-preview')),
      findsOneWidget,
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.byKey(const ValueKey('timeline-resize-preview')), findsNothing);
    await dragCancel.up();
    await tester.pumpAndSettle();
    expect(
      tester.widget<EditorTimelineView>(timelineFinder).project,
      same(beforeEsc),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('旧版双人 Character 右轨替换只改 name2，左侧 name 不被覆盖', (tester) async {
    final project = EditorProject.create('双人右轨替换').copyWith(
      scenes: const [
        EditorScene('测试幕', [
          StoryBeat('双人镜', [
            EditCommand('character', {'name': 'actor_a', 'name2': 'actor_b'}),
          ]),
          StoryBeat('换装镜', [
            EditCommand('charslot', {'slot': 'l', 'name': 'actor_c'}),
          ]),
        ]),
      ],
    );
    final resources = EditorPreviewResources(AssetStore());
    addTearDown(resources.dispose);
    (TrackAddress, String, TimelineMaterial)? replaced;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EditorTimelineView(
            timeline: EditorTimeline.of(project, 0),
            project: project,
            playhead: 0,
            source: null,
            affectedCount: 0,
            missing: (_, _) => false,
            monitor: const SizedBox(),
            materials: TimelineMaterialBox(
              project: project,
              resources: resources,
              storage: EditorStorageFake(),
            ),
            inspector: const SizedBox(),
            onSeek: (_) {},
            onSelectSource: (_, _) {},
            onOpen: (_) {},
            onInsert: (_, _, [asset]) {},
            onSplit: (_, _) {},
            onResize: (_) {},
            onReplace: (address, field, material) =>
                replaced = (address, field, material),
            onFreeze: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 素材箱默认展示背景，切到立绘类型才能拖出角色素材。
    final typeFilter = find.byWidgetPredicate(
      (widget) => widget is AkSelect<FieldType>,
    );
    // 素材箱只保留四种持续轨类型，不再暴露音效/特效入口。
    expect(
      tester.widget<AkSelect<FieldType>>(typeFilter).items.map((e) => e.value),
      [
        FieldType.background,
        FieldType.cg,
        FieldType.character,
        FieldType.music,
      ],
    );
    await tester.tap(typeFilter);
    await tester.pumpAndSettle();
    await tester.tap(find.text('立绘').last);
    await tester.pumpAndSettle();
    final right = (kind: TrackKind.character, id: 'r');
    final lane = find.byKey(ValueKey(('timeline-drop', right)));
    final trayItem = find.byKey(
      const ValueKey(('timeline-material', FieldType.character, 'actor_c')),
    );
    final laneRect = tester.getRect(lane);
    final drag = await tester.startGesture(tester.getCenter(trayItem));
    await tester.pump(const Duration(milliseconds: 250));
    await drag.moveTo(Offset(laneRect.left + 38 * 0.5, laneRect.center.dy));
    await tester.pump();
    await drag.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('替换该片段素材（保留原位置与过渡）'));
    await tester.pump(const Duration(milliseconds: 300));

    // 右轨来源槽位是 name2；替换只改 name2，左侧 name 与其他参数不受影响。
    expect(replaced?.$1, (scene: 0, beat: 0, command: 0));
    expect(replaced?.$2, 'name2');
    expect(replaced?.$3.key, 'actor_c');
    final next = project.scenes[0].beats[0].commands[0].withArgs({
      replaced!.$2: replaced!.$3.key,
    });
    expect(next.value('name'), 'actor_a');
    expect(next.value('name2'), 'actor_c');
  });

  testWidgets('时间轴素材箱显示语义短名，悬浮提示与右键菜单含原键，复制仍为原始规范键', (tester) async {
    String? copiedText;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final indexFuture = Future<EditorMaterialIndex>.value(
      _semanticMaterialIndex(),
    );
    final store = AssetStore();
    addTearDown(store.close);
    final resources = EditorPreviewResources(store, materialIndex: indexFuture);
    addTearDown(resources.dispose);
    final storage = EditorStorageFake();
    final project = EditorProject.create('素材箱语义测试').copyWith(
      scenes: const [
        EditorScene('第一幕', [
          StoryBeat('分镜一', [
            EditCommand('background', {'image': 'bg_corridor'}),
            EditCommand('charslot', {'slot': 'm', 'name': 'avg_003_kalts_1#2'}),
          ]),
        ]),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 720,
            child: TimelineMaterialBox(
              project: project,
              resources: resources,
              storage: storage,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('罗德岛走廊'), findsOneWidget);
    final bgChip = tester.widget<AkChip>(
      find.ancestor(of: find.text('罗德岛走廊'), matching: find.byType(AkChip)),
    );
    expect(bgChip.tooltip, contains('bg_corridor'));

    final bgTray = find.byKey(
      const ValueKey((
        'timeline-material',
        FieldType.background,
        'bg_corridor',
      )),
    );
    await tester.tapAt(
      tester.getCenter(bgTray),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    expect(find.text('罗德岛走廊 (bg_corridor)'), findsOneWidget);
    await tester.tap(find.text('复制素材键名'));
    await tester.pumpAndSettle();
    expect(copiedText, 'bg_corridor');

    // 切换至立绘分类并验证表情序号回显与原键复制。
    await tester.tap(find.text('背景'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('立绘'));
    await tester.pumpAndSettle();

    expect(find.text('凯尔希 · 表情 2'), findsOneWidget);
    final charChip = tester.widget<AkChip>(
      find.ancestor(
        of: find.text('凯尔希 · 表情 2'),
        matching: find.byType(AkChip),
      ),
    );
    expect(charChip.tooltip, contains('avg_003_kalts_1#2'));

    final charTray = find.byKey(
      const ValueKey((
        'timeline-material',
        FieldType.character,
        'avg_003_kalts_1#2',
      )),
    );
    await tester.tapAt(
      tester.getCenter(charTray),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    expect(find.text('凯尔希 · 表情 2 (avg_003_kalts_1#2)'), findsOneWidget);
    await tester.tap(find.text('复制素材键名'));
    await tester.pumpAndSettle();
    expect(copiedText, 'avg_003_kalts_1#2');
  });
}

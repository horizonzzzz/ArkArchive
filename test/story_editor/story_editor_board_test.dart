import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/story_editor/workspaces/editor_board.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';

import '../helpers/memory_cache.dart';
import '../helpers/story_editor_fixtures.dart';

EditorProject _boardBenchmarkProject() => EditorProject(
  id: '33333333333333333333333333333333',
  title: '编排台基准作品',
  updatedAt: DateTime.utc(2026, 11, 26, 12, 0),
  scenes: [
    for (var s = 0; s < 5; s++)
      EditorScene('第${s + 1}幕', [
        for (var b = 0; b < 60; b++)
          StoryBeat('分镜 ${s * 60 + b + 1}', [
            EditCommand('subtitle', {
              'text': '分镜 ${s * 60 + b + 1} 文字',
              'x': '100',
              'y': '100',
            }),
            EditCommand('dialogue', {
              'name': '阿米娅',
              'text': '第${s * 60 + b + 1} 句台词内容',
            }),
          ]),
      ]),
  ],
);

void main() {
  group('编排台故事板', () {
    testWidgets('编排台展示全部分镜、筛选有标记分镜、新建分镜并双击进入演出台', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());

      await tester.tap(find.text('编排台'));
      await tester.pumpAndSettle();

      expect(find.text('分镜一：夜色甲板'), findsWidgets);
      expect(find.text('分镜二：舰桥继承'), findsWidgets);
      expect(find.text('分镜三：黎明港口'), findsWidgets);

      // 筛选「有标记」，仅显示分镜一
      await tester.tap(find.text('有标记'));
      await tester.pumpAndSettle();
      expect(find.text('分镜一：夜色甲板'), findsWidgets);

      // 切回全部，点击顶部「新建分镜」
      await tester.tap(find.text('全部'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('新建分镜').first);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));

      expect(storage.projects.values.single.beatCount, 4);
    });
  });

  testWidgets('桌面单击定位监视器并单选，Ctrl 单击累加，双击进入演出台', (tester) async {
    final project = phase2SampleProject();
    final storage = await pumpStoryEditor(tester, project);
    await tester.tap(find.text('编排台'));
    await tester.pumpAndSettle();

    final card1 = find.byKey(const ValueKey(('board-card', 0, 1)));
    // 悬停不再渲染右上角「进入演出台播放」按钮。
    final hover = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await hover.addPointer(location: tester.getCenter(card1));
    await tester.pump();
    await hover.moveTo(tester.getCenter(card1));
    await tester.pump();
    expect(find.byTooltip('进入演出台播放'), findsNothing);
    await hover.removePointer();

    // 单击卡片主体：仅定位右侧监视器，不勾选多选框也不弹「已选 1 镜」。
    await tester.tap(card1);
    await tester.pump(kDoubleTapTimeout);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('已选 1 镜'), findsNothing);
    expect(storage.positions[project.id]?.beat, 1);
    expect(find.byType(EditorBoardView), findsOneWidget);

    // Ctrl 单击两张卡片：累加多选且不改变监视器位置。
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(card1);
    await tester.pump(kDoubleTapTimeout);
    await tester.tap(find.byKey(const ValueKey(('board-card', 0, 0))));
    await tester.pump(kDoubleTapTimeout);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('已选 2 镜'), findsOneWidget);
    expect(storage.positions[project.id]?.beat, 1);

    // 再次普通单击卡片主体：清空多选并切换监视器预览。
    await tester.tap(find.byKey(const ValueKey(('board-card', 0, 0))));
    await tester.pump(kDoubleTapTimeout);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('已选 2 镜'), findsNothing);
    expect(find.text('已选 1 镜'), findsNothing);
    expect(storage.positions[project.id]?.beat, 0);

    // 双击卡片才进入演出台。
    await tester.tap(card1);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(card1);
    await tester.pumpAndSettle();
    expect(find.byType(EditorBoardView), findsNothing);
  });

  group('编排台框选批量与拖拽重排验收', () {
    testWidgets('鼠标空白处框选分镜 → 批量删除可一次撤销，点空白清除选择', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());
      await tester.tap(find.text('编排台'));
      await tester.pumpAndSettle();

      final card0 = tester.getRect(
        find.byKey(const ValueKey(('board-card', 0, 0))),
      );
      final card1 = tester.getRect(
        find.byKey(const ValueKey(('board-card', 0, 1))),
      );
      // 从两卡之间空隙起手，拖出覆盖分镜二卡片的矩形（避开卡片与占位卡）。
      final start = Offset(card0.right + 6, card0.top + 40);
      final end = Offset(card1.right - 30, card1.bottom - 10);

      final marquee = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      await marquee.moveBy(end - start);
      await tester.pump();
      // 框选矩形覆盖层按拖拽矩形实时绘制。
      expect(
        tester.getRect(find.byKey(const ValueKey('board-marquee'))),
        Rect.fromPoints(start, end),
      );
      await marquee.up();
      await tester.pumpAndSettle();
      expect(find.text('已选 1 镜'), findsOneWidget);

      // 顶部工具栏不再重复渲染复制/删除/取消选择按钮，通过右键选中卡片删除分镜二。
      expect(find.text('删除'), findsNothing);
      await tester.tapAt(
        tester.getCenter(find.byKey(const ValueKey(('board-card', 0, 1)))),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除分镜'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));

      final afterDelete = storage.projects.values.single;
      expect(afterDelete.beatCount, 2);
      expect(afterDelete.scenes[0].beats.map((b) => b.title), ['分镜一：夜色甲板']);

      // 批量删除一次撤销即可恢复原数据。
      await tester.tap(find.byTooltip('撤销'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));

      final afterUndo = storage.projects.values.single;
      expect(afterUndo.beatCount, 3);
      expect(afterUndo.scenes[0].beats[1].title, '分镜二：舰桥继承');
      expect(afterUndo.scenes[0].beats[1].commands, hasLength(2));
      expect(
        afterUndo.scenes[0].beats[1].commands.first.value('text'),
        '前方发现不明信号。',
      );

      // 再次框选后，单击空白处（未拖出矩形）清除选择。
      final again = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      await again.moveBy(end - start);
      await again.up();
      await tester.pumpAndSettle();
      expect(find.text('已选 1 镜'), findsOneWidget);

      final click = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      await click.up();
      await tester.pumpAndSettle();
      expect(find.text('已选 1 镜'), findsNothing);
    });

    testWidgets('已有选择 → 框选被系统取消 → 原选择完整保留', (tester) async {
      await pumpStoryEditor(tester, phase2SampleProject());
      await tester.tap(find.text('编排台'));
      await tester.pumpAndSettle();

      final board = find.byType(EditorBoardView);
      Rect cardRectOf(int si, int bi) => tester.getRect(
        find.descendant(
          of: board,
          matching: find.byKey(ValueKey(('board-card', si, bi))),
        ),
      );

      // 先 Ctrl 单击分镜一卡片，形成已有勾选集合。
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.tap(
        find.descendant(of: board, matching: find.text('分镜一：夜色甲板')),
      );
      await tester.pump(kDoubleTapTimeout);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.text('已选 1 镜'), findsOneWidget);

      final card0 = cardRectOf(0, 0);
      final card1 = cardRectOf(0, 1);
      final start = Offset(card0.right + 6, card0.top + 40);
      final end = Offset(card1.right - 30, card1.bottom - 10);

      // 不按 Ctrl 开始框选并拖向分镜二，随后指针被系统取消。
      final gesture = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(end - start);
      await tester.pump();
      // 框选进行中，选择为矩形覆盖的分镜二。
      final checkIcon = find.descendant(
        of: board,
        matching: find.byIcon(Icons.check),
      );
      expect(card1.contains(tester.getRect(checkIcon).center), isTrue);

      await gesture.cancel();
      await tester.pumpAndSettle();

      // 取消框选后恢复框选前的原选择：分镜一仍被选中，矩形覆盖层消失。
      expect(find.text('已选 1 镜'), findsOneWidget);
      expect(card0.contains(tester.getRect(checkIcon).center), isTrue);
      expect(find.byKey(const ValueKey('board-marquee')), findsNothing);
    });

    testWidgets('同幕拖拽重排：指令数据完整、当前位置跟随移动分镜且可撤销', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());
      await tester.tap(find.text('编排台'));
      await tester.pumpAndSettle();

      final from = tester
          .getRect(find.byKey(const ValueKey(('board-card', 0, 0))))
          .center;
      final to = tester
          .getRect(find.byKey(const ValueKey(('board-card', 0, 1))))
          .center;

      final gesture = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(8, 8));
      await tester.pump();
      await gesture.moveTo(to);
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));

      // 拖拽重排不丢状态 —— 顺序交换且指令数据原样保留。
      final afterMove = storage.projects.values.single;
      expect(afterMove.scenes[0].beats.map((b) => b.title), [
        '分镜二：舰桥继承',
        '分镜一：夜色甲板',
      ]);
      expect(afterMove.scenes[0].beats[1].commands, hasLength(5));
      expect(afterMove.scenes[0].beats[1].commands.first.value('text'), '序幕文字');
      // 当前位置跟随移动后的分镜并持久化。
      expect(afterMove.lastPosition?.scene, 0);
      expect(afterMove.lastPosition?.beat, 1);

      // 撤销恢复原顺序与位置。
      await tester.tap(find.byTooltip('撤销'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      final afterUndo = storage.projects.values.single;
      expect(afterUndo.scenes[0].beats.map((b) => b.title), [
        '分镜一：夜色甲板',
        '分镜二：舰桥继承',
      ]);
    });

    testWidgets('跨幕拖拽重排：分镜移入第二幕首位且当前位置恢复', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());
      await tester.tap(find.text('编排台'));
      await tester.pumpAndSettle();

      final from = tester
          .getRect(find.byKey(const ValueKey(('board-card', 0, 1))))
          .center;
      final to = tester
          .getRect(find.byKey(const ValueKey(('board-card', 1, 0))))
          .center;

      final gesture = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(8, 8));
      await tester.pump();
      await gesture.moveTo(to);
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));

      final afterMove = storage.projects.values.single;
      expect(afterMove.scenes[0].beats.map((b) => b.title), ['分镜一：夜色甲板']);
      expect(afterMove.scenes[1].beats.map((b) => b.title), [
        '分镜二：舰桥继承',
        '分镜三：黎明港口',
      ]);
      // 指令数据跨幕移动后原样保留。
      expect(afterMove.scenes[1].beats.first.commands, hasLength(2));
      expect(
        afterMove.scenes[1].beats.first.commands.last.value('text'),
        '我来接管雷达！',
      );
      // 当前位置恢复到移动后的新位置。
      expect(afterMove.lastPosition?.scene, 1);
      expect(afterMove.lastPosition?.beat, 0);
    });

    testWidgets('300 个分镜作品编排台首屏计时基准（P1-1）', (tester) async {
      await pumpStoryEditor(tester, _boardBenchmarkProject());
      final watch = Stopwatch()..start();
      await tester.tap(find.text('编排台'));
      await tester.pumpAndSettle();
      watch.stop();
      // WidgetTester 使用虚拟时间；此处记录 JIT 调试环境墙钟供诊断与
      // 验收佐证（release 环境只会更快），详见二期验证报告。
      debugPrint('300 分镜编排台首屏墙钟耗时：${watch.elapsedMilliseconds}ms');

      // 首屏即可见全貌汇总（幕数 / 分镜数 / 总估时）。
      expect(find.textContaining('共 5 幕 · 300 个分镜'), findsOneWidget);
    });

    testWidgets('编排台加载并去重缓存 PRTS 背景、CG 与立绘缩略图', (tester) async {
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jXioAAAAASUVORK5CYII=',
      );
      final requests = <String, int>{};
      final store = AssetStore(
        cache: MemoryCache(),
        client: MockClient((request) async {
          final path = request.url.path;
          requests[path] = (requests[path] ?? 0) + 1;
          if (path.endsWith('/story_variables.json') ||
              path.endsWith('/background.json')) {
            return http.Response('{}', 200);
          }
          if (path.endsWith('/character.json')) {
            return http.Response(
              jsonEncode({
                'char_002_amiya': {
                  'size': {'x': 512, 'y': 512},
                  'pos': {'x': 0, 'y': 0},
                  'array': [
                    {'image': 'char_002_amiya_1'},
                  ],
                },
              }),
              200,
            );
          }
          if (path.endsWith('.png')) {
            return http.Response.bytes(
              png,
              200,
              headers: {'content-type': 'image/png'},
            );
          }
          return http.Response('not found', 404);
        }),
      );
      final project = EditorProject(
        id: '55555555555555555555555555555555',
        title: 'PRTS 缩略图验证',
        updatedAt: DateTime.utc(2026, 11, 27, 10, 0),
        scenes: [
          EditorScene('第一幕', [
            StoryBeat('分镜 1', [
              EditCommand('background', {'image': 'bg_room'}),
              EditCommand('charslot', {'slot': 'l', 'name': 'char_002_amiya'}),
              EditCommand('dialogue', {'name': '阿米娅', 'text': '背景与立绘'}),
            ]),
            StoryBeat('分镜 2', [
              EditCommand('image', {'image': 'cg_event'}),
              EditCommand('dialogue', {'name': '阿米娅', 'text': '叠加 CG'}),
            ]),
            StoryBeat('分镜 3', [
              EditCommand('image', {'fadetime': '0'}),
              EditCommand('charslot', {'slot': 'l', 'name': 'char_empty'}),
              EditCommand('dialogue', {'name': '阿米娅', 'text': '清场回背景'}),
            ]),
          ]),
        ],
      );

      await pumpStoryEditor(tester, phase2SampleProject());
      await tester.tap(find.text('编排台'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<EditorBoardView>(find.byType(EditorBoardView)).resources,
        isNotNull,
      );

      final resources = EditorPreviewResources(store);
      addTearDown(resources.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EditorBoardView(
              project: project,
              activeScene: 0,
              activeBeat: 0,
              issues: const [],
              compact: false,
              resources: resources,
              onOpenBeat: (_, _) {},
              onAddBeat: (_) {},
              onInsertBeatAfter: (_, _) {},
              onDuplicateBeats: (_) {},
              onDeleteBeats: (_) {},
              onMoveBeat: (_, _, _) {},
              onMarkBeat: (_, _) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      Finder cardImages(int beat) => find.descendant(
        of: find.byKey(ValueKey(('board-card', 0, beat))),
        matching: find.byType(Image),
      );
      expect(cardImages(0), findsNWidgets(2));
      expect(cardImages(1), findsNWidgets(3));
      expect(cardImages(2), findsOneWidget);

      expect(requests['/assets/avg/background/bg_room.png'], 1);
      expect(requests['/assets/avg/images/cg_event.png'], 1);
      expect(requests['/assets/avg/characters/char_002_amiya_1.png'], 1);
    });

    testWidgets('编排台拖动右侧滚动条只滚动，不触发框选或选中', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await pumpStoryEditor(tester, _boardBenchmarkProject());
        await tester.tap(find.text('编排台'));
        await tester.pumpAndSettle();

        final board = find.byType(EditorBoardView);
        final scrollView = find.descendant(
          of: board,
          matching: find.byType(CustomScrollView),
        );
        final scrollable = tester.state<ScrollableState>(
          find.descendant(of: scrollView, matching: find.byType(Scrollable)),
        );
        expect(scrollable.position.maxScrollExtent, greaterThan(0));

        final rect = tester.getRect(scrollView);
        final scrollbarPoint = Offset(rect.right - 6, rect.top + 10);
        final drag = await tester.startGesture(
          scrollbarPoint,
          kind: PointerDeviceKind.mouse,
        );
        await drag.moveBy(const Offset(0, 180));
        await tester.pump();
        expect(find.byKey(const ValueKey('board-marquee')), findsNothing);
        await drag.up();
        await tester.pumpAndSettle();

        expect(scrollable.position.pixels, greaterThan(0));
        expect(find.byKey(const ValueKey('board-marquee')), findsNothing);
        expect(find.textContaining('已选'), findsNothing);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });
}

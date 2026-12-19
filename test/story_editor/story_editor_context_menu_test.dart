import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/panels/editor_structure.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/timeline/editor_timeline.dart';
import 'package:arknights_story_player/story_editor/workspaces/editor_board.dart';
import 'package:arknights_story_player/story_editor/workspaces/editor_script.dart';

import '../helpers/story_editor_fixtures.dart';

Future<void> _rightClick(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tapAt(tester.getCenter(finder), buttons: kSecondaryMouseButton);
  await tester.pumpAndSettle();
}

void main() {
  group('剧情编辑器桌面右键菜单与界面精简', () {
    testWidgets('结构树移除常驻菜单按钮，右键幕与分镜可执行新建与复制', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());
      final tree = find.byType(EditorStructureTree);

      // 结构树节点不再保留常驻的 AkMenuButton。
      expect(
        find.descendant(of: tree, matching: find.byType(AkMenuButton<String>)),
        findsNothing,
      );

      // 右键第一幕 -> 新建分镜。
      await _rightClick(tester, find.byKey(const ValueKey(('tree-scene', 0))));
      await tester.tap(find.text('新建分镜').last);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(storage.projects.values.single.scenes[0].beats, hasLength(3));

      // 右键分镜一 -> 复制分镜。
      await _rightClick(tester, find.byKey(const ValueKey(('tree-beat', 0, 0))));
      await tester.tap(find.text('复制分镜').last);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(storage.projects.values.single.scenes[0].beats, hasLength(4));
      expect(
        storage.projects.values.single.scenes[0].beats[1].title,
        '分镜一：夜色甲板 副本',
      );
    });

    testWidgets('编排台故事板移除单卡菜单按钮，支持单卡、多选与幕标题右键操作', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());
      await tester.tap(find.text('编排台'));
      await tester.pumpAndSettle();

      final board = find.byType(EditorBoardView);
      expect(
        find.descendant(of: board, matching: find.byType(AkMenuButton<String>)),
        findsNothing,
      );

      // 右键幕标题 -> 选中本幕全部 2 镜。
      await _rightClick(
        tester,
        find.byKey(const ValueKey(('board-scene-header', 0))),
      );
      await tester.tap(find.text('选中本幕全部 2 镜'));
      await tester.pumpAndSettle();
      expect(find.text('已选 2 镜'), findsOneWidget);

      // 右键已选中的卡片 -> 弹出多选批量菜单并一次性复制 2 镜。
      await _rightClick(tester, find.byKey(const ValueKey(('board-card', 0, 0))));
      expect(find.text('已选 2 个分镜'), findsOneWidget);
      await tester.tap(find.text('复制已选 2 镜'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(storage.projects.values.single.scenes[0].beats, hasLength(4));

      // 单选态右键单张卡片 -> 删除分镜。
      await _rightClick(tester, find.byKey(const ValueKey(('board-card', 0, 1))));
      await tester.tap(find.text('删除分镜'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(storage.projects.values.single.scenes[0].beats, hasLength(3));
    });

    testWidgets('编排台可视化轨道精简桌面重复按钮，右键片段可分割、右键轨道头可筛选、右键素材箱可插入', (tester) async {
      final asset = EditorAsset.create(
        '右键背景.png',
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jXioAAAAASUVORK5CYII=',
        ),
        width: 1,
        height: 1,
      );
      final project = EditorProject.create('轨道右键测试').copyWith(
        assets: {asset.key: asset},
        scenes: const [
          EditorScene('第一幕', [
            StoryBeat('分镜一', [
              EditCommand('subtitle', {'text': '持续字幕', 'x': '200', 'y': '300'}),
              EditCommand('dialogue', {'name': '阿米娅', 'text': '第一句'}),
              EditCommand('dialogue', {'name': '凯尔希', 'text': '第二句'}),
            ]),
          ]),
        ],
      );
      final storage = await pumpStoryEditor(tester, project);
      await tester.tap(find.text('编排台'));
      await tester.pumpAndSettle();

      // 桌面外部检视面板激活时，轨道工具栏不再重复显示「分割区间」等 4 个图标按钮。
      final toolbar = find.byKey(const ValueKey('timeline-toolbar'));
      expect(
        find.descendant(
          of: toolbar,
          matching: find.byTooltip('在播放头后插入状态更新（分割区间）'),
        ),
        findsNothing,
      );

      // 右键字幕色块左半段 -> 在此处分割更新。
      const subtitleSlot = (kind: TrackKind.subtitle, id: '');
      final clip = find.byKey(const ValueKey(('timeline-clip', subtitleSlot, 0)));
      await tester.ensureVisible(clip);
      await tester.pump();
      final clipRect = tester.getRect(clip);
      await tester.tapAt(
        Offset(clipRect.left + 19, clipRect.center.dy),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('在此处分割更新'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        storage.projects.values.single.scenes[0].beats[0].commands
            .where((c) => c.tag == 'subtitle')
            .length,
        2,
      );

      // 右键舞台文字轨道头 -> 仅看「舞台文字」轨道。
      await _rightClick(
        tester,
        find.byKey(const ValueKey(('timeline-header', subtitleSlot))),
      );
      await tester.tap(find.text('仅看「舞台文字」轨道'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          const ValueKey(('timeline-lane', (kind: TrackKind.background, id: ''))),
        ),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey(('timeline-lane', subtitleSlot))),
        findsOneWidget,
      );

      // 右键素材箱背景素材 -> 插入到背景轨（播放头后）。
      // 插入图片后舞台监视器会在宿主线程异步解码纹理并展示不确定进度条，用定长 pump 推进防抖保存。
      final trayItem = find.byKey(
        ValueKey(('timeline-material', FieldType.background, asset.key)),
      );
      await _rightClick(tester, trayItem);
      await tester.tap(find.text('插入到背景轨（播放头后）'));
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        storage.projects.values.single.scenes[0].beats[0].commands.any(
          (c) => c.tag == 'background' && c.value('image') == asset.key,
        ),
        isTrue,
      );
    });

    testWidgets('剧本台精简尾部列与未选批量条，右键行可插入对白、选中同说话人并删除', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());
      await tester.tap(find.text('剧本台'));
      await tester.pumpAndSettle();

      // 未勾选任何行时，顶栏隐藏批量替换输入框，且不再有行尾「定位到演出台」按钮列。
      expect(find.byKey(const ValueKey('script-batch-speaker')), findsNothing);
      expect(
        find.descendant(
          of: find.byType(EditorScriptView),
          matching: find.byTooltip('定位到演出台'),
        ),
        findsNothing,
      );

      // 右键第一条对白（0:0:1，阿米娅）-> 在此后插入对白（继承说话人）。
      await _rightClick(tester, find.byKey(const ValueKey(('script-row', '0:0:1'))));
      await tester.tap(find.text('在此后插入对白'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      final cmdsAfterInsert =
          storage.projects.values.single.scenes[0].beats[0].commands;
      expect(cmdsAfterInsert[2].tag, 'dialogue');
      expect(cmdsAfterInsert[2].value('name'), '阿米娅');

      // 右键阿米娅对白 -> 选中「阿米娅」全部行 -> 批量替换输入框出现。
      await _rightClick(tester, find.byKey(const ValueKey(('script-row', '0:0:1'))));
      await tester.tap(find.text('选中「阿米娅」全部行'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('script-batch-speaker')), findsOneWidget);

      // 右键新插入的空对白行（0:0:2）-> 删除此行（当前多选态则右键删除全部选中或先取消选择）。
      await _rightClick(tester, find.byKey(const ValueKey(('script-row', '0:0:2'))));
      await tester.tap(find.text('取消选择'));
      await tester.pumpAndSettle();
      await _rightClick(tester, find.byKey(const ValueKey(('script-row', '0:0:2'))));
      await tester.tap(find.text('删除此行'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        storage.projects.values.single.scenes[0].beats[0].commands,
        hasLength(5),
      );
    });

    testWidgets('多选时粘贴到右键行之后，而不是最后选中的行之后', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());
      final dialogue = find.text('对白：博士，天快亮了。');
      await _rightClick(tester, dialogue);
      await tester.tap(find.text('复制').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('选择与批量'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全选指令（Ctrl+A）'));
      await tester.pumpAndSettle();
      await _rightClick(tester, dialogue);
      await tester.tap(find.text('粘贴到此处后'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      final commands = storage.projects.values.single.scenes.first.beats.first.commands;
      expect(commands, hasLength(6));
      expect(commands[2].tag, 'dialogue');
      expect(commands[2].value('name'), '阿米娅');
    });

    testWidgets('演出台桌面指令行移除常驻菜单按钮，右键展示快捷键并可创建副本', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());

      // 桌面演出台指令行不再渲染每行常驻的「指令操作」按钮，宽屏指令头隐藏重复分镜按钮。
      expect(find.byTooltip('指令操作 1'), findsNothing);
      expect(find.byTooltip('分镜操作'), findsNothing);
      expect(find.byTooltip('添加分镜'), findsNothing);

      // 右键指令行 -> 展示快捷标签并执行创建副本。
      await _rightClick(tester, find.text('对白：博士，天快亮了。'));
      expect(find.text('Ctrl+D'), findsOneWidget);
      await tester.tap(find.text('创建副本'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        storage.projects.values.single.scenes[0].beats[0].commands,
        hasLength(6),
      );

      // 右键舞台背景可放大舞台。
      await _rightClick(tester, find.byKey(const ValueKey('stage-bg-context')));
      await tester.tap(find.text('放大舞台'));
      await tester.pumpAndSettle();
      expect(find.text('125%'), findsOneWidget);
    });

    testWidgets('剧本台行内未按回车提交时右键复制台词，先提交并复制最新内容（P3-1）', (tester) async {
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

      final storage = await pumpStoryEditor(tester, phase2SampleProject());
      await tester.tap(find.text('剧本台'));
      await tester.pumpAndSettle();

      // 剧本台选中行后顶栏不重复展示「删除选中」按钮。
      await tester.tap(find.byKey(const ValueKey('script-select-all')));
      await tester.pumpAndSettle();
      expect(find.text('删除选中'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('script-select-all')));
      await tester.pumpAndSettle();

      // 点开第一句对白单元格修改但不按回车。
      await tester.tap(
        find.byKey(const ValueKey(('script-cell', '0:0:1', false))),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).first, '未按回车的新台词');
      await tester.pump();

      // 右键该行非输入框区域（说话人单元格）并点击「复制台词文本」。
      await _rightClick(
        tester,
        find.byKey(const ValueKey(('script-cell', '0:0:1', true))),
      );
      await tester.tap(find.text('复制台词文本'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));

      expect(copiedText, '阿米娅：未按回车的新台词');
      expect(
        storage.projects.values.single.scenes[0].beats[0].commands[1]
            .value('text'),
        '未按回车的新台词',
      );
    });

    testWidgets('宽屏触控长按结构树节点与指令行可呼出上下文菜单（P3-2）', (tester) async {
      await pumpStoryEditor(tester, phase2SampleProject());

      // 长按结构树幕节点 -> 呼出幕操作菜单。
      await tester.longPress(find.byKey(const ValueKey(('tree-scene', 0))));
      await tester.pumpAndSettle();
      expect(find.text('重命名幕'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // 长按结构树分镜节点 -> 呼出分镜操作菜单。
      await tester.longPress(find.byKey(const ValueKey(('tree-beat', 0, 0))));
      await tester.pumpAndSettle();
      expect(find.text('从本镜全屏试播'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // 宽屏长按指令行 -> 呼出指令操作菜单。
      await tester.longPress(find.text('对白：博士，天快亮了。'));
      await tester.pumpAndSettle();
      expect(find.text('在此之前插入指令…'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
    });

    testWidgets('宽屏指令行悬停显现 + 插入与 ⋯ 菜单入口（S-05）', (tester) async {
      await pumpStoryEditor(tester, phase2SampleProject());
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await tester.pump();

      // 未悬停未选中时不显现行尾操作按钮
      expect(find.byKey(const ValueKey('command-insert-1')), findsNothing);
      expect(find.byKey(const ValueKey('command-more-1')), findsNothing);

      // 悬停第 1 行显现 + 与 ⋯ 按钮
      await mouse.moveTo(tester.getCenter(find.byKey(const ValueKey('command-1'))));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('command-insert-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('command-more-1')), findsOneWidget);

      // 点击 + 打开在此之后插入弹窗
      await tester.tap(find.byKey(const ValueKey('command-insert-1')));
      await tester.pumpAndSettle();
      expect(find.text('在此之后插入'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      // 点击 ⋯ 打开与右键一致的菜单
      await mouse.moveTo(tester.getCenter(find.byKey(const ValueKey('command-1'))));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('command-more-1')));
      await tester.pumpAndSettle();
      expect(find.text('在此之前插入指令…'), findsOneWidget);
      expect(find.text('创建副本'), findsOneWidget);
    });
  });
}

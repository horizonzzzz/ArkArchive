import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/panels/editor_inspector.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/story_editor_page.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/ui/story_stage.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/editor_storage_fake.dart';
import '../helpers/story_editor_fixtures.dart';

void main() {
  testWidgets('空作品列表可打开三镜对白示例，修改后落盘保存（S-07）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = EditorStorageFake(roundTripJsonImport: true);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StoryEditorPage(storage: storage, store: AssetStore()),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('体验三镜示例'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('三镜对白示例'), findsAtLeastNWidgets(1));
    // S-07：三镜示例以临时态打开，未修改前不主动写入作品列表。
    expect(storage.projects, isEmpty);

    // 发生首次修改后自动落盘保存。
    await tester.tap(find.byTooltip('添加演出指令'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.enterText(
      find.byKey(const ValueKey('command-chooser-search')),
      '等待',
    );
    await tester.pump();
    await tester.tap(
      find.descendant(
        of: find.descendant(
          of: find.byType(AkDialog),
          matching: find.byType(AkListItem),
        ),
        matching: find.text('等待'),
      ).first,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(storage.projects.values.single.beatCount, 3);
  });

  testWidgets('有作品时先显示列表，选择作品后进入编辑台', (tester) async {
    final storage = EditorStorageFake(roundTripJsonImport: true);
    final project = EditorProject.create('我的测试作品');
    storage.projects[project.id] = project;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StoryEditorPage(storage: storage, store: AssetStore()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('我的作品'), findsOneWidget);
    expect(find.text('我的测试作品'), findsOneWidget);
    expect(find.byTooltip('本地作品'), findsNothing);
    await tester.tap(find.text('我的测试作品'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('本地作品'), findsOneWidget);
  });
  for (final size in [
    const Size(1440, 900),
    const Size(390, 844),
    const Size(844, 390),
  ]) {
    testWidgets('编辑、撤销、试播及导入导出：$size', (tester) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final storage = EditorStorageFake(roundTripJsonImport: true);
      final initial = EditorProject.create('测试剧情');
      storage.projects[initial.id] = initial;
      final store = AssetStore();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StoryEditorPage(
              storage: storage,
              store: store,
              incoming: initial,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> select(String tooltip, String label) async {
        final button = find.byTooltip(tooltip);
        await tester.ensureVisible(button);
        await tester.tap(button);
        await tester.pumpAndSettle();
        final item = find.text(label).last;
        await tester.ensureVisible(item);
        await tester.tap(item);
        if (tooltip == '全屏试播') {
          await tester.pump(const Duration(seconds: 1));
        } else {
          await tester.pumpAndSettle();
        }
      }

      const dialogue = '舞台已就绪';
      await select('添加演出指令', '对白');
      final field = find.byType(TextFormField).last;
      await tester.ensureVisible(field);
      await tester.enterText(field, dialogue);
      await tester.pump();
      await tester.tap(find.byTooltip('撤销'));
      await tester.pumpAndSettle();
      expect(find.text(dialogue), findsNothing);
      await tester.tap(find.byTooltip('重做'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(
        storage.projects.values.single
            .compile()
            .script
            .commands
            .singleWhere((command) => command.tag == 'dialogue')
            .text,
        dialogue,
      );

      expect(find.byTooltip('选择试播范围'), findsNothing);
      await tester.tap(
        size.width <= 600 ? find.byTooltip('全屏试播') : find.text('全屏试播'),
      );
      await tester.pump(const Duration(seconds: 1));
      final stage = tester.widget<StoryStage>(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.byType(StoryStage),
        ),
      );
      expect(stage.engine.state.text, dialogue);
      expect(find.byTooltip('退出试播'), findsOneWidget);
      await tester.tap(find.byTooltip('退出试播'));
      await tester.pump(const Duration(seconds: 1));
      expect(store.playbackProgresses, isEmpty);
      expect(store.completedStories, isEmpty);

      await select('作品操作', '导出…');
      await tester.tap(find.text('导出作品（含上传素材）'));
      await tester.pumpAndSettle();
      expect(storage.lastExportedBytes, isNull);
      final confirmExport = find.widgetWithText(AkButton, '导出作品');
      expect(confirmExport, findsOneWidget);
      await tester.tap(confirmExport);
      await tester.pumpAndSettle();
      expect(storage.lastExportedBytes, isNotNull);
      // 从作品目录直接进入导入流程。
      await tester.tap(find.byTooltip('本地作品'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('导入作品'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('导入作品（.json）'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(storage.projects, hasLength(2));
      expect(
        storage.projects.values.map((p) => p.compile().source).toSet(),
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('空态不会自动创建未命名作品', (tester) async {
    final storage = EditorStorageFake(roundTripJsonImport: true);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StoryEditorPage(storage: storage, store: AssetStore()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('还没有本地作品'), findsOneWidget);
    expect(storage.projects, isEmpty);
    await tester.tap(find.text('新建作品'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '新的作品');
    await tester.tap(find.text('确定'));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();

    expect(storage.projects.values.single.title, '新的作品');
  });

  testWidgets('创作页遵循全局创作设置与基础播放设置', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = EditorStorageFake(roundTripJsonImport: true);
    final project = EditorProject.create('设置联动测试').copyWith(
      scenes: const [
        EditorScene('第一幕', [
          StoryBeat('分镜 1', [
            EditCommand('dialogue', {'name': '博士', 'text': '第一句'}),
          ]),
          StoryBeat('分镜 2', [
            EditCommand('blocker', {'a': '0.5', 'r': '0', 'g': '0', 'b': '0'}),
            EditCommand('dialogue', {'name': '阿米娅', 'text': '第二句'}),
          ]),
        ]),
      ],
    );
    storage.projects[project.id] = project;
    final store = AssetStore();
    addTearDown(store.close);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StoryEditorPage(
            storage: storage,
            store: store,
            incoming: project,
            settings: const PlaybackSettings(
              typingMs: 20,
              autoDelay: 4,
              editorPreviewRange: EditorPreviewRange.full,
              editorExpandAdvanced: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 切到分镜 2 并选中遮罩指令，验证高级分组默认展开。
    await tester.tap(find.text('分镜 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('遮罩'));
    await tester.pumpAndSettle();
    expect(find.text('高级'), findsOneWidget);
    expect(find.text('等待演出完成'), findsOneWidget);

    // 默认试播范围为「从头播放」，点击全屏试播从分镜 1 开始，并应用基础设置的出字间隔与自动等待。
    await tester.tap(find.text('全屏试播'));
    await tester.pump(const Duration(milliseconds: 500));
    final stage = tester.widget<StoryStage>(
      find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(StoryStage),
      ),
    );
    expect(stage.engine.typingInterval, const Duration(milliseconds: 20));
    expect(stage.engine.autoWaitSeconds, 4);
    expect(stage.engine.state.text, '第一句');
    await tester.tap(find.byTooltip('退出试播'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('我的作品列表页重命名和删除作品不误报失败', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = EditorStorageFake(roundTripJsonImport: true);
    final first = EditorProject.create('作品甲');
    final second = EditorProject.create('作品乙');
    storage.projects[first.id] = first;
    storage.projects[second.id] = second;
    final store = AssetStore();
    addTearDown(store.close);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StoryEditorPage(storage: storage, store: store),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('我的作品'), findsOneWidget);
    await tester.tap(find.byTooltip('作品操作').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('重命名'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '作品甲改');
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.text('重命名失败，请稍后重试'), findsNothing);
    expect(find.text('作品甲改'), findsOneWidget);

    await tester.tap(find.byTooltip('作品操作').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(find.text('删除失败，请稍后重试'), findsNothing);
    // S-07：删除先移入「最近删除」软删除区，活跃作品剩余 1 项，软删除 1 项。
    final active = storage.projects.values.where((p) => p.deletedAt == null);
    final trashed = storage.projects.values.where((p) => p.deletedAt != null);
    expect(active, hasLength(1));
    expect(trashed, hasLength(1));
    expect(find.textContaining('最近删除'), findsOneWidget);
  });

  testWidgets('指令选择器支持搜索过滤、拼音首字母、键盘导航、中文说明与最近使用置顶（S-04）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = EditorStorageFake(roundTripJsonImport: true);
    final project = EditorProject.create('选择器测试');
    storage.projects[project.id] = project;
    final store = AssetStore();
    addTearDown(store.close);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StoryEditorPage(
            storage: storage,
            store: store,
            incoming: project,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 打开选择器，验证显示创作者中文说明而非原始 tag
    await tester.tap(find.byTooltip('添加演出指令'));
    await tester.pumpAndSettle();
    expect(find.text('在对话框显示角色名与台词文本'), findsOneWidget);
    expect(find.byKey(const ValueKey('command-chooser-recent')), findsNothing);

    // 按拼音首字母过滤“bj”（背景）并按回车插入
    final searchField = find.descendant(
      of: find.byKey(const ValueKey('command-chooser-search')),
      matching: find.byType(TextField),
    );
    await tester.enterText(searchField, 'bj');
    await tester.pumpAndSettle();
    expect(find.text('背景'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      storage.projects.values.single.scenes[0].beats[0].commands.map(
        (c) => c.tag,
      ),
      ['background'],
    );

    // 再次打开选择器，无搜索词时置顶「最近使用」分区，并支持 ↓ + 回车选择第二项
    await tester.tap(find.byTooltip('添加演出指令'));
    await tester.pumpAndSettle();
    final recentBar = find.byKey(const ValueKey('command-chooser-recent'));
    expect(recentBar, findsOneWidget);
    expect(
      find.descendant(of: recentBar, matching: find.byType(AkChip)),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      storage.projects.values.single.scenes[0].beats[0].commands,
      hasLength(2),
    );
    expect(
      storage.projects.values.single.scenes[0].beats[0].commands[1].tag,
      'dialog',
    );
  });

  testWidgets('全屏试播正常退出与退出并定位都不提示失败，定位回当前指令', (tester) async {
    final project = phase2SampleProject();
    await pumpStoryEditor(tester, project);

    await tester.tap(find.text('全屏试播'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byTooltip('退出试播'), findsOneWidget);
    await tester.tap(find.byTooltip('退出试播'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('退出试播'), findsNothing);
    expect(find.textContaining('试播失败'), findsNothing);

    // 暂停自动播放后推进三步，「退出并定位到当前指令」应把编辑器选中项落到该指令。
    await tester.tap(find.text('全屏试播'));
    await tester.pump(const Duration(seconds: 1));
    final pause = find.byTooltip('暂停');
    if (pause.evaluate().isNotEmpty) {
      await tester.tap(pause);
      await tester.pump(const Duration(milliseconds: 100));
    }
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byTooltip('下一步'));
      await tester.pump(const Duration(milliseconds: 300));
    }
    final cursor = tester
        .widget<StoryStage>(find.byType(StoryStage).last)
        .engine
        .cursor;
    final place = locateCommand(project.compile(), cursor - 1);
    await tester.tap(find.byTooltip('退出并定位到当前指令'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('退出试播'), findsNothing);
    expect(find.textContaining('试播失败'), findsNothing);
    expect(place, isNotNull);
    expect(
      tester
          .widget<EditorInspector>(find.byType(EditorInspector).first)
          .activeIndex,
      place!.commandIndex,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('试播警告弹窗点「前往」关闭试播并跨幕精准定位到问题指令', (tester) async {
    // 构造双幕作品，把唯一校验警告放在第二幕第 1 分镜第 1 条（局部索引 0），
    // 验证不会误把局部索引 0 当作全局游标 0 跳回第一幕。
    final project = EditorProject.create('跨幕试播警告').copyWith(
      scenes: const [
        EditorScene('第一幕', [
          StoryBeat('分镜一', [
            EditCommand('dialogue', {'name': '阿米娅', 'text': '第一幕开场。'}),
          ]),
        ]),
        EditorScene('第二幕', [
          StoryBeat('分镜一', [
            EditCommand('playmusic', {'key': ''}),
            EditCommand('dialogue', {'name': '凯尔希', 'text': '第二幕对白。'}),
          ]),
        ]),
      ],
    );
    final storage = await pumpStoryEditor(tester, project);

    await tester.tap(find.text('全屏试播'));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(
      find.descendant(
        of: find.byType(AkDialog),
        matching: find.byIcon(Icons.warning_amber),
      ),
    );
    // 试播舞台的自动播放计时器让 pumpAndSettle 永不收敛，改用有界 pump。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('前往'), findsOneWidget);
    await tester.tap(find.text('前往'));
    // 试播舞台的计时器仍在收尾，用有界 pump 代替 pumpAndSettle。
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('前往'), findsNothing);
    expect(find.byTooltip('退出试播'), findsNothing);
    expect(find.textContaining('试播失败'), findsNothing);
    expect(storage.positions[project.id]?.scene, 1);
    expect(storage.positions[project.id]?.beat, 0);
    expect(
      tester
          .widget<EditorInspector>(find.byType(EditorInspector).first)
          .activeIndex,
      0,
    );
    expect(tester.takeException(), isNull);
  });
}

import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/character/character_archive_paths.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/panels/editor_inspector.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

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

Widget _wrapInspector(Widget child) {
  return MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: SizedBox(width: 360, child: child),
      ),
    ),
  );
}

MediaCatalog _sampleCharacterCatalog() => MediaCatalog(
  variables: const {},
  backgroundPpu: const {},
  characters: {
    'char_002_amiya': {
      'size': {'x': 1024, 'y': 1024},
      'pos': {'x': 0, 'y': 0},
      'array': [
        {
          'index': 0,
          'body': 0,
          'name': '1',
          'alias': 'normal',
          'image': 'avg/characters/char_002_amiya_1.png',
        },
        {
          'index': 1,
          'body': 0,
          'name': '2',
          'alias': 'smile',
          'image': 'avg/characters/char_002_amiya_2.png',
        },
        {
          'index': 2,
          'body': 0,
          'name': '3',
          'alias': 'angry',
          'image': 'avg/characters/char_002_amiya_3.png',
        },
      ],
    },
  },
);

void main() {
  group('检查器高频控件与分组', () {
    testWidgets('遮罩色板预设、音量 dB 滑杆、字幕居中/重置与高级折叠生效', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());

      // 选中播放音乐，检查音量滑杆 + dB + 静音按钮
      await tester.tap(find.text('播放音乐：local_bgm'));
      await tester.pumpAndSettle();
      expect(find.textContaining('dB'), findsOneWidget);
      await tester.tap(find.byTooltip('静音'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        storage.projects.values.single.scenes[0].beats[0].commands[3].value(
          'volume',
        ),
        '0',
      );

      // 选中遮罩，检查预设色板（白场）
      await tester.drag(
        find.byType(ReorderableListView),
        const Offset(0, -240),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('blocker'));
      await tester.pumpAndSettle();
      expect(find.text('黑场'), findsOneWidget);
      expect(find.text('白场'), findsOneWidget);
      await tester.tap(find.text('白场'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      final blocker =
          storage.projects.values.single.scenes[0].beats[0].commands[4];
      expect(blocker.value('r'), '1');
      expect(blocker.value('g'), '1');
      expect(blocker.value('b'), '1');

      // 滚回顶部并选中字幕，验证坐标居中按钮和枚举分段按钮
      await tester.drag(find.byType(ReorderableListView), const Offset(0, 240));
      await tester.pumpAndSettle();
      await tester.tap(find.text('文字：序幕文字'));
      await tester.pumpAndSettle();
      final centerChip = find.widgetWithText(AkChip, '居中');
      expect(centerChip, findsOneWidget);
      expect(find.byType(AkSegmentedControl<String>), findsOneWidget);
      await tester.tap(centerChip);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        storage.projects.values.single.scenes[0].beats[0].commands[0].value(
          'x',
        ),
        '320',
      );
      expect(
        storage.projects.values.single.scenes[0].beats[0].commands[0].value(
          'y',
        ),
        '300',
      );
    });

    testWidgets('指令选择器可新增镜头与混音指令，检查器预设与负时长保护生效', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());

      // 打开指令选择器，验证「镜头」分组与新建镜头滤镜
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('镜头'),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('镜头'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('镜头滤镜'),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('镜头滤镜'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));

      var commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.tag, 'cameraeffect');
      expect(commands.last.value('keep'), 'true');

      // 点击「轻度褪色」预设
      await tester.tap(find.widgetWithText(AkChip, '轻度褪色'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.value('amount'), '0.5');

      // 再新增镜头震动并切换到「持续震动」（duration=-1）
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('镜头震动'),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('镜头震动'));
      await tester.pumpAndSettle();
      expect(find.textContaining('有限时长震动不在静止预览停留'), findsOneWidget);
      // 初始 duration=0.5，有 0-5s 时长滑杆
      expect(find.byType(AkSlider), findsOneWidget);
      await tester.tap(find.widgetWithText(AkChip, '持续震动'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.tag, 'camerashake');
      expect(commands.last.value('duration'), '-1');
      // 负时长时不渲染 0-5s 滑杆
      expect(find.byType(AkSlider), findsNothing);

      // 新增背景运镜并应用「缓慢推进」预设
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('背景运镜'),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('背景运镜'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AkChip, '缓慢推进'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.tag, 'backgroundtween');
      expect(commands.last.value('xscaleto'), '1.15');
      expect(commands.last.value('duration'), '2');
      // 预设清空的起点缩放键必须被省略，避免序列化输出 xscalefrom=""。
      expect(commands.last.args.containsKey('xscalefrom'), isFalse);
      expect(commands.last.args.containsKey('yscalefrom'), isFalse);
      expect(commands.last.source, isNot(contains('=""')));
    });

    testWidgets('分支行编辑器、条件/标签快捷芯片、切入与滑动遮罩/立绘预设生效', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());

      // 1. 新增「分支选项」并通过行编辑器增删与切换禁用
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('分支选项'),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('分支选项'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));

      var commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.tag, 'decision');
      expect(commands.last.value('options'), '选项一;选项二');
      expect(commands.last.value('values'), '1;2');

      // 点击「添加选项」追加第 3 项，再将第 2 项设为禁用
      await tester.tap(find.byKey(const ValueKey('decision-add-option')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.value('values'), '1;2;3');
      expect(commands.last.value('options'), '选项一;选项二;选项 3');

      await tester.tap(find.byTooltip('设为禁用（&前缀）').at(1));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.value('options'), '选项一;&选项二;选项 3');

      // 2. 新增「分支条件」，点击前置选项芯片切换 references，再点「全部汇合」清空
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('分支条件'),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('分支条件'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AkChip, '1 · 选项一'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.tag, 'predicate');
      expect(commands.last.value('references'), '1');

      await tester.tap(find.widgetWithText(AkChip, '全部汇合（放行）'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.value('references'), '');
      expect(commands.last.args.containsKey('references'), isFalse);
      expect(commands.last.source, '[predicate()]');

      // 3. 新增「跳转标签」命名后，新增「跳转至标签」并通过快捷芯片一键选择
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('command-chooser-search')),
        '跳转标签',
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AkListItem),
          matching: find.text('跳转标签'),
        ).first,
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, '标签名称'),
        'route_end',
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));

      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('command-chooser-search')),
        '跳转至标签',
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AkListItem),
          matching: find.text('跳转至标签'),
        ).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AkChip, 'route_end'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.tag, 'warp');
      expect(commands.last.value('name'), 'route_end');

      // 4. 新增「立绘切入」并点击「水平展开」预设
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('command-chooser-search')),
        '立绘切入',
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AkListItem),
          matching: find.text('立绘切入'),
        ).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AkChip, '水平展开'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.tag, 'charactercutin');
      expect(commands.last.value('widgetid'), '1');
      expect(commands.last.value('fadestyle'), 'horiz_expand_center');
      expect(commands.last.value('width'), '220');

      // 5. 新增「立绘」并点击「拉近 1.2×」预设
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('command-chooser-search')),
        'charslot',
      );
      await tester.pumpAndSettle();
      final charslotInDialog = find.descendant(
        of: find.byType(AkListItem),
        matching: find.text('立绘'),
      );
      await tester.tap(charslotInDialog.first);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AkChip, '拉近 1.2×'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.tag, 'charslot');
      expect(commands.last.value('action'), 'zoom');
      expect(commands.last.value('scale'), '1.2');
      expect(commands.last.value('poszoom'), '0.5,0.5');

      // 点击「清除动作」后空值可选键应全部移除，不残留 scale=""。
      await tester.tap(find.widgetWithText(AkChip, '清除动作'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.args.containsKey('action'), isFalse);
      expect(commands.last.args.containsKey('scale'), isFalse);
      expect(commands.last.args.containsKey('poszoom'), isFalse);
      expect(commands.last.source, isNot(contains('=""')));

      // 6. 新增「遮罩」并点击「左滑黑幕」预设
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('command-chooser-search')),
        'blocker',
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.descendant(
            of: find.byType(AkDialog),
            matching: find.byType(AkListItem),
          ),
          matching: find.text('遮罩'),
        ).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AkChip, '左滑黑幕'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.tag, 'blocker');
      expect(commands.last.value('style'), 'slider');
      expect(commands.last.value('inverse'), 'false');
      expect(commands.last.value('afrom'), '0');
      expect(commands.last.value('a'), '1');

      // 7. 新增「方向幕布」并点「清除全部」，direction 键应省略且检查器回显为「清除全部」。
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('command-chooser-search')),
        '方向幕布',
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.descendant(
            of: find.byType(AkDialog),
            matching: find.byType(AkListItem),
          ),
          matching: find.text('方向幕布'),
        ).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AkChip, '清除全部'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      commands = storage.projects.values.single.scenes[0].beats[0].commands;
      expect(commands.last.tag, 'curtain');
      expect(commands.last.args.containsKey('direction'), isFalse);
      expect(commands.last.source, isNot(contains('=""')));
      expect(find.text('清除全部'), findsWidgets);
    });
  });

  group('S-01 多选失焦提交与控件复用', () {
    testWidgets('多选混合文本失焦自动提交且显示反馈，回车后失焦不重复提交', (tester) async {
      final commands = [
        EditCommand('dialogue', {'name': '阿米娅', 'text': '第一句'}),
        EditCommand('dialogue', {'name': '凯尔希', 'text': '第二句'}),
      ];
      final commits = <(Set<int>, Map<String, String>)>[];

      await tester.pumpWidget(
        _wrapInspector(
          EditorInspector(
            project: phase2SampleProject(),
            commands: commands,
            selectedIndices: const {0, 1},
            activeIndex: 0,
            formVersion: 1,
            onUpdateCommand: (_, {typing}) {},
            onUpdateMany: (indices, values) => commits.add((indices, values)),
            onReplaceSource: (_) {},
            onPickMedia: (_) async {},
            onResetCommand: () {},
            onFocusTypingEnd: (_) {},
            onContinueDialogue: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 混合态提示与多行台词框（不降级为单行文本）。
      expect(find.text('多个值（输入并失焦或回车统一写入）'), findsNWidgets(2));
      final textFields = find.byType(TextFormField);
      final dialogueWidget = tester.widget<TextField>(
        find.descendant(of: textFields.at(1), matching: find.byType(TextField)),
      );
      expect(dialogueWidget.minLines, 3);

      // 修改说话人后失焦（点到另一输入）自动触发 onUpdateMany。
      await tester.enterText(textFields.at(0), '博士');
      await tester.tap(textFields.at(1));
      await tester.pumpAndSettle();
      expect(commits.length, 1);
      expect(commits.single.$1, {0, 1});
      expect(commits.single.$2, {'name': '博士'});
      expect(find.text('已统一更新 2 条指令'), findsOneWidget);

      // 回车提交后再失焦，不应重复提交相同值。
      await tester.enterText(textFields.at(1), '统一台词');
      await tester.testTextInput.receiveAction(TextInputAction.newline);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      expect(commits.length, 2);
      expect(commits.last.$2, {'text': '统一台词'});

      // 推进 feedback 定时器避免测试结束时存在挂起 Timer。
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('多选音频与时长字段复用滑杆控件', (tester) async {
      final commands = [
        EditCommand('playmusic', {'key': 'a', 'volume': '0.5', 'crossfade': '1'}),
        EditCommand('playmusic', {'key': 'b', 'volume': '0.8', 'crossfade': '2'}),
      ];

      await tester.pumpWidget(
        _wrapInspector(
          EditorInspector(
            project: phase2SampleProject(),
            commands: commands,
            selectedIndices: const {0, 1},
            activeIndex: 0,
            formVersion: 1,
            onUpdateCommand: (_, {typing}) {},
            onUpdateMany: (_, _) {},
            onReplaceSource: (_) {},
            onPickMedia: (_) async {},
            onResetCommand: () {},
            onFocusTypingEnd: (_) {},
            onContinueDialogue: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      // volume 和 crossfade 均渲染 AkSlider。
      expect(find.byType(AkSlider), findsNWidgets(2));
    });
  });

  group('S-02 Raw 指令校验反馈与中文标题', () {
    testWidgets('中文标题、示例复制与语法错误/空内容/多条/修正反馈生效', (tester) async {
      final replacements = <EditCommand>[];
      final rawCmd = const EditCommand(
        'showitem',
        {},
        '[showitem(image="a")]',
      );

      await tester.pumpWidget(
        _wrapInspector(
          EditorInspector(
            project: phase2SampleProject(),
            commands: [rawCmd],
            selectedIndices: const {0},
            activeIndex: 0,
            formVersion: 1,
            onUpdateCommand: (_, {typing}) {},
            onUpdateMany: (_, _) {},
            onReplaceSource: replacements.add,
            onPickMedia: (_) async {},
            onResetCommand: () {},
            onFocusTypingEnd: (_) {},
            onContinueDialogue: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 中文标题来自 rawTagNames，且存在「复制示例参数」按钮。
      expect(find.text('展示道具'), findsOneWidget);
      expect(find.text('复制示例参数'), findsOneWidget);

      final field = find.byType(TextFormField);

      // 1. 语法错误
      await tester.enterText(field, '[showitem(image="a"');
      await tester.pumpAndSettle();
      expect(find.textContaining('格式未生效：'), findsOneWidget);
      expect(replacements, isEmpty);

      // 2. 空内容
      await tester.enterText(field, '   ');
      await tester.pumpAndSettle();
      expect(find.text('内容为空，未覆盖原指令'), findsOneWidget);
      expect(replacements, isEmpty);

      // 3. 多条指令
      await tester.enterText(field, '[showitem(image="a")]\n[hideitem]');
      await tester.pumpAndSettle();
      expect(find.text('检测到 2 条指令，此处仅允许单条指令，未覆盖原指令'), findsOneWidget);
      expect(replacements, isEmpty);

      // 4. 恢复合法单条指令
      await tester.enterText(field, '[showitem(image="b")]');
      await tester.pumpAndSettle();
      expect(find.text('语法有效，已同步'), findsOneWidget);
      expect(replacements.length, 1);
      expect(replacements.single.tag, 'showitem');
    });

    testWidgets('未知原始标签回退展示带标签名标题，混选原始指令给出精确提示', (tester) async {
      final commands = [
        EditCommand('dialogue', {'name': '阿米娅', 'text': '你好'}),
        const EditCommand('dialogue', {}, '[name="凯尔希"]原始'),
      ];

      await tester.pumpWidget(
        _wrapInspector(
          EditorInspector(
            project: phase2SampleProject(),
            commands: commands,
            selectedIndices: const {0, 1},
            activeIndex: 0,
            formVersion: 1,
            onUpdateCommand: (_, {typing}) {},
            onUpdateMany: (_, _) {},
            onReplaceSource: (_) {},
            onPickMedia: (_) async {},
            onResetCommand: () {},
            onFocusTypingEnd: (_) {},
            onContinueDialogue: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('已选 2 条指令中包含 1 条原始指令，仅结构化指令支持批量编辑。'),
        findsOneWidget,
      );

      await tester.pumpWidget(
        _wrapInspector(
          EditorInspector(
            project: phase2SampleProject(),
            commands: const [
              EditCommand('customfx', {}, '[customfx(x=1)]'),
            ],
            selectedIndices: const {0},
            activeIndex: 0,
            formVersion: 2,
            onUpdateCommand: (_, {typing}) {},
            onUpdateMany: (_, _) {},
            onReplaceSource: (_) {},
            onPickMedia: (_) async {},
            onResetCommand: () {},
            onFocusTypingEnd: (_) {},
            onContinueDialogue: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('高级指令（customfx）'), findsOneWidget);
    });
  });

  group('S-06 检查器立绘表情内存步进', () {
    test('resolveCharacterVariants 解析去重差分顺序与当前索引', () {
      final catalog = _sampleCharacterCatalog();
      final info = resolveCharacterVariants(catalog, 'char_002_amiya#2');
      expect(info, isNotNull);
      expect(info!.variants.length, 3);
      expect(info.index, 1);

      expect(resolveCharacterVariants(catalog, 'char_empty'), isNull);
      expect(resolveCharacterVariants(catalog, 'local_123'), isNull);
      expect(resolveCharacterVariants(catalog, 'unknown_char'), isNull);
    });

    testWidgets('立绘卡片支持上一/下一表情边界循环切换', (tester) async {
      final catalog = _sampleCharacterCatalog();
      var current = EditCommand('charslot', {
        'slot': 'm',
        'name': 'char_002_amiya',
      });
      final updates = <Map<String, String>>[];

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) => _wrapInspector(
            EditorInspector(
              project: phase2SampleProject(),
              commands: [current],
              selectedIndices: const {0},
              activeIndex: 0,
              formVersion: 1,
              mediaCatalog: Future.value(catalog),
              onUpdateCommand: (values, {typing}) {
                updates.add(values);
                setState(() => current = current.withArgs(values));
              },
              onUpdateMany: (_, _) {},
              onReplaceSource: (_) {},
              onPickMedia: (_) async {},
              onResetCommand: () {},
              onFocusTypingEnd: (_) {},
              onContinueDialogue: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('1 / 3'), findsOneWidget);

      // 边界向后循环：1 -> 3
      await tester.tap(find.byTooltip('上一表情'));
      await tester.pumpAndSettle();
      expect(find.text('3 / 3'), findsOneWidget);
      expect(updates.last['name'], contains('#3'));

      // 边界向前循环：3 -> 1
      await tester.tap(find.byTooltip('下一表情'));
      await tester.pumpAndSettle();
      expect(find.text('1 / 3'), findsOneWidget);

      // 普通向前步进：1 -> 2
      await tester.tap(find.byTooltip('下一表情'));
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);
      expect(updates.last['name'], contains('#2'));
    });
  });

  group('S-10 校验联动、字段显隐与对白辅助', () {
    test('collectFrequentSpeakers 按出现频次降序返回前 N 名说话人', () {
      final project = phase2SampleProject();
      final speakers = collectFrequentSpeakers(project, limit: 2);
      // 阿米娅 2 次，其余各 1 次（按名称字典序）。
      expect(speakers.first, '阿米娅');
      expect(speakers.length, 2);
    });

    testWidgets('检查器行内展示校验错误、charslot 透明度渐变开关及条件显隐生效', (tester) async {
      var charCmd = EditCommand('charslot', {
        'slot': 'm',
        'name': 'char_002_amiya',
        'afrom': '0.2',
      });
      final updates = <Map<String, String>>[];

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) => _wrapInspector(
            EditorInspector(
              project: phase2SampleProject(),
              commands: [charCmd],
              selectedIndices: const {0},
              activeIndex: 0,
              formVersion: 1,
              issues: const [
                EditorIssue('第 1 幕：立绘透明度过渡需同时填写起始与目标不透明度'),
                EditorIssue('第 1 幕：顶部黑化需将终点设为大于 0 才会生效'),
              ],
              onUpdateCommand: (values, {typing}) {
                updates.add(values);
                setState(() => charCmd = charCmd.withArgs(values));
              },
              onUpdateMany: (_, _) {},
              onReplaceSource: (_) {},
              onPickMedia: (_) async {},
              onResetCommand: () {},
              onFocusTypingEnd: (_) {},
              onContinueDialogue: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // bstart/bend 已提升至非折叠内容组，校验错误直接可见。
      expect(find.text('顶部黑化需将终点设为大于 0 才会生效'), findsOneWidget);
      expect(find.text('立绘透明度过渡需同时填写起始与目标不透明度'), findsOneWidget);
      expect(find.text('透明度渐变'), findsOneWidget);
      expect(find.text('起始不透明度'), findsOneWidget);
      expect(find.text('目标不透明度'), findsOneWidget);

      // 关闭「透明度渐变」同时清空 afrom 与 ato。
      await tester.ensureVisible(find.text('透明度渐变'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('透明度渐变'));
      await tester.pumpAndSettle();
      expect(updates.last, {'afrom': '', 'ato': ''});
      expect(find.text('起始不透明度'), findsNothing);

      // blocker 条件显隐：default 隐藏 inverse/afrom，slider 显示。
      var blocker = EditCommand('blocker', {'style': 'default'});
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) => _wrapInspector(
            EditorInspector(
              project: phase2SampleProject(),
              commands: [blocker],
              selectedIndices: const {0},
              activeIndex: 0,
              formVersion: 2,
              onUpdateCommand: (values, {typing}) =>
                  setState(() => blocker = blocker.withArgs(values)),
              onUpdateMany: (_, _) {},
              onReplaceSource: (_) {},
              onPickMedia: (_) async {},
              onResetCommand: () {},
              onFocusTypingEnd: (_) {},
              onContinueDialogue: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('滑动反向（仅滑动幕布）'), findsNothing);
      expect(find.text('起始不透明度（可选，0–1）'), findsNothing);

      await tester.tap(find.widgetWithText(AkChip, '左滑黑幕'));
      await tester.pumpAndSettle();
      expect(find.text('滑动反向（仅滑动幕布）'), findsOneWidget);
      expect(find.text('起始不透明度（可选，0–1）'), findsOneWidget);

      // focusout 条件显隐：仅 cgitem 显示 id。
      var focusout = EditCommand('focusout', {'type': 'bg'});
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) => _wrapInspector(
            EditorInspector(
              project: phase2SampleProject(),
              commands: [focusout],
              selectedIndices: const {0},
              activeIndex: 0,
              formVersion: 3,
              onUpdateCommand: (values, {typing}) =>
                  setState(() => focusout = focusout.withArgs(values)),
              onUpdateMany: (_, _) {},
              onReplaceSource: (_) {},
              onPickMedia: (_) async {},
              onResetCommand: () {},
              onFocusTypingEnd: (_) {},
              onContinueDialogue: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('CG 道具 ID（仅 CG 道具）'), findsNothing);
      await tester.pumpWidget(
        _wrapInspector(
          EditorInspector(
            project: phase2SampleProject(),
            commands: [EditCommand('focusout', {'type': 'cgitem'})],
            selectedIndices: const {0},
            activeIndex: 0,
            formVersion: 4,
            onUpdateCommand: (_, {typing}) {},
            onUpdateMany: (_, _) {},
            onReplaceSource: (_) {},
            onPickMedia: (_) async {},
            onResetCommand: () {},
            onFocusTypingEnd: (_) {},
            onContinueDialogue: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('CG 道具 ID（仅 CG 道具）'), findsOneWidget);
    });

    testWidgets('对白常用说话人快捷芯片、插入 {@nickname} 与重置参数撤销提示生效', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());
      await tester.tap(find.text('对白：博士，天快亮了。'));
      await tester.pumpAndSettle();

      // 常用说话人芯片可见，点击一键填入凯尔希。
      expect(find.text('本作品常用说话人'), findsOneWidget);
      await tester.tap(find.widgetWithText(AkChip, '凯尔希'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        storage.projects.values.single.scenes[0].beats[0].commands[1].value(
          'name',
        ),
        '凯尔希',
      );

      // 插入博士代称 {@nickname}。
      await tester.tap(find.byKey(const ValueKey('insert-nickname')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        storage.projects.values.single.scenes[0].beats[0].commands[1].value(
          'text',
        ),
        contains('{@nickname}'),
      );

      // 重置整条指令参数弹出带「撤销」的 Toast（不使用 pumpAndSettle 避免等待 3s 自动关闭），点击撤销恢复原对白。
      await tester.tap(find.byTooltip('重置整条指令参数'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('已重置参数'), findsOneWidget);
      expect(
        storage.projects.values.single.scenes[0].beats[0].commands[1].value(
          'name',
        ),
        isNot(''),
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        storage.projects.values.single.scenes[0].beats[0].commands[1].value(
          'name',
        ),
        '',
      );
      await tester.tap(find.widgetWithText(AkButton, '撤销'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        storage.projects.values.single.scenes[0].beats[0].commands[1].value(
          'name',
        ),
        '凯尔希',
      );
    });

    testWidgets('curtain 3x3 方位按钮与 camerashake 持续震动开关生效', (tester) async {
      final storage = await pumpStoryEditor(tester, phase2SampleProject());
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('command-chooser-search')),
        '方向幕布',
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AkListItem),
          matching: find.text('方向幕布'),
        ).first,
      );
      await tester.pumpAndSettle();

      // 点击 3×3 方位按钮「↓」（方向 4）。
      await tester.tap(find.widgetWithText(AkButton, '↓'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        storage.projects.values.single.scenes[0].beats[0].commands.last.value(
          'direction',
        ),
        '4',
      );

      // 添加镜头震动并切换「持续震动」开关。
      await tester.tap(find.byTooltip('添加演出指令'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('command-chooser-search')),
        '镜头震动',
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AkListItem),
          matching: find.text('镜头震动'),
        ).first,
      );
      await tester.pumpAndSettle();

      expect(find.byType(AkSlider), findsOneWidget);
      final continuousTile = find.widgetWithText(AkListItem, '持续震动');
      await tester.ensureVisible(continuousTile);
      await tester.pumpAndSettle();
      await tester.tap(continuousTile);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        storage.projects.values.single.scenes[0].beats[0].commands.last.value(
          'duration',
        ),
        '-1',
      );
      expect(find.byType(AkSlider), findsNothing);
    });
  });

  testWidgets('检查器媒体字段显示语义名、原键提示并复制原始规范键', (tester) async {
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
    final project = EditorProject.create('检查器语义测试').copyWith(
      scenes: const [
        EditorScene('第一幕', [
          StoryBeat('分镜一', [
            EditCommand('charslot', {'slot': 'm', 'name': 'avg_003_kalts_1#2'}),
          ]),
        ]),
      ],
    );

    await tester.pumpWidget(
      _wrapInspector(
        EditorInspector(
          materialIndex: indexFuture,
          project: project,
          commands: project.scenes.first.beats.first.commands,
          selectedIndices: const {0},
          activeIndex: 0,
          formVersion: 0,
          onUpdateCommand: (_, {typing}) {},
          onUpdateMany: (_, _) {},
          onReplaceSource: (_) {},
          onPickMedia: (_) async {},
          onResetCommand: () {},
          onFocusTypingEnd: (_) {},
          onContinueDialogue: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('凯尔希 · 表情 2'), findsOneWidget);
    expect(find.textContaining('avg_003_kalts_1#2'), findsWidgets);

    final tooltip = tester.widget<Tooltip>(
      find.ancestor(
        of: find.text('凯尔希 · 表情 2'),
        matching: find.byType(Tooltip),
      ),
    );
    expect(tooltip.message, contains('avg_003_kalts_1#2'));

    await tester.tap(find.byTooltip('复制原始键'));
    await tester.pump();
    expect(copiedText, 'avg_003_kalts_1#2');
  });
}

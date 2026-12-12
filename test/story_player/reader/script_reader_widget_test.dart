import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/collections/collections_store.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/data/story_repository.dart';
import 'package:arknights_story_player/story_player/reader/script_avatar_resolver.dart';
import 'package:arknights_story_player/story_player/reader/script_reader_document.dart';
import 'package:arknights_story_player/story_player/reader/script_reader_view.dart';
import 'package:arknights_story_player/story_player/runtime/story_audio.dart';
import 'package:arknights_story_player/story_player/script.dart';
import 'package:arknights_story_player/story_player/ui/story_player.dart';
import 'package:arknights_story_player/story_player/ui/story_stage.dart';

const _sampleScript = '''
[HEADER(key="test_reader", is_skippable=true)] 测试剧本
[name="阿米娅"]你好，{@nickname}。
[Decision(options="询问近况;直接出发", values="1;2")]
[Predicate(references="1")]
[name="阿米娅"]大家都在甲板上休整。
[Predicate(references="2")]
[name="凯尔希"]不要浪费时间，立刻行动。
[Predicate(references="1;2")]
[name="阿米娅"]那么，我们启程吧。
''';

PreparedStory _makeStory(AssetStore assets, [String source = _sampleScript]) =>
    PreparedStory(
      StoryDocument(title: '测试剧本', script: StoryScript.parse(source)),
      MediaCatalog(variables: const {}, characters: const {}, backgroundPpu: const {}),
      assets,
      const [],
    );

void main() {
  testWidgets('单击高亮弹出紧凑操作条、双击直跳、分支展开与幕内搜索联动', (
    tester,
  ) async {
    final assets = AssetStore();
    addTearDown(assets.close);
    final collections = CollectionsStore(assets);
    final story = _makeStory(assets);
    ScriptJumpTarget? jumped;
    var settings = const PlaybackSettings();

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: StatefulBuilder(
          builder: (context, setState) => ScriptReaderView(
            story: story,
            settings: settings,
            onSettingsChanged: (next) => setState(() => settings = next),
            onClose: () {},
            onJumpToTheater: (target) async => jumped = target,
            avatarResolver: ScriptAvatarResolver.empty,
            collections: collections,
            chapterName: '序章',
            storyTitle: '测试剧本',
            storyPath: 'obt/main/test_reader',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 默认展开第一分支，第二分支处于折叠状态。
    expect(find.text('大家都在甲板上休整。'), findsOneWidget);
    expect(find.text('不要浪费时间，立刻行动。'), findsNothing);

    // 1. 单击首句高亮并展开紧凑操作条（从此播放 / 摘录 / 复制）。
    // 因同时监听双击，需推进超过双击超时窗口使单击落定。
    await tester.tap(find.byKey(const ValueKey('reader-line-1')));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('reader-line-actions-1')), findsOneWidget);
    expect(find.text('从此播放'), findsOneWidget);
    expect(find.text('摘录'), findsOneWidget);
    expect(find.text('复制'), findsOneWidget);

    // 2. 点击「从此播放」触发跳转回调。
    await tester.tap(find.byKey(const ValueKey('reader-play-from-1')));
    await tester.pumpAndSettle();
    expect(jumped?.commandIndex, 1);

    // 3. 幕内搜索位于折叠分支 2 中的关键词，应自动展开该分支并高亮显示。
    await tester.tap(find.byKey(const Key('reader-search-btn')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('reader-search-input')),
      '立刻行动',
    );
    await tester.pumpAndSettle();
    expect(find.text('1 / 1'), findsOneWidget);
    expect(find.text('不要浪费时间，立刻行动。'), findsOneWidget);

    // 4. 双击分支 2 的句子直接切回剧场并附带 choiceOverrides。
    jumped = null;
    final branch2Finder = find.byKey(const ValueKey('reader-line-6'));
    await tester.ensureVisible(branch2Finder);
    await tester.pumpAndSettle();
    await tester.tap(branch2Finder);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(branch2Finder);
    await tester.pumpAndSettle();
    expect(jumped?.commandIndex, 6);
    expect(jumped?.choiceOverrides, {2: '2'});

    // 5. 调节字号面板联动持久化回调。
    await tester.tap(find.byKey(const Key('reader-settings-btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('reader-font-increase')));
    await tester.pumpAndSettle();
    expect(settings.readerFontSize, PlaybackSettings.defaultReaderFontSize + 1);
  });

  testWidgets('分支展开模式支持 collapsed 与 all 初始渲染及设置即时切换', (
    tester,
  ) async {
    final assets = AssetStore();
    addTearDown(assets.close);
    final story = _makeStory(assets);
    var settings = const PlaybackSettings(
      readerBranchExpandMode: ReaderBranchExpandMode.collapsed,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: StatefulBuilder(
          builder: (context, setState) => ScriptReaderView(
            story: story,
            settings: settings,
            onSettingsChanged: (next) => setState(() => settings = next),
            onClose: () {},
            onJumpToTheater: (_) async {},
            avatarResolver: ScriptAvatarResolver.empty,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // collapsed 模式下两个分支均折叠。
    expect(find.text('大家都在甲板上休整。'), findsNothing);
    expect(find.text('不要浪费时间，立刻行动。'), findsNothing);

    // 打开阅读排版设置切换到「全部展开」，两个分支内容立即全部可见。
    await tester.tap(find.byKey(const Key('reader-settings-btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部展开'));
    await tester.pumpAndSettle();
    expect(settings.readerBranchExpandMode, ReaderBranchExpandMode.all);

    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('大家都在甲板上休整。'), findsOneWidget);
    expect(find.text('不要浪费时间，立刻行动。'), findsOneWidget);
  });

  testWidgets('剧场播放器内一键切入剧本模式并点击分支台词无缝切回剧场', (
    tester,
  ) async {
    final assets = AssetStore();
    addTearDown(assets.close);
    final story = _makeStory(assets);

    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: StoryPlayer(story: story, audio: SilentStoryAudio()),
        ),
      );
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (find.text('开始播放').evaluate().isEmpty &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });

    await tester.tap(find.text('开始播放'));
    await tester.pump();
    final stage = tester.widget<StoryStage>(find.byType(StoryStage));
    expect(stage.engine.state.text, '你好，博士。');

    // 点击顶栏「剧本模式」切入纵向阅读视图，剧场引擎进入暂停态且舞台挂起为 Offstage。
    await tester.tap(find.byKey(const Key('player-script-mode-btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('player-script-reader-view')), findsOneWidget);
    expect(stage.engine.paused, isTrue);
    final stageOffstage = tester.widget<Offstage>(
      find
          .ancestor(
            of: find.byType(StoryStage, skipOffstage: false),
            matching: find.byType(Offstage),
          )
          .first,
    );
    expect(stageOffstage.offstage, isTrue);

    // 展开分支 2，单击台词并点击「从此播放」，应无缝切回剧场并精准停在该分支台词。
    await tester.tap(find.byKey(const ValueKey('reader-branch-2-1')));
    await tester.pumpAndSettle();
    final branchLine = find.byKey(const ValueKey('reader-line-6'));
    await tester.ensureVisible(branchLine);
    await tester.pumpAndSettle();
    await tester.tap(branchLine);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reader-play-from-6')));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('player-script-reader-view')), findsNothing);
    expect(stage.engine.paused, isFalse);
    expect(stage.engine.state.speaker, '凯尔希');
    expect(stage.engine.state.text, '不要浪费时间，立刻行动。');
  });
}

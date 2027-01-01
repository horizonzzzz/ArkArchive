import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:arknights_story_player/app/app.dart';
import 'package:arknights_story_player/app/story_index/story_index_format.dart';
import 'package:arknights_story_player/app/update/app_update.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:arknights_story_player/app/story_index/story_search_engine.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/app/home/story_launcher.dart';
import 'package:arknights_story_player/story_editor/platform/editor_platform.dart';
import 'package:arknights_story_player/story_player/story_player.dart';
import 'package:arknights_story_player/story_player/ui/story_stage.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/data/cache_control.dart';

import '../helpers/editor_storage_fake.dart';
import '../helpers/memory_cache.dart';

import '../helpers/story_index_fixtures.dart';
import '../helpers/update_fixtures.dart';
const _main = StoryEntry(
  '14-1 余火 行动前',
  'main/14-1',
  code: '14-1',
  name: '余火',
  tag: '行动前',
);
const _after = StoryEntry(
  '14-1 余火 行动后',
  'main/14-1-end',
  code: '14-1',
  name: '余火',
  tag: '行动后',
);
const _side = StoryEntry(
  'CW-1 孤星 幕间',
  'side/cw',
  code: 'CW-1',
  name: '孤星',
  tag: '幕间',
);
const _groups = [
  StoryGroup('慈悲灯塔', [_main, _after], entryType: 'MAINLINE'),
  StoryGroup('孤星', [_side], entryType: 'ACTIVITY'),
  StoryGroup('乌萨斯的孩子们', [
    StoryEntry('排练开始', 'mini/1'),
  ], entryType: 'MINI_ACTIVITY'),
  StoryGroup('一些选择', [StoryEntry('干员密录', 'memory/1')]),
];

class _TestEditorStorage extends EditorStorageFake {
  @override
  Future<String?> directoryPath() async => null;
}

class _Store extends AssetStore {
  _Store() : super(cache: MemoryCache());
  @override
  Future<List<ConnectivityResult>> cacheConnections() async => [
    ConnectivityResult.wifi,
  ];
  @override
  Stream<List<ConnectivityResult>> get cacheConnectionChanges =>
      const Stream.empty();
}

class _Repository extends StoryRepository {
  _Repository({this.groups = _groups}) : super(_Store());
  final List<StoryGroup> groups;
  int indexCalls = 0;
  int entryCalls = 0;
  int prepareCalls = 0;
  bool failIndex = false;
  bool cacheIndex = false;
  bool failCache = false;
  Object? cacheError;

  /// 允许 prepare 返回可播放的 PreparedStory，用于需要进入播放器的用例。
  bool allowPrepare = false;
  int prepareTotal = 0;
  bool holdCacheEntry = false;
  Completer<StoryDocument>? pending;
  Completer<List<String>>? pendingCacheEntry;
  void Function(int, int)? cacheEntryProgress;

  @override
  Future<List<StoryGroup>> loadIndex() async {
    indexCalls++;
    if (failIndex) throw const FormatException('目录暂不可用');
    if (cacheIndex) {
      await store.writeCache(StoryRepository.indexUri, Uint8List(1048576));
    }
    return groups;
  }

  @override
  Future<List<StoryGroup>> refreshIndex() => loadIndex();
  @override
  Future<StoryDocument> loadEntry(StoryEntry entry) {
    entryCalls++;
    return (pending = Completer<StoryDocument>()).future;
  }

  @override
  Future<PreparedStory> prepare(
    StoryDocument document, {
    void Function(int, int)? onProgress,
  }) async {
    prepareCalls++;
    if (!allowPrepare) {
      throw StateError('本测试不应准备或下载资源');
    }
    if (prepareTotal > 0) {
      onProgress?.call(prepareTotal, prepareTotal);
    }
    return PreparedStory(
      document,
      MediaCatalog(variables: {}, characters: {}, backgroundPpu: {}),
      store,
      const [],
    );
  }

  @override
  Future<Set<String>> cachedStories() async => {};

  @override
  Future<List<String>> cacheEntry(
    StoryEntry entry, {
    StoryGroup? group,
    CacheControl? control,
    void Function(int, int)? onProgress,
  }) async {
    entryCalls++;
    if (cacheError != null) throw cacheError!;
    if (holdCacheEntry) {
      cacheEntryProgress = onProgress;
      return (pendingCacheEntry = Completer<List<String>>()).future;
    }
    return failCache ? ['素材缺失'] : [];
  }
}

final _fixtureMeta = StoryIndexMeta(
  version: storyIndexFormatVersion,
  bucketCount: 4,
  storiesPerChunk: 24,
  stories: const [
    IndexedStoryMeta(
      storyId: 0,
      path: 'main/14-1',
      groupType: 'MAINLINE',
      chapter: '慈悲灯塔',
      code: '14-1',
      name: '余火',
      tag: '行动前',
      scriptHash: 'hash-14-1',
      chunkId: 0,
      lineCount: 3,
    ),
  ],
  speakers: const [
    SpeakerEntry(id: 0, rawName: '凯尔希', personId: 'op:char_003_kalts'),
    SpeakerEntry(id: 1, rawName: '特蕾西娅', personId: 'npc:theresia'),
  ],
  personStories: const {
    'op:char_003_kalts': [0],
    'npc:theresia': [0],
  },
);

const _fixtureBlocks = [
  IndexedStoryBlock(
    storyId: 0,
    lines: [
      IndexedLine(
        commandIndex: 0,
        line: 1,
        type: StoryLineType.dialogue,
        speakerId: 1,
        text: '欢迎回到慈悲灯塔。',
      ),
      IndexedLine(
        commandIndex: 1,
        line: 2,
        type: StoryLineType.dialogue,
        speakerId: 0,
        text: '源石与巴别塔的命运早已交织。',
      ),
      IndexedLine(
        commandIndex: 2,
        line: 3,
        type: StoryLineType.narration,
        speakerId: -1,
        text: '行动后的余烬仍在燃烧。',
      ),
    ],
  ),
];

Future<StorySearchEngine> _createStubSearchEngine() async =>
    openTestStorySearchEngine(meta: _fixtureMeta, blocks: _fixtureBlocks);

Future<_Repository> _mount(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double textScale = 1,
  bool reduceMotion = false,
  bool highContrast = false,
  _Repository? repository,
  EditorStorage? editorStorage,
  Future<StorySearchEngine> Function()? storyIndexLoader,
  AppUpdateClient? updateClient,
  String? androidAbi,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final repo = repository ?? _Repository();
  addTearDown(repo.store.close);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: reduceMotion,
          highContrast: highContrast,
        ),
        child: child!,
      ),
      home: StoryLauncher(
        repository: repo,
        editorStorage: editorStorage,
        storyIndexLoader: storyIndexLoader ?? _createStubSearchEngine,
        updateClient: updateClient,
        androidAbi: androidAbi,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return repo;
}

void main() {
  testWidgets('入口从 PRTS 目录选择剧情，不内置关卡输入框', (tester) async {
    await tester.pumpWidget(const MyApp());
    expect(find.byKey(const Key('story-search')), findsOneWidget);
    expect(find.text('正在从 PRTS 读取剧情目录…'), findsOneWidget);
    expect(find.byKey(const Key('story-source')), findsNothing);
    // 测试环境的 HTTP 一律返回 400，等待首次目录请求落定，避免留下未完成的异步。
    await tester.pump(const Duration(seconds: 1));
  });
  testWidgets('启动恢复主题并通过设置切换和保存', (tester) async {
    final repo = _Repository();
    addTearDown(repo.store.close);
    await repo.store.setPlaybackSettings(
      const PlaybackSettings(lightTheme: true),
    );
    var light = false;
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => MaterialApp(
          theme: buildAppTheme(light: light),
          home: StoryLauncher(
            repository: repo,
            onThemeChanged: (value) => setState(() => light = value),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(light, isTrue);
    await tester.tap(find.text('系统设置').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('基础设置'));
    await tester.pumpAndSettle();
    final toggle = find.byKey(const ValueKey('setting-light-theme'));
    expect(
      tester
          .widget<AkSwitch>(
            find.descendant(of: toggle, matching: find.byType(AkSwitch)),
          )
          .value,
      isTrue,
    );
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(light, isFalse);
    await repo.store.loadSettings();
    expect(repo.store.playbackSettings.lightTheme, isFalse);
  });
  testWidgets('主线章节使用文字卡片，缺少封面时保持原样', (tester) async {
    await _mount(
      tester,
      repository: _Repository(
        groups: const [
          StoryGroup('慈悲灯塔', [_main], id: 'main_0', entryType: 'MAINLINE'),
          StoryGroup('黑暗时代·上', [_main], id: 'main_1', entryType: 'MAINLINE'),
        ],
      ),
    );
    expect(find.byType(ShaderMask), findsNothing);
    expect(find.byKey(const ValueKey('chapter-慈悲灯塔')), findsOneWidget);
    expect(find.byKey(const ValueKey('chapter-黑暗时代·上')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('已映射的活动显示封面，未映射分组保持原样', (tester) async {
    await _mount(
      tester,
      repository: _Repository(
        groups: const [
          StoryGroup('星星不愿入睡', [_side], id: 'act56side', entryType: 'ACTIVITY'),
          StoryGroup('密录测试', [_main], id: 'story_deepcl_set_1'),
          StoryGroup('没有封面的档案', [_main]),
        ],
      ),
    );

    await tester.pumpAndSettle();
    expect(find.byType(ShaderMask), findsOneWidget);
    await tester.ensureVisible(
      find.byKey(const ValueKey('chapter-密录测试')).first,
    );
    await tester.pumpAndSettle();
    expect(find.byType(ShaderMask), findsOneWidget);
    expect(find.byKey(const ValueKey('chapter-没有封面的档案')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('chapter-星星不愿入睡')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chapter-header')), findsOneWidget);
  });
  for (final size in [const Size(390, 844), const Size(1280, 800)]) {
    testWidgets('列表行用标识提示继续观看，加载失败与未恢复退出都保留进度：$size', (tester) async {
      final repo = _Repository()..allowPrepare = true;
      final script = StoryScript.parse('上次的正文');
      PlaybackProgress progress(String path) => PlaybackProgress(
        path: path,
        scriptHash: PlaybackProgress.fingerprint(script),
        checkpoint: PlaybackCheckpoint(cursor: 1, trace: [0]),
      );
      final mainProgress = progress(_main.path);
      final afterProgress = progress(_after.path);
      await repo.store.setPlaybackProgress(mainProgress);
      await repo.store.setPlaybackProgress(afterProgress);
      await _mount(tester, size: size, repository: repo);
      await tester.tap(find.byKey(const ValueKey('chapter-慈悲灯塔')));
      await tester.pumpAndSettle();
      // 有进度的行内显示「继续观看」标识，行内不再有占宽度的长按钮。
      expect(find.byKey(ValueKey('continue-${_main.path}')), findsOneWidget);
      expect(find.byKey(ValueKey('continue-${_after.path}')), findsOneWidget);
      expect(find.byKey(ValueKey('continue-${_side.path}')), findsNothing);
      expect(find.widgetWithText(AkButton, '继续观看'), findsNothing);
      expect(tester.takeException(), isNull);
      // 点行从头加载，失败时不丢进度。
      await tester.tap(find.byKey(ValueKey(_main.path)));
      await tester.pump();
      repo.pending!.completeError(StateError('网络暂不可用'));
      await tester.pumpAndSettle();
      final savedMain = repo.store.getPlaybackProgress(_main.path)!;
      final savedAfter = repo.store.getPlaybackProgress(_after.path)!;
      expect(savedMain.updatedAt, isNotNull);
      expect(savedAfter.updatedAt, isNotNull);
      expect(
        savedMain.toJson(),
        mainProgress.withUpdatedAt(savedMain.updatedAt!).toJson(),
      );
      expect(
        savedAfter.toJson(),
        afterProgress.withUpdatedAt(savedAfter.updatedAt!).toJson(),
      );
      // 重试后旧断点作为可选恢复点展示，不提前拦截。
      await tester.tap(find.text('重试'));
      await tester.pump();
      repo.pending!.complete(
        StoryDocument(title: _main.title, script: StoryScript.parse('更新后的正文')),
      );
      await tester.runAsync(() async {
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (find.text('从上次继续').evaluate().isEmpty &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
      expect(find.text('从上次继续'), findsOneWidget);
      expect(find.text('观看断点已失效'), findsNothing);
      // 未点恢复直接退出，进度保持原样。
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      final retainedMain = repo.store.getPlaybackProgress(_main.path)!;
      expect(
        retainedMain.toJson(),
        mainProgress.withUpdatedAt(retainedMain.updatedAt!).toJson(),
      );
      expect(repo.prepareCalls, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('播完返回后显示已看完，重看中优先显示继续观看', (tester) async {
    final repo = _Repository()..allowPrepare = true;
    await _mount(tester, repository: repo);
    await tester.tap(find.byKey(const ValueKey('chapter-慈悲灯塔')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey(_main.path)));
    await tester.pump();
    repo.pending!.complete(
      StoryDocument(title: _main.title, script: StoryScript.parse('正文')),
    );
    await tester.runAsync(() async {
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (find.text('开始播放').evaluate().isEmpty &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.tap(find.text('开始播放'));
    await tester.pump();
    final engine = tester.widget<StoryStage>(find.byType(StoryStage)).engine;
    await engine.advance();
    await engine.advance();
    await tester.pump();
    expect(find.text('重新播放'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(repo.store.completedStories, contains(_main.path));
    expect(repo.store.getPlaybackProgress(_main.path), isNull);
    expect(find.byKey(ValueKey('completed-${_main.path}')), findsOneWidget);
    await repo.store.setPlaybackProgress(
      PlaybackProgress(
        path: _main.path,
        scriptHash: 'a' * 64,
        checkpoint: PlaybackCheckpoint(cursor: 1, trace: [0]),
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await _mount(tester, repository: repo);
    await tester.tap(find.byKey(const ValueKey('chapter-慈悲灯塔')));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('continue-${_main.path}')), findsOneWidget);
    expect(find.byKey(ValueKey('completed-${_main.path}')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏有进度的长标题行不换行撑高行高', (tester) async {
    const entry = StoryEntry('恶徒行于荒野的彼端测试', 'long/entry');
    final repo = _Repository(
      groups: const [
        StoryGroup('长标题章', [entry], entryType: 'MAINLINE'),
      ],
    );
    await repo.store.setPlaybackProgress(
      PlaybackProgress(
        path: entry.path,
        scriptHash: 'a' * 64,
        checkpoint: PlaybackCheckpoint(cursor: 1, trace: [0]),
      ),
    );
    await _mount(tester, size: const Size(360, 800), repository: repo);
    await tester.tap(find.byKey(const ValueKey('chapter-长标题章')));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('continue-${entry.path}')), findsOneWidget);
    final rowHeight = tester
        .renderObject<RenderBox>(find.byKey(const ValueKey('long/entry')))
        .size
        .height;
    // 有进度时行内只剩两个 48px 图标钮，长标题保持单行，行高不再被换行撑大。
    expect(rowHeight, lessThan(90));
    expect(tester.takeException(), isNull);
  });

  for (final size in [const Size(390, 844), const Size(844, 390)]) {
    testWidgets(
      '移动端毛玻璃底栏保留安全区与列表末尾空间：$size',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(bottom: 24);
        tester.view.viewPadding = const FakeViewPadding(bottom: 24);
        addTearDown(tester.view.reset);
        final groups = [
          for (var i = 0; i < 20; i++)
            StoryGroup('测试篇章 $i', [_main], entryType: 'MAINLINE'),
        ];
        await _mount(
          tester,
          size: size,
          repository: _Repository(groups: groups),
        );
        final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
        final navigation = find.byType(AkBottomNav);
        final barRect = tester.getRect(navigation);
        expect(scaffold.extendBody, isTrue);
        expect(find.byType(BackdropFilter), findsOneWidget);
        expect(
          find.ancestor(
            of: find.byType(BackdropFilter),
            matching: find.byType(ClipRect),
          ),
          findsWidgets,
        );
        expect(
          tester.widget<AkBottomNav>(navigation).backgroundColor!.a,
          lessThan(1),
        );
        expect(barRect.height, 76);
        final catalog = find.byKey(const PageStorageKey('chapters-0'));
        expect(tester.getRect(catalog).bottom, barRect.bottom);
        final scrollable = find.descendant(
          of: catalog,
          matching: find.byType(Scrollable),
        );
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('chapter-测试篇章 9')),
          300,
          scrollable: scrollable,
        );
        tester
            .state<ScrollableState>(scrollable)
            .position
            .jumpTo(
              tester
                  .state<ScrollableState>(scrollable)
                  .position
                  .maxScrollExtent,
            );
        await tester.pumpAndSettle();
        final lastChapter = find.byKey(const ValueKey('chapter-测试篇章 9'));
        expect(
          tester.getRect(lastChapter).bottom,
          lessThanOrEqualTo(barRect.top),
        );
        await Scrollable.ensureVisible(
          tester.element(lastChapter),
          alignment: .5,
        );
        await tester.pumpAndSettle();
        await tester.tap(lastChapter);
        await tester.pumpAndSettle();
        final stages = find.byKey(const PageStorageKey('stages-测试篇章 9'));
        final stageInset = find.descendant(
          of: stages,
          matching: find.byType(SafeArea),
        );
        expect(tester.getSize(stageInset).height, barRect.height);
        await tester.tap(find.byTooltip('离线与缓存'));
        await tester.pumpAndSettle();
        final offline = find.byKey(const PageStorageKey('offline-groups'));
        expect(tester.widget<AkBottomNav>(navigation).selectedIndex, 0);
        expect(offline, findsOneWidget);
        final offlineScroll = tester.state<ScrollableState>(
          find.descendant(of: offline, matching: find.byType(Scrollable)).first,
        );
        offlineScroll.position.jumpTo(offlineScroll.position.maxScrollExtent);
        await tester.pumpAndSettle();
        final offlineInset = find.descendant(
          of: offline,
          matching: find.byType(SafeArea),
        );
        expect(offlineInset, findsOneWidget);
        expect(tester.getSize(offlineInset).height, barRect.height);
        await tester.tap(find.text('系统设置').last);
        await tester.pumpAndSettle();
        final settings = tester.widget<SingleChildScrollView>(
          find.byKey(const PageStorageKey('settings-root')),
        );
        expect(
          settings.padding!.resolve(TextDirection.ltr).bottom,
          20 + barRect.height,
        );
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({TargetPlatform.android}),
    );
  }

  testWidgets(
    '移动端毛玻璃底栏下剧情助手输入框不被遮挡，键盘与底部状态条不重复留白',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(bottom: 24);
      tester.view.viewPadding = const FakeViewPadding(bottom: 24);
      addTearDown(tester.view.reset);

      final repo = _Repository()..holdCacheEntry = true;
      await _mount(
        tester,
        size: const Size(390, 844),
        repository: repo,
        editorStorage: _TestEditorStorage(),
      );

      // 1. 手机竖屏全屏助手：输入框必须完整位于毛玻璃底栏上方。
      await tester.tap(find.text('创作').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('体验三镜示例'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('editor-agent-toggle')));
      await tester.pump(const Duration(seconds: 9));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }


      final nav = find.byType(AkBottomNav);
      final composer = find.byKey(const Key('agent-chat-composer'));
      var barRect = tester.getRect(nav);
      var composerRect = tester.getRect(composer);
      expect(barRect.height, 76);
      expect(composerRect.bottom, lessThanOrEqualTo(barRect.top));
      expect(composerRect.bottom, greaterThanOrEqualTo(barRect.top - 16));
      await tester.tap(find.byKey(const Key('agent-chat-input')));
      await tester.pump();

      // 2. 软键盘弹出：Scaffold 已收起底栏高度，输入框贴合键盘且无多余 76px 留白。
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      tester.view.padding = FakeViewPadding.zero;
      await tester.pumpAndSettle();
      composerRect = tester.getRect(composer);
      expect(composerRect.bottom, lessThanOrEqualTo(844 - 300));
      expect(composerRect.bottom, greaterThanOrEqualTo(844 - 300 - 16));

      tester.view.viewInsets = FakeViewPadding.zero;
      tester.view.padding = const FakeViewPadding(bottom: 24);
      await tester.pumpAndSettle();

      // 3. 中窄屏覆盖抽屉（700 <= W < 1040）：抽屉底部输入框同样不被底栏遮挡。
      await tester.binding.setSurfaceSize(const Size(800, 600));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('editor-agent-overlay')), findsOneWidget);
      barRect = tester.getRect(nav);
      composerRect = tester.getRect(composer);
      expect(composerRect.bottom, lessThanOrEqualTo(barRect.top));
      expect(composerRect.bottom, greaterThanOrEqualTo(barRect.top - 16));

      // 4. 底部派生状态条出现时：状态条自身保留安全区，编辑器不重复留白。
      await tester.binding.setSurfaceSize(const Size(390, 844));
      await tester.pumpAndSettle();
      await tester.tap(find.text('剧情馆').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chapter-慈悲灯塔')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('${_main.title}的更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('派生到创作'));
      await tester.pump();
      await tester.tap(find.text('创作').last);
      await tester.pump(const Duration(milliseconds: 300));

      final deriveBar = find.byKey(const Key('derive-status-bar'));
      expect(deriveBar, findsOneWidget);
      barRect = tester.getRect(nav);
      final deriveRect = tester.getRect(deriveBar);
      composerRect = tester.getRect(composer);
      expect(deriveRect.bottom, closeTo(barRect.top, 0.01));
      expect(composerRect.bottom, lessThanOrEqualTo(deriveRect.top));
      expect(composerRect.bottom, greaterThanOrEqualTo(deriveRect.top - 16));

      await tester.tap(find.byKey(const Key('derive-cancel-btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    '高对比度模式使用不透明底栏',
    (tester) async {
      await _mount(tester, highContrast: true);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).first).extendBody,
        isFalse,
      );
      expect(find.byType(BackdropFilter), findsNothing);
      expect(
        tester.widget<AkBottomNav>(find.byType(AkBottomNav)).backgroundColor,
        isNull,
      );
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    '窄屏桌面端保持原有底栏',
    (tester) async {
      await _mount(tester);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).first).extendBody,
        isFalse,
      );
      expect(find.byType(BackdropFilter), findsNothing);
    },
    variant: TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets(
    '宽屏移动端保留侧栏布局',
    (tester) async {
      await _mount(tester, size: const Size(1440, 900));
      expect(find.byType(AkBottomNav), findsNothing);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).first).extendBody,
        isFalse,
      );
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );
  for (final desktop in [false, true]) {
    for (final reduceMotion in [false, true]) {
      testWidgets(
        '${desktop ? '桌面端' : '移动端'}分类点击和滑动同步，减少动画：$reduceMotion',
        (tester) async {
          final size = desktop
              ? const Size(1440, 900)
              : const Size(390, 844);
          await _mount(tester, size: size, reduceMotion: reduceMotion);
          final pages = find.byKey(const PageStorageKey('category-pages'));
          expect(pages, findsOneWidget);
          await tester.tap(find.byKey(const ValueKey('category-1')));
          await tester.pump();
          if (!reduceMotion) {
            await tester.pump(const Duration(milliseconds: 100));
            final page = tester.widget<PageView>(pages).controller!.page!;
            expect(page, greaterThan(0));
            expect(page, lessThan(1));
          }
          await tester.pumpAndSettle();
          expect(find.text('慈悲灯塔'), findsOneWidget);
          expect(find.text('孤星'), findsNothing);
          final drag = desktop ? 800.0 : 300.0;
          await tester.drag(pages, Offset(-drag, 0));
          await tester.pumpAndSettle();
          expect(find.text('孤星'), findsOneWidget);
          expect(find.text('慈悲灯塔'), findsNothing);
          await tester.drag(pages, Offset(drag, 0));
          await tester.pumpAndSettle();
          expect(find.text('慈悲灯塔'), findsOneWidget);
          await tester.tap(find.byKey(const ValueKey('chapter-慈悲灯塔')));
          await tester.pumpAndSettle();
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(tester.widget<PageView>(pages).controller!.page, 1);
          expect(find.text('慈悲灯塔'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant({
          desktop ? TargetPlatform.windows : TargetPlatform.android,
        }),
      );
    }
  }
  for (final reduceMotion in [false, true]) {
    testWidgets('快速切换保留搜索与章节状态，减少动画：$reduceMotion', (tester) async {
      final repo = await _mount(tester, reduceMotion: reduceMotion);
      await tester.enterText(find.byKey(const Key('story-search')), '行动后');
      await tester.pumpAndSettle();
      await tester.tap(find.text('系统设置').last);
      await tester.pump();
      await tester.tap(find.text('基础设置'));
      await tester.pump(const Duration(milliseconds: 40));
      expect(find.byTooltip('返回设置分类'), findsOneWidget);
      await tester.tap(find.text('剧情馆').last);
      await tester.pump();
      await tester.tap(find.byTooltip('离线与缓存'));
      await tester.pump();
      await tester.tap(find.text('剧情馆').last);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<AkSearch>(find.byKey(const Key('story-search')))
            .controller
            .text,
        '行动后',
      );
      await tester.tap(find.byKey(const ValueKey('chapter-慈悲灯塔')));
      await tester.pump();
      expect(find.byKey(const Key('chapter-header')), findsOneWidget);
      expect(find.byKey(const ValueKey('main/14-1')), findsNothing);
      expect(find.byKey(const ValueKey('main/14-1-end')), findsOneWidget);
      await tester.tap(find.text('系统设置').last);
      await tester.pumpAndSettle();
      expect(find.byTooltip('返回设置分类'), findsNothing);
      expect(find.text('基础设置'), findsOneWidget);
      expect(repo.indexCalls, 1);
      expect(repo.entryCalls, 0);
      expect(tester.takeException(), isNull);
    });
  }

  for (final size in [const Size(390, 844), const Size(1440, 900)]) {
    testWidgets('缓存入口和返回路径：$size', (tester) async {
      await _mount(tester, size: size);
      final nav = find.byType(AkBottomNav);
      if (size.width < 1100) {
        expect(tester.widget<AkBottomNav>(nav).destinations, hasLength(4));
      }
      await tester.enterText(find.byKey(const Key('story-search')), '行动后');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chapter-慈悲灯塔')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('离线与缓存'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('cache-header')), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('chapter-header')), findsOneWidget);
      await tester.tap(find.byTooltip('返回剧情馆'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<AkSearch>(find.byKey(const Key('story-search')))
            .controller
            .text,
        '行动后',
      );
      await tester.tap(find.text('系统设置').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('缓存设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('离线与缓存'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('cache-header')), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('settings-header')), findsOneWidget);
      expect(find.text('基础设置'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
  for (final size in [
    const Size(1440, 900),
    const Size(1100, 700),
    const Size(320, 640),
    const Size(844, 390),
  ]) {
    testWidgets('三页在 ${size.width} × ${size.height} 下无布局溢出', (tester) async {
      await _mount(tester, size: size);
      expect(tester.takeException(), isNull);
      final desktop = size.width >= 1100;
      expect(
        find.byKey(const Key('desktop-sidebar')),
        desktop ? findsOneWidget : findsNothing,
      );
      expect(find.byKey(const ValueKey('main/14-1')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('chapter-慈悲灯塔')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('main/14-1')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('story-search')), findsOneWidget);
      await tester.tap(find.byTooltip('离线与缓存'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      for (final label in ['系统设置', '剧情馆']) {
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    });
  }

  for (final scale in [1.0, 1.6]) {
    testWidgets('移动端滚动固定 header，返回章节目录（文字缩放 $scale）', (tester) async {
      final entries = List.generate(
        40,
        (i) => StoryEntry(
          '剧情 $i',
          'long/$i',
          code: 'ST-$i',
          name: '长篇剧情 $i',
          tag: '行动前',
        ),
      );
      final groups = List.generate(30, (i) => StoryGroup('测试篇章 $i', entries));
      await _mount(
        tester,
        size: const Size(320, 640),
        textScale: scale,
        repository: _Repository(groups: groups),
      );
      final catalogHeader = find.byKey(const Key('catalog-header'));
      final catalogRect = tester.getRect(catalogHeader);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
      await tester.pumpAndSettle();
      expect(tester.getRect(catalogHeader), catalogRect);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 1000));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chapter-测试篇章 0')));
      await tester.pumpAndSettle();
      expect(find.byType(Checkbox), findsNothing);
      final chapterHeader = find.byKey(const Key('chapter-header'));
      final chapterRect = tester.getRect(chapterHeader);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
      await tester.pumpAndSettle();
      expect(tester.getRect(chapterHeader), chapterRect);
      expect(find.text('选择'), findsNothing);
      expect(find.byType(Checkbox), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(catalogHeader, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('首次下载目录后刷新设置中的缓存占用', (tester) async {
    await _mount(tester, repository: _Repository()..cacheIndex = true);
    await tester.tap(find.text('系统设置').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('缓存设置'));
    await tester.pumpAndSettle();
    expect(find.text('缓存占用：1.0 MB'), findsOneWidget);
  });

  testWidgets('玩法衍生分类展示并打开剧情', (tester) async {
    await _mount(
      tester,
      size: const Size(1440, 900),
      repository: _Repository(
        groups: const [
          StoryGroup(
            '傀影与猩红孤钻',
            [
              StoryEntry(
                '序章',
                'obt/roguelike/ro1/level_rogue1_entry',
                name: '序章',
              ),
            ],
            id: 'rogue_1',
            entryType: 'GAMEPLAY',
          ),
        ],
      ),
    );
    await tester.tap(find.byKey(const Key('category-4')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('chapter-傀影与猩红孤钻')), findsOneWidget);
    expect(find.byType(ShaderMask), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chapter-傀影与猩红孤钻')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('obt/roguelike/ro1/level_rogue1_entry')),
      findsOneWidget,
    );
  });
  testWidgets('剧情馆分页限制每页十个篇章并在搜索后重置', (tester) async {
    final groups = List.generate(
      21,
      (index) => StoryGroup('篇章$index', [
        StoryEntry('剧情$index', 'story/$index'),
      ], entryType: 'MAINLINE'),
    );
    await _mount(tester, repository: _Repository(groups: groups));
    expect(find.text('21 个篇章 · 21 幕'), findsOneWidget);
    expect(find.byKey(const ValueKey('chapter-篇章10')), findsNothing);
    await tester.scrollUntilVisible(
      find.byTooltip('下一页'),
      500,
      scrollable: find.descendant(
        of: find.byKey(const PageStorageKey('chapters-0')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.drag(
      find.byKey(const PageStorageKey('chapters-0')),
      const Offset(0, -300),
    );
    await tester.pumpAndSettle();
    expect(find.text('1 / 3'), findsOneWidget);
    await tester.tap(find.byTooltip('下一页'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('chapter-篇章10')), findsOneWidget);
    expect(find.byKey(const ValueKey('chapter-篇章0')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('chapter-篇章10')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回剧情馆'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('chapter-篇章10')), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byTooltip('下一页'),
      500,
      scrollable: find.descendant(
        of: find.byKey(const PageStorageKey('chapters-0')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.drag(
      find.byKey(const PageStorageKey('chapters-0')),
      const Offset(0, -300),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('选择页码'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第 3 页').last);
    await tester.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);
    expect(
      tester
          .widget<AkIconButton>(
            find.byWidgetPredicate(
              (w) => w is AkIconButton && w.tooltip == '下一页',
            ),
          )
          .onPressed,
      isNull,
    );
    await tester.enterText(find.byKey(const Key('story-search')), '篇章1');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump(const Duration(milliseconds: 260));
    await tester.pumpAndSettle();
    // 统一搜索中枢的剧情目录结果直接平铺展示全部命中章节，不分页。
    expect(find.byKey(const ValueKey('chapter-篇章1')), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('chapter-篇章19')),
      500,
      scrollable: find.descendant(
        of: find.byKey(const PageStorageKey('search-catalog-results')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(find.byKey(const ValueKey('chapter-篇章19')), findsOneWidget);
    // 清空搜索后回到浏览态，保留原有第 3 页状态。
    await tester.tap(find.byTooltip('清空'));
    await tester.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('分类和搜索保留真实条目，未知分类不丢失', (tester) async {
    await _mount(tester, size: const Size(1440, 900));
    await tester.tap(find.byKey(const Key('category-2')));
    await tester.pumpAndSettle();
    expect(find.text('慈悲灯塔'), findsNothing);
    expect(find.byKey(const ValueKey('side/cw')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('chapter-孤星')));
    await tester.pumpAndSettle();
    expect(find.text('CW-1'), findsOneWidget);
    await tester.tap(find.byTooltip('返回剧情馆'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('category-5')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chapter-一些选择')));
    await tester.pumpAndSettle();
    expect(find.text('干员密录'), findsOneWidget);
    await tester.tap(find.byTooltip('返回剧情馆'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('category-4')));
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的剧情'), findsOneWidget);
    await tester.tap(find.text('查看全部剧情'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('story-search')), '行动后');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('main/14-1-end')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('chapter-慈悲灯塔')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('main/14-1')), findsNothing);
    expect(find.byKey(const ValueKey('main/14-1-end')), findsOneWidget);
    await tester.tap(find.byTooltip('返回剧情馆'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('story-search')), '不存在的剧情');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump(const Duration(milliseconds: 260));
    await tester.pumpAndSettle();
    expect(find.text('没有找到「不存在的剧情」'), findsOneWidget);
  });

  testWidgets('派生到创作后立即在离线列表按章节显示原剧情', (tester) async {
    final repo = await _mount(tester, editorStorage: EditorStorageFake());
    await tester.tap(find.byKey(const ValueKey('chapter-慈悲灯塔')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('${_main.title}的更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('派生到创作'));
    await tester.pumpAndSettle();

    // 后台缓存完成后不阻塞浏览，状态条提示就绪并支持立即打开编辑。
    expect(find.byKey(const Key('derive-status-bar')), findsOneWidget);
    expect(find.text('《${_main.title}》已就绪'), findsOneWidget);
    expect(find.byKey(const Key('derive-open-ready-btn')), findsOneWidget);
    expect(find.byTooltip('已缓存'), findsOneWidget);

    await tester.tap(find.byTooltip('离线与缓存'));
    await tester.pumpAndSettle();
    final chapter = find.byKey(const ValueKey('offline-慈悲灯塔'));
    expect(chapter, findsOneWidget);
    await tester.tap(chapter);
    await tester.pumpAndSettle();
    expect(find.text(_main.title), findsOneWidget);

    // 点击「立即打开编辑」后加载脚本并进入编辑器。
    await tester.tap(find.byKey(const Key('derive-open-ready-btn')));
    await tester.pump();
    repo.pending!.complete(
      StoryDocument(title: _main.title, script: StoryScript.parse('正文')),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('derive-status-bar')), findsNothing);
    expect(find.byTooltip('本地作品'), findsOneWidget);
  });

  testWidgets('剧情菜单只缓存对应剧情，失败后可重试', (tester) async {
    final repo = await _mount(
      tester,
      repository: _Repository()..failCache = true,
    );
    await tester.tap(find.byKey(const ValueKey('chapter-慈悲灯塔')));
    await tester.pumpAndSettle();
    expect(find.text('选择'), findsNothing);
    expect(find.byType(Checkbox), findsNothing);
    final button = find.byTooltip('${_main.title}的更多操作');
    final buttonRect = tester.getRect(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    // 菜单在触发按钮下方展开，不遮挡按钮本身。
    expect(
      tester.getRect(find.text('缓存')).top,
      greaterThan(buttonRect.bottom),
    );
    await tester.tap(find.text('缓存'));
    await tester.pumpAndSettle();
    expect(repo.entryCalls, 1);
    // 失败任务在缓存页展示并可直接重试。
    await tester.tap(find.byTooltip('离线与缓存'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('重试失败任务'), findsOneWidget);
    repo.failCache = false;
    await tester.tap(find.byTooltip('重试失败任务'));
    await tester.pumpAndSettle();
    expect(repo.entryCalls, 2);
    await tester.tap(find.text('剧情馆').last);
    await tester.pumpAndSettle();
    expect(find.byTooltip('已缓存'), findsOneWidget);
    await tester.tap(find.byTooltip('${_main.title}的更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('缓存'), findsNothing);
    expect(find.text('删除此幕缓存'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });


  testWidgets('设置滑块更新后切换页面保持设置值', (tester) async {
    final repo = await _mount(tester);
    await tester.tap(find.text('系统设置').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('基础设置'));
    await tester.pumpAndSettle();
    final slider = find.byKey(const ValueKey('setting-主音量'));
    final before = tester.widget<AkSlider>(slider).value;
    await tester.tapAt(tester.getTopLeft(slider) + const Offset(45, 12));
    await tester.pumpAndSettle();
    final after = tester.widget<AkSlider>(slider).value;
    expect(after, isNot(before));
    await tester.tap(find.text('剧情馆').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('系统设置').last);
    await tester.pumpAndSettle();
    expect(slider, findsNothing);
    expect(find.byTooltip('返回设置分类'), findsNothing);
    await tester.tap(find.text('基础设置'));
    await tester.pumpAndSettle();
    expect(tester.widget<AkSlider>(slider).value, after);
    expect(repo.indexCalls, 1);
    expect(repo.entryCalls, 0);
    expect(repo.prepareCalls, 0);
  });

  testWidgets('目录失败可重试，播放失败退出准备层并可重试', (tester) async {
    final repo = _Repository()..failIndex = true;
    await _mount(tester, repository: repo);
    expect(find.text('暂时无法读取目录'), findsOneWidget);
    repo.failIndex = false;
    await tester.tap(find.text('重新加载目录'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chapter-慈悲灯塔')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey(_main.path)));
    await tester.pump();
    expect(find.text('正在准备演出'), findsOneWidget);
    repo.pending!.completeError(const FormatException('脚本缺失'));
    await tester.pumpAndSettle();
    expect(find.text('正在准备演出'), findsNothing);
    expect(find.textContaining('脚本缺失'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(repo.entryCalls, 2);
    repo.pending!.completeError(const FormatException('脚本缺失'));
    await tester.pumpAndSettle();
  });

  testWidgets('大字模式及搜索键盘弹出时页面仍可布局', (tester) async {
    await _mount(tester, textScale: 1.5);
    await tester.tap(find.byKey(const Key('story-search')));
    await tester.pumpAndSettle();
    await tester.binding.setSurfaceSize(const Size(390, 440));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.tap(find.text('系统设置').last);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面默认窗口客户区尺寸进入创作页即显示编辑器完整宽屏布局', (tester) async {
    // 1400×800 桌面窗口扣除系统边框后的典型客户区尺寸。
    await _mount(
      tester,
      size: const Size(1384, 761),
      editorStorage: EditorStorageFake(),
    );
    expect(find.byKey(const Key('desktop-sidebar')), findsOneWidget);
    await tester.tap(find.text('创作').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建作品'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.text('演出台'), findsOneWidget);
    expect(find.text('编排台'), findsOneWidget);
    expect(find.text('剧本台'), findsOneWidget);
    expect(find.textContaining('结构树'), findsOneWidget);
    expect(find.text('指令属性'), findsOneWidget);
    await tester.tap(find.text('系统设置').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('创作').last);
    await tester.pumpAndSettle();
    // S-07：切回创作页自动恢复上次编辑作品，顶栏保留返回作品列表入口。
    expect(find.text('演出台'), findsOneWidget);
    expect(find.byTooltip('本地作品'), findsOneWidget);
    await tester.tap(find.byTooltip('本地作品'));
    await tester.pumpAndSettle();
    expect(find.text('我的作品'), findsOneWidget);
    expect(find.byTooltip('本地作品'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('异步派生使用非阻塞状态条，展示进度与目标名称且可取消或就绪打开', (tester) async {
    final repo = _Repository()
      ..allowPrepare = true
      ..prepareTotal = 3
      ..holdCacheEntry = true;
    await _mount(tester, repository: repo, editorStorage: EditorStorageFake());
    await tester.tap(find.byKey(const ValueKey('chapter-慈悲灯塔')));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('${_after.title}的更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('派生到创作'));
    await tester.pump();

    // 不再在 StoryLauncher 内挂载全屏 ModalBarrier 锁死应用，而是展示可取消的底部状态条。
    expect(
      find.descendant(
        of: find.byType(Scaffold),
        matching: find.byType(ModalBarrier),
      ),
      findsNothing,
    );
    final bar = find.byKey(const Key('derive-status-bar'));
    expect(bar, findsOneWidget);
    expect(
      find.descendant(of: bar, matching: find.text('派生《${_after.title}》')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: bar, matching: find.text('正在后台缓存，完成后可打开编辑…')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<AkProgress>(
            find.descendant(of: bar, matching: find.byType(AkProgress)),
          )
          .value,
      isNull,
    );

    repo.cacheEntryProgress?.call(1, 4);
    await tester.pump();
    expect(
      find.descendant(of: bar, matching: find.text('正在后台缓存 1 / 4（25%）')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<AkProgress>(
            find.descendant(of: bar, matching: find.byType(AkProgress)),
          )
          .value,
      0.25,
    );

    // 下载期间仍可点击队列中同一剧情，提示进度并可勾选自动打开。
    await tester.tap(find.byTooltip('${_after.title}的更多操作'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('派生到创作（缓存中…）'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('该剧情正在缓存（已完成 25%），完成后可派生'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('derive-auto-open-checkbox')));
    await tester.pump();
    await tester.tap(find.text('确定'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    repo.pendingCacheEntry!.complete(const []);
    await tester.pump();
    repo.pending!.complete(
      StoryDocument(title: _after.title, script: StoryScript.parse('派生正文')),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('derive-status-bar')), findsNothing);
    expect(find.byTooltip('本地作品'), findsOneWidget);
    expect(find.text('演出'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('异步派生支持取消且显式区分网络、磁盘与解析异常并提供重试', (tester) async {
    final repo = _Repository()..holdCacheEntry = true;
    await _mount(tester, repository: repo, editorStorage: EditorStorageFake());
    await tester.tap(find.byKey(const ValueKey('chapter-慈悲灯塔')));
    await tester.pumpAndSettle();

    // 1. 取消进行中的派生任务。
    await tester.tap(find.byTooltip('${_main.title}的更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('派生到创作'));
    await tester.pump();
    expect(find.byKey(const Key('derive-cancel-btn')), findsOneWidget);
    await tester.tap(find.byKey(const Key('derive-cancel-btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('derive-status-bar')), findsNothing);

    // 2. 网络异常。
    repo
      ..holdCacheEntry = false
      ..cacheError = const SocketException('unreachable');
    await tester.tap(find.byTooltip('${_main.title}的更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('派生到创作'));
    await tester.pumpAndSettle();
    expect(find.textContaining('网络异常'), findsOneWidget);
    expect(find.byKey(const Key('derive-retry-btn')), findsOneWidget);

    // 3. 磁盘写入异常（点击重试验证）。
    repo.cacheError = const FileSystemException('No space left on device');
    await tester.tap(find.byKey(const Key('derive-retry-btn')));
    await tester.pumpAndSettle();
    expect(find.textContaining('磁盘写入异常'), findsOneWidget);

    // 4. 脚本解析异常。
    repo.cacheError = null;
    await tester.tap(find.byKey(const Key('derive-retry-btn')));
    await tester.pumpAndSettle();
    expect(find.text('《${_main.title}》已就绪'), findsOneWidget);
    await tester.tap(find.byKey(const Key('derive-open-ready-btn')));
    await tester.pump();
    repo.pending!.completeError(const FormatException('括号未闭合'));
    await tester.pumpAndSettle();
    expect(find.textContaining('脚本解析失败：括号未闭合'), findsWidgets);
    AkToast.hide();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('统一搜索中枢支持 scope 徽标、跨 scope CTA、联想与 Esc 回退', (tester) async {
    await _mount(tester, size: const Size(1280, 800));
    // 不再存在旧的「全文 / 回目录」模式切换按钮
    expect(find.byKey(const Key('story-search-mode-toggle')), findsNothing);

    // 1. 聚焦空输入展示联想浮层与示例词
    await tester.tap(find.byKey(const Key('story-search')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('search-suggestions-panel')), findsOneWidget);
    expect(find.byKey(const ValueKey('search-sample-巴别塔')), findsOneWidget);

    // 2. 点击示例词「巴别塔」：补全输入、落历史并进入结果态（默认剧情目录）
    await tester.tap(find.byKey(const ValueKey('search-sample-巴别塔')));
    await tester.pump(const Duration(milliseconds: 260));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('story-search-scope')), findsOneWidget);
    // 剧情目录无名为「巴别塔」的剧情，但台词全文命中 1 幕，展示放大 CTA 与徽标
    expect(find.text('没有名为「巴别塔」的剧情'), findsOneWidget);
    expect(find.byKey(const Key('search-scope-lines-badge')), findsOneWidget);
    expect(find.text('1幕'), findsOneWidget);
    expect(
      find.byKey(const Key('search-cross-scope-cta-button')),
      findsOneWidget,
    );

    // 3. 点击跨 scope CTA 直达台词全文结果
    await tester.tap(find.byKey(const Key('search-cross-scope-cta-button')));
    await tester.pumpAndSettle();
    expect(find.text('14-1 余火 行动前'), findsOneWidget);
    expect(find.text('凯尔希'), findsOneWidget);

    // 4. Esc 从结果态清空并返回浏览态
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('story-search-scope')), findsNothing);
    expect(find.byKey(const ValueKey('category-0')), findsOneWidget);

    // 5. 再次聚焦应看到历史搜索「巴别塔」，输入「凯尔」应看到说话人联想
    await tester.tap(find.byKey(const Key('story-search')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('search-history-巴别塔')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('story-search')), '凯尔');
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('search-suggest-speaker-凯尔希')),
      findsOneWidget,
    );

    // 6. 点击说话人联想直接进入台词 scope 并限定人物（默认按剧情顺序）
    await tester.tap(find.byKey(const ValueKey('search-suggest-speaker-凯尔希')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('search-person-chip')), findsOneWidget);
    expect(find.text('限定人物：凯尔希'), findsOneWidget);
    expect(find.text('按剧情顺序'), findsOneWidget);

    // 7. 剧情目录与台词双命中时，在剧情目录底部展示跨 scope CTA
    await tester.tap(find.byKey(const Key('search-person-chip')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('story-search')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('story-search')), '慈悲灯塔');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump(const Duration(milliseconds: 260));
    await tester.pumpAndSettle();
    // 切回剧情目录 scope 检查章节卡片与底部 CTA
    await tester.tap(find.byKey(const Key('search-scope-catalog')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('chapter-慈悲灯塔')), findsOneWidget);
    expect(find.text('想找的是台词？'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('启动自动检查更新', () {
    AppUpdateClient makeClient({
      required String responseTag,
      required Directory directory,
      VoidCallback? onRequest,
      int statusCode = 200,
    }) => AppUpdateClient(
      currentVersion: '0.4.0',
      files: TestUpdateStore(directory),
      client: MockClient.streaming((request, bodyStream) async {
        if (request.url.host == 'example.com') {
          return http.StreamedResponse(
            Stream.value(utf8.encode('installer-bytes')),
            200,
            contentLength: 15,
          );
        }
        onRequest?.call();
        if (statusCode != 200) {
          return http.StreamedResponse(
            Stream.value(utf8.encode('error')),
            statusCode,
          );
        }
        return http.StreamedResponse(
          Stream.value(
            utf8.encode(
              releaseBody(
                tag: responseTag,
                body: '新增自动更新提醒。',
                assets: const [
                  {
                    'name': 'arknights_story_player-v0.5.0-windows-x64-setup.exe',
                    'browser_download_url': 'https://example.com/setup.exe',
                    'size': 2048,
                  },
                ],
              ),
            ),
          ),
          200,
        );
      }),
    );

    Directory tempDir() {
      final dir = Directory.systemTemp.createTempSync('launch-update-test');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      return dir;
    }

    testWidgets('开关关闭时不发起更新请求', (tester) async {
      var requests = 0;
      final repo = _Repository();
      await repo.store.setPlaybackSettings(
        const PlaybackSettings(autoCheckUpdate: false),
      );
      final client = makeClient(
        responseTag: 'v0.5.0',
        directory: tempDir(),
        onRequest: () => requests++,
      );
      addTearDown(client.close);
      await _mount(tester, repository: repo, updateClient: client);
      expect(requests, 0);
      expect(find.byKey(const ValueKey('auto-update-confirm')), findsNothing);
    });

    testWidgets('已是最新版本时保持静默', (tester) async {
      var latestRequests = 0;
      final latestClient = makeClient(
        responseTag: 'v0.4.0',
        directory: tempDir(),
        onRequest: () => latestRequests++,
      );
      addTearDown(latestClient.close);
      await _mount(tester, updateClient: latestClient);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(latestRequests, 1);
      expect(find.byKey(const ValueKey('auto-update-confirm')), findsNothing);
    });

    testWidgets('检查失败时保持静默且无异常', (tester) async {
      var failRequests = 0;
      final failClient = makeClient(
        responseTag: 'v0.5.0',
        directory: tempDir(),
        statusCode: 500,
        onRequest: () => failRequests++,
      );
      addTearDown(failClient.close);
      await _mount(tester, updateClient: failClient);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      // 主通道 HTTP 500 后会自动尝试 Atom 备用通道，总共发起 2 次请求并静默失败。
      expect(failRequests, 2);
      expect(find.byKey(const ValueKey('auto-update-confirm')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('有新版本时取消未勾选不再提醒则保持开关开启', (tester) async {
      var requests = 0;
      final repo = _Repository();
      final client = makeClient(
        responseTag: 'v0.5.0',
        directory: tempDir(),
        onRequest: () => requests++,
      );
      addTearDown(client.close);
      await _mount(tester, repository: repo, updateClient: client);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(requests, 1);
      expect(find.text('发现新版本'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('auto-update-cancel')));
      await tester.pumpAndSettle();
      expect(repo.store.playbackSettings.autoCheckUpdate, isTrue);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('有新版本时勾选不再提醒并取消则自动关闭开关', (tester) async {
      var requests = 0;
      final repo = _Repository();
      final client = makeClient(
        responseTag: 'v0.5.0',
        directory: tempDir(),
        onRequest: () => requests++,
      );
      addTearDown(client.close);
      await _mount(tester, repository: repo, updateClient: client);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(requests, 1);
      expect(find.text('发现新版本'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('auto-update-dont-remind')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('auto-update-cancel')));
      await tester.pumpAndSettle();
      expect(repo.store.playbackSettings.autoCheckUpdate, isFalse);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('点击立即更新保持开关开启并跳转关于页直接下载', (tester) async {
      var requests = 0;
      final repo = _Repository();
      final dir = tempDir();
      final client = makeClient(
        responseTag: 'v0.5.0',
        directory: dir,
        onRequest: () => requests++,
      );
      addTearDown(client.close);
      await _mount(tester, repository: repo, updateClient: client);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(requests, 1);
      expect(find.text('发现新版本'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('auto-update-dont-remind')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('auto-update-confirm')));
      await tester.pump();
      await tester.runAsync(() async {
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (find.text('已保存到下载目录').evaluate().isEmpty &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
      expect(repo.store.playbackSettings.autoCheckUpdate, isTrue);
      expect(find.text('关于'), findsWidgets);
      expect(find.text('已保存到下载目录'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });
}

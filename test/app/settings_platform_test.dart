import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:arknights_story_player/app/home/settings_page.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';

void main() {
  testWidgets('切换主题立即更新颜色并保留当前设置页面', (tester) async {
    var settings = const PlaybackSettings();
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => MaterialApp(
          theme: buildAppTheme(light: settings.lightTheme),
          home: Scaffold(
            body: SettingsPage(
              concurrency: 4,
              onConcurrencyChanged: (_) {},
              isMobile: false,
              isDesktop: false,
              caching: false,
              onOpenDirectory: () {},
              onMoveDirectory: () {},
              onClearCache: () {},
              directoryBusy: false,
              settings: settings,
              onSettingsChanged: (value) => setState(() => settings = value),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('基础设置'));
    await tester.pumpAndSettle();
    final toggle = find.byKey(const ValueKey('setting-light-theme'));
    expect(
      tester.widget<AkSwitch>(find.descendant(of: toggle, matching: find.byType(AkSwitch))).value,
      isFalse,
    );
    expect(Theme.of(tester.element(toggle)).brightness, Brightness.dark);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(settings.lightTheme, isTrue);
    expect(
      tester.widget<AkSwitch>(find.descendant(of: toggle, matching: find.byType(AkSwitch))).value,
      isTrue,
    );
    expect(Theme.of(tester.element(toggle)).brightness, Brightness.light);
    expect(
      AkControlTheme.colorsOf(tester.element(toggle)).bgCanvas,
      const Color(0xfff5f5f5),
    );
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(settings.lightTheme, isFalse);
    expect(Theme.of(tester.element(toggle)).brightness, Brightness.dark);
  });
  testWidgets('缓存设置可自定义每部作品的素材上限，拦截无效值并恢复默认', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var settings = const PlaybackSettings();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsPage(
            concurrency: 4,
            onConcurrencyChanged: (_) {},
            isMobile: true,
            isDesktop: false,
            caching: false,
            onOpenDirectory: () {},
            onMoveDirectory: () {},
            onClearCache: () {},
            directoryBusy: false,
            onSettingsChanged: (value) => settings = value,
          ),
        ),
      ),
    );
    await tester.tap(find.text('缓存设置'));
    await tester.pumpAndSettle();
    final row = find.text('每部作品的素材上限');
    await tester.ensureVisible(row);
    expect(find.text('1024 MiB'), findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    for (final invalid in ['0', '3.5', '4097']) {
      await tester.enterText(find.byType(AkInput), invalid);
      await tester.pumpAndSettle();
      expect(find.text('请输入 1 到 4096 之间的整数'), findsOneWidget);
      expect(settings.editorAssetLimitMiB, 1024);
    }
    await tester.enterText(find.byType(AkInput), '1536');
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('1536 MiB'), findsOneWidget);
    expect(settings.editorAssetLimitBytes, 1536 * 1024 * 1024);
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复默认（1024 MiB）'));
    await tester.pumpAndSettle();
    expect(settings.editorAssetLimitMiB, 1024);
  });

  for (final platform in TargetPlatform.values) {
    testWidgets('$platform 仅显示当前平台可用的缓存设置', (tester) async {
      final store = AssetStore();
      addTearDown(store.close);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SettingsPage(
              concurrency: 4,
              onConcurrencyChanged: (_) {},
              isMobile: store.isMobile,
              isDesktop: store.isDesktop,
              caching: false,
              onOpenDirectory: () {},
              onClearCache: () {},
              onMoveDirectory: () {},
              directoryBusy: false,
              cacheBytes: 1048576,
              cacheLocation: '/cache',
            ),
          ),
        ),
      );
      await tester.tap(find.text('缓存设置'));
      await tester.pumpAndSettle();
      final mobile =
          platform == TargetPlatform.android || platform == TargetPlatform.iOS;
      final desktop =
          platform == TargetPlatform.windows ||
          platform == TargetPlatform.macOS ||
          platform == TargetPlatform.linux;
      expect(
        find.text('关闭后，使用移动数据缓存前不再弹窗确认。'),
        mobile ? findsOneWidget : findsNothing,
      );
      expect(
        find.byKey(const ValueKey('setting-移动数据缓存提示')),
        mobile ? findsOneWidget : findsNothing,
      );
      expect(find.text('打开目录'), desktop ? findsOneWidget : findsNothing);
      expect(find.text('更改目录'), desktop ? findsOneWidget : findsNothing);
      expect(find.text('/cache'), desktop ? findsOneWidget : findsNothing);
      expect(find.text('缓存占用：1.0 MB'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant({platform}));
  }
  testWidgets('设置分类下钻、调整并诊断节点', (tester) async {
    final requests = <Uri>[];
    var master = 0.0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsPage(
            concurrency: 4,
            onConcurrencyChanged: (_) {},
            isMobile: false,
            isDesktop: false,
            caching: false,
            onOpenDirectory: () {},
            onMoveDirectory: () {},
            directoryBusy: false,
            onClearCache: () {},
            onSettingsChanged: (value) => master = value.master,
            probe: (uri) async {
              requests.add(uri);
              return requests.length == 1;
            },
          ),
        ),
      ),
    );
    final categories = ['基础设置', '创作设置', '缓存设置', '网络设置', '关于'];
    final positions = categories
        .map((label) => tester.getTopLeft(find.text(label)).dy)
        .toList();
    expect(positions, orderedEquals([...positions]..sort()));
    expect(find.text('主音量'), findsNothing);
    await tester.tap(find.text('基础设置'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('setting-light-theme')), findsOneWidget);
    expect(find.byKey(const ValueKey('setting-自动播放等待')), findsOneWidget);
    expect(find.byKey(const ValueKey('setting-逐字出字间隔')), findsOneWidget);
    expect(find.text('语音 Voice（预留）'), findsNothing);
    final slider = tester.widget<AkSlider>(
      find.byKey(const ValueKey('setting-主音量')),
    );
    slider.onChanged!(.3 * 100);
    await tester.pump();
    expect(master, .3);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('网络设置'));
    await tester.pumpAndSettle();
    // 进入分类自动执行一次诊断，无需手动点击。
    expect(requests, hasLength(2));
    expect(find.text('连接成功'), findsOneWidget);
    expect(find.text('连接失败'), findsOneWidget);
    // 手动按钮保留，用于再次检测。
    await tester.tap(find.text('重新检测'));
    await tester.pumpAndSettle();
    expect(requests, hasLength(4));
    expect(find.text('连接失败'), findsNWidgets(2));
    expect(find.text('强制离线模式'), findsNothing);
  });

  for (final mobile in [true, false]) {
    testWidgets('缓存设置能清空素材缓存（isMobile: $mobile）', (tester) async {
      var cleared = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, update) {
                return SettingsPage(
                  concurrency: 4,
                  onConcurrencyChanged: (_) {},
                  isMobile: mobile,
                  isDesktop: !mobile,
                  caching: false,
                  onOpenDirectory: () {},
                  onClearCache: () => cleared = true,
                  onMoveDirectory: () {},
                  directoryBusy: false,
                  cacheBytes: 1024,
                  cacheLocation: 'C:/cache',
                );
              },
            ),
          ),
        ),
      );
      await tester.tap(find.text('缓存设置'));
      await tester.pumpAndSettle();
      expect(find.text('本地媒体缓存目录'), mobile ? findsNothing : findsOneWidget);
      await tester.ensureVisible(find.text('清空素材缓存'));
      await tester.tap(find.text('清空素材缓存'));
      expect(cleared, isTrue);
    });
  }

  testWidgets('创作设置可调整偏好、持久化解析并展示桌面草稿目录', (tester) async {
    var settings = const PlaybackSettings();
    var openedDraftDir = false;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => MaterialApp(
          home: Scaffold(
            body: SettingsPage(
              concurrency: 4,
              onConcurrencyChanged: (_) {},
              isMobile: false,
              isDesktop: true,
              caching: false,
              onOpenDirectory: () {},
              onMoveDirectory: () {},
              onClearCache: () {},
              directoryBusy: false,
              settings: settings,
              onSettingsChanged: (value) => setState(() => settings = value),
              editorDraftBytes: 2 * 1048576,
              editorDraftLocation: 'C:/drafts/story-editor-v1',
              onOpenEditorDraftDirectory: () => openedDraftDir = true,
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('创作设置'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('setting-editor-preview-range')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('从头播放').last);
    await tester.pumpAndSettle();
    expect(settings.editorPreviewRange, EditorPreviewRange.full);

    await tester.tap(find.byKey(const ValueKey('setting-editor-inherited-drag')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自动插入覆盖').last);
    await tester.pumpAndSettle();
    expect(
      settings.editorInheritedDragAction,
      EditorInheritedDragAction.override,
    );

    await tester.tap(find.byKey(const ValueKey('setting-editor-stage-snap')));
    await tester.pumpAndSettle();
    expect(settings.editorStageSnap, isFalse);

    await tester.tap(
      find.byKey(const ValueKey('setting-editor-expand-advanced')),
    );
    await tester.pumpAndSettle();
    expect(settings.editorExpandAdvanced, isTrue);

    await tester.tap(
      find.byKey(const ValueKey('setting-editor-export-embed-prts')),
    );
    await tester.pumpAndSettle();
    expect(settings.editorExportEmbedPrts, isTrue);

    expect(find.text('本地草稿占用：2.0 MB'), findsOneWidget);
    expect(find.text('C:/drafts/story-editor-v1'), findsOneWidget);
    await tester.ensureVisible(
      find.byKey(const ValueKey('setting-open-editor-draft-dir')),
    );
    await tester.tap(
      find.byKey(const ValueKey('setting-open-editor-draft-dir')),
    );
    expect(openedDraftDir, isTrue);

    // 校验 JSON 往返与旧版 JSON 缺省兼容。
    final restored = PlaybackSettings.fromJson(settings.toJson());
    expect(restored.editorPreviewRange, EditorPreviewRange.full);
    expect(
      restored.editorInheritedDragAction,
      EditorInheritedDragAction.override,
    );
    expect(restored.editorStageSnap, isFalse);
    expect(restored.editorExpandAdvanced, isTrue);
    expect(restored.editorExportEmbedPrts, isTrue);

    final legacy = PlaybackSettings.fromJson(const {'master': 0.5});
    expect(legacy.editorPreviewRange, EditorPreviewRange.fromBeat);
    expect(legacy.editorInheritedDragAction, EditorInheritedDragAction.ask);
    expect(legacy.editorStageSnap, isTrue);
    expect(legacy.editorExpandAdvanced, isFalse);
    expect(legacy.editorExportEmbedPrts, isFalse);
  });

  testWidgets('窄屏设置页说明图标点击浮现并在点击外部后收起', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(light: true),
        home: Scaffold(
          body: SettingsPage(
            concurrency: 4,
            onConcurrencyChanged: (_) {},
            isMobile: true,
            isDesktop: false,
            caching: false,
            onOpenDirectory: () {},
            onMoveDirectory: () {},
            onClearCache: () {},
            directoryBusy: false,
          ),
        ),
      ),
    );

    await tester.tap(find.text('创作设置'));
    await tester.pumpAndSettle();

    expect(find.byType(AkSegmentedControl<EditorPreviewRange>), findsNothing);
    expect(find.byType(AkSegmentedControl<EditorInheritedDragAction>), findsNothing);
    expect(find.textContaining('决定创作页点击「全屏试播」'), findsNothing);

    await tester.tap(find.byType(AkHelpTip).first);
    await tester.pumpAndSettle();
    expect(find.textContaining('决定创作页点击「全屏试播」'), findsOneWidget);

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.textContaining('决定创作页点击「全屏试播」'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

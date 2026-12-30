import 'package:arknights_story_player/app/theme/components/ak_editor_widgets.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/preview_runner/story_preview_service.dart';
import 'package:arknights_story_player/story_editor/shared/agent_session_store.dart';
import 'package:arknights_story_player/story_editor/story_editor_page.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/editor_storage_fake.dart';
import '../helpers/memory_cache.dart';
import 'shared/test_helpers.dart';

Future<AiSettingsRepository> _settingsRepository(AssetStore store) async {
  final repo = AiSettingsRepository(
    store: store,
    secretStore: MemoryAiSecretStore(),
  );
  await repo.loadSettings();
  await repo.saveChatConfig(
    const AiChatConfig(
      enabled: true,
      activeProviderId: 'default',
      providers: [
        AiChatProviderProfile(
          id: 'default',
          name: 'Default',
          baseUrl: 'https://chat.example.com/v1',
          activeModelId: 'fake-model',
        ),
      ],
    ),
    newApiKey: 'chat-key',
  );
  return repo;
}

Future<void> _pumpEditor(
  WidgetTester tester, {
  required EditorStorageFake storage,
  required AssetStore store,
  required AiSettingsRepository settings,
  required Size size,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final project = sampleProject(title: '布局矩阵作品');
  storage.projects[project.id] = project;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: StoryEditorPage(
          storage: storage,
          store: store,
          aiSettingsRepository: settings,
          agentSessionStore: MemoryAgentSessionStore(),
          previewService: StoryPreviewService(renderer: FakePreviewFrameRenderer()),
          incoming: project,
          active: true,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  // 等待可选的素材索引/目录加载超时降级（8 秒），并完成工作副本初始化。
  await tester.pump(const Duration(seconds: 9));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('V2 响应式布局：代表断点无溢出，桌面互斥停靠且舞台列宽不低于 600px', (tester) async {
    const sizes = [Size(1024, 720), Size(1280, 720), Size(1920, 1080)];
    const tabs = ['演出台', '编排台', '剧本台'];

    for (final size in sizes) {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      final storage = EditorStorageFake();
      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      final settings = await _settingsRepository(store);
      await _pumpEditor(
        tester,
        storage: storage,
        store: store,
        settings: settings,
        size: size,
      );
      expect(tester.takeException(), isNull, reason: '初始 $size');

      for (final tab in tabs) {
        await tester.tap(find.text(tab).first);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$size $tab 关助手');

        await tester.tap(find.byKey(const Key('editor-agent-toggle')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$size $tab 开助手');

        if (size == const Size(1280, 720)) {
          final pane = tester.getSize(
            find.byKey(const ValueKey('editor-workspace-pane')),
          );
          expect(
            pane.width,
            greaterThanOrEqualTo(600),
            reason: '1280 宽度下工作区列宽应远大于旧 263px',
          );
          expect(
            find.byKey(const Key('editor-right-dock-inspector')),
            findsOneWidget,
          );
          await tester.tap(
            find.byKey(const Key('editor-right-dock-inspector')),
          );
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('editor-agent-chat-panel')), findsNothing);
          await tester.tap(find.byKey(const Key('editor-right-dock-agent')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('editor-agent-chat-panel')),
            findsOneWidget,
          );
        }
        if (size == const Size(1920, 1080)) {
          expect(
            find.byKey(const ValueKey('editor-workspace-pane')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('structure-tree-splitter')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('agent-panel-splitter')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('editor-agent-chat-panel')),
            findsOneWidget,
          );
        }

        final closeKey = size.width >= 700 && size.width < 1040
            ? const Key('editor-agent-close')
            : const Key('editor-agent-toggle');
        await tester.tap(find.byKey(closeKey));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$size $tab 再次关助手');
      }
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('V2 传输条极窄宽度 240–800px 组件级无溢出', (tester) async {
    for (final width in [240.0, 263.0, 300.0, 360.0, 420.0, 800.0]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: width,
              child: const AkTransportBar(
                child: Row(
                  children: [
                    Icon(Icons.play_arrow, size: 18),
                    SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '00:00 / 00:00',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '传输条宽度 $width');
      expect(find.byType(AkTransportBar), findsOneWidget);
    }
  });
}

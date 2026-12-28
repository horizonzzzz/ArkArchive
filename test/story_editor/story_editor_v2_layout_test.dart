import 'dart:async';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/preview_runner/story_preview_service.dart';
import 'package:arknights_story_player/story_editor/story_editor_page.dart';
import 'package:arknights_story_player/app/theme/components/ak_editor_widgets.dart';
import 'package:arknights_story_player/story_editor/shared/agent_session_store.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/editor_storage_fake.dart';
import '../helpers/memory_cache.dart';
import 'shared/test_helpers.dart';

class _FakeRenderer implements PreviewFrameRenderer {
  @override
  Future<Uint8List?> renderFrame(PreviewRenderRequest request) async =>
      Uint8List.fromList([1, 2, 3]);

  @override
  Future<Uint8List?> composeContactSheet({
    required List<PreviewFrame> frames,
    required int width,
    required int height,
  }) async => Uint8List.fromList([7, frames.length]);
}

class _FakeChatAdapter implements ChatModelAdapter {
  _FakeChatAdapter(this.handlers);

  final List<Future<ChatTurnResult> Function(ChatTurnRequest)> handlers;
  int _calls = 0;

  @override
  Future<ModelDiscoveryResult> discoverModels({
    required AiChatConfig config,
    required String apiKey,
    AiCancelToken? cancelToken,
  }) async => const ModelDiscoveryResult();

  @override
  Future<CapabilityProbeResult> probeCapabilities({
    required AiChatConfig config,
    required String apiKey,
    String? modelId,
    AiCancelToken? cancelToken,
  }) async => CapabilityProbeResult(
    baseUrl: config.baseUrl,
    resolvedModel: modelId ?? config.modelId,
    authOk: true,
    toolsOk: true,
    visionOk: false,
    testedAt: DateTime.utc(2026, 1, 1),
  );

  @override
  Future<ChatTurnResult> sendTurn(ChatTurnRequest request) {
    final index = _calls++;
    if (index >= handlers.length) {
      fail('意外的模型调用 #$index');
    }
    return handlers[index](request);
  }
}

ChatTurnResult _turn({
  String text = '',
  List<AgentToolCall> toolCalls = const [],
}) => ChatTurnResult(
  text: text,
  toolCalls: toolCalls,
  usage: const ChatTokenUsage(),
  requestCount: 1,
  modelId: 'fake-model',
);

AgentToolCall _call(String id, String name, Map<String, Object?> args) =>
    AgentToolCall(id: id, name: name, arguments: args);

AgentToolCall _patchDelay(String id, String time, int baseRevision) =>
    _call(id, 'story_patch', {
      'baseRevision': baseRevision,
      'operations': [
        {
          'op': 'update_args',
          'commandRef': 'c2',
          'args': {'time': time},
        },
      ],
    });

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
  ChatModelAdapter? adapter,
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
          chatModelAdapter: adapter,
          agentSessionStore: MemoryAgentSessionStore(),
          previewService: StoryPreviewService(renderer: _FakeRenderer()),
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

String _delayTime(EditorStorageFake storage, String projectId) =>
    storage
        .projects[projectId]!
        .scenes
        .first
        .beats
        .first
        .commands[1]
        .args['time'] ??
    '';

void main() {
  testWidgets('V2 响应式布局矩阵：多分辨率、三工作台与助手开关均无溢出', (tester) async {
    const sizes = [
      Size(1024, 720),
      Size(1280, 720),
      Size(1366, 768),
      Size(1440, 900),
      Size(1920, 1080),
    ];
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

  testWidgets('V2 常规桌面互斥停靠：开助手后舞台列宽不低于 600px', (tester) async {
    for (final width in [1280.0, 1064.0]) {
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
        size: Size(width, 720),
      );
      await tester.tap(find.byKey(const Key('editor-agent-toggle')));
      await tester.pumpAndSettle();
      final pane = tester.getSize(
        find.byKey(const ValueKey('editor-workspace-pane')),
      );
      expect(
        pane.width,
        greaterThanOrEqualTo(600),
        reason: '$width 宽度下工作区列宽应远大于旧 263px',
      );
      // 常规桌面右侧槽位互斥停靠，可切回属性面板。
      expect(
        find.byKey(const Key('editor-right-dock-inspector')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('editor-right-dock-inspector')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('editor-agent-chat-panel')), findsNothing);
      await tester.tap(find.byKey(const Key('editor-right-dock-agent')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('editor-agent-chat-panel')), findsOneWidget);
    }
  });

  testWidgets('V2 传输条极窄宽度 240–800px 无溢出', (tester) async {
    for (final width in [240.0, 263.0, 300.0, 360.0, 420.0, 800.0]) {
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
        size: Size(width, 720),
      );
      expect(tester.takeException(), isNull, reason: '传输条宽度 $width');
      expect(
        find.byType(AkTransportBar),
        findsWidgets,
        reason: '宽度 $width 应渲染传输条',
      );
    }
  });

  testWidgets('V2 统一撤销栈：单步撤回、整轮撤回与运行中撤回自动停止助手', (tester) async {
    final storage = EditorStorageFake();
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    final settings = await _settingsRepository(store);
    final hanging = Completer<ChatTurnResult>();
    final adapter = _FakeChatAdapter([
      (_) async => _turn(
        toolCalls: [
          _patchDelay('call-1', '3', 0),
          _patchDelay('call-2', '4', 1),
        ],
      ),
      (_) async => _turn(text: '已改两次'),
      (_) async => _turn(toolCalls: [_patchDelay('call-3', '6', 4)]),
      (_) async => _turn(text: '已改为 6 秒'),
      (_) => hanging.future,
    ]);
    await _pumpEditor(
      tester,
      storage: storage,
      store: store,
      settings: settings,
      adapter: adapter,
      size: const Size(1280, 720),
    );
    final projectId = storage.projects.keys.first;
    await tester.tap(find.byKey(const Key('editor-agent-toggle')));
    await tester.pumpAndSettle();

    Future<void> send(String text) async {
      await tester.enterText(find.byKey(const Key('agent-chat-input')), text);
      await tester.pump();
      await tester.tap(find.byKey(const Key('agent-chat-send')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
    }

    // 同一轮两次 story_patch：单次撤回只退回最近一笔。
    await send('把等待时间改两次');
    expect(_delayTime(storage, projectId), '4');

    final undoButton = find.byWidgetPredicate(
      (widget) =>
          widget is Tooltip && (widget.message ?? '').startsWith('撤回：AI 修改「'),
    );
    expect(undoButton, findsOneWidget);
    await tester.tap(undoButton);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(_delayTime(storage, projectId), '3');

    // 撤回本轮：一次退回该轮剩余的 AI 修改。
    await tester.tap(find.byKey(const Key('agent-summary-undo-turn')));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(_delayTime(storage, projectId), '2');

    // 再产生一笔 AI 修改，随后开始一个挂起的助手轮次。
    await send('再改成 6 秒');
    expect(_delayTime(storage, projectId), '6');
    await tester.enterText(find.byKey(const Key('agent-chat-input')), '慢慢来');
    await tester.pump();
    await tester.tap(find.byKey(const Key('agent-chat-send')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const Key('agent-chat-stop')), findsOneWidget);

    // 运行中按撤回：自动停止助手并退回上一步。
    await tester.tap(find.byIcon(Icons.undo).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('agent-chat-stop')), findsNothing);
    expect(_delayTime(storage, projectId), '2');

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
}

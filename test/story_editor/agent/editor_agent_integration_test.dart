import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/agent/builtin_agent_controller.dart';
import 'package:arknights_story_player/story_editor/agent/editor_agent_bridge.dart';
import 'package:arknights_story_player/story_editor/agent/agent_chat_panel.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/preview_runner/preview_runner.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:arknights_story_player/story_editor/platform/editor_file_picker.dart';
import 'package:arknights_story_player/story_editor/story_editor_page.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/editor_storage_fake.dart';
import '../../helpers/memory_cache.dart';
import '../shared/test_helpers.dart';

class _RecordingSessionStore extends MemoryAgentSessionStore {
  final List<String> deleted = [];

  @override
  Future<void> deleteForProject(String projectId) async {
    deleted.add(projectId);
    await super.deleteForProject(projectId);
  }
}

class _DelayedSessionStore extends MemoryAgentSessionStore {
  final Completer<void> readStarted = Completer<void>();
  final Completer<void> readGate = Completer<void>();

  @override
  Future<AgentProjectSessionData> read(String projectId) async {
    if (!readStarted.isCompleted) readStarted.complete();
    await readGate.future;
    return super.read(projectId);
  }
}

class _ThrowingSessionStore extends MemoryAgentSessionStore {
  @override
  Future<AgentProjectSessionData> read(String projectId) async {
    throw StateError('simulated session read failure');
  }
}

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

class _FakeAdapter implements ChatModelAdapter {
  _FakeAdapter(this.handlers);

  final List<Future<ChatTurnResult> Function(ChatTurnRequest)> handlers;
  final List<ChatTurnRequest> requests = [];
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
    requests.add(request);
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
Future<void> _pumpFrames(WidgetTester tester, {int count = 6}) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

Future<void> _sendEditorAgentMessage(WidgetTester tester, String text) async {
  await tester.enterText(find.byKey(const Key('agent-chat-input')), text);
  await tester.pump();
  await tester.ensureVisible(find.byKey(const Key('agent-chat-send')));
  await tester.tap(find.byKey(const Key('agent-chat-send')));
  await tester.pumpAndSettle();
}

Future<void> _waitForFinder(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 60 && finder.evaluate().isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
  }
  expect(finder, findsWidgets);
}

Finder _historyKeyPrefix(String prefix) => find.byWidgetPredicate(
  (w) =>
      w.key is ValueKey<String> &&
      (w.key as ValueKey<String>).value.startsWith(prefix),
);

Finder _historyItemByTitle(String title) => find
    .ancestor(
      of: find.text(title),
      matching: _historyKeyPrefix('agent-history-item-'),
    )
    .first;

Future<void> _openHistoryItemMenu(WidgetTester tester, String title) async {
  final item = _historyItemByTitle(title);
  final menu = find.descendant(
    of: item,
    matching: _historyKeyPrefix('agent-history-menu-'),
  );
  await tester.tap(menu);
  await tester.pumpAndSettle();
}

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
  AiSettingsRepository? aiSettings,
  ChatModelAdapter? adapter,
  StoryPreviewService? previewService,
  ImageGenService? imageGen,
  AgentSessionStore? sessions,
  EditorProject? incoming,
  Size size = const Size(1280, 800),
  bool active = true,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: StoryEditorPage(
          storage: storage,
          store: store,
          aiSettingsRepository: aiSettings,
          chatModelAdapter: adapter,
          previewService: previewService,
          imageGenService: imageGen,
          agentSessionStore: sessions,
          incoming: incoming,
          active: active,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  // 等待可选的素材索引/目录加载超时降级，并完成工作副本初始化。
  await tester.pump(const Duration(seconds: 9));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('软删除保留会话，彻底删除一并销毁当前作品会话且不影响其他作品', (tester) async {
    final storage = EditorStorageFake();
    final project = sampleProject(title: '待删除作品')
        .copyWith(updatedAt: DateTime.utc(2026, 2, 1));
    final other = sampleProject(title: '保留作品')
        .copyWith(id: 'b' * 32, updatedAt: DateTime.utc(2025, 1, 1));
    storage.projects[project.id] = project;
    storage.projects[other.id] = other;
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    final sessions = _RecordingSessionStore();
    await sessions.write(
      project.id,
      AgentProjectSessionData(projectId: project.id),
    );
    await sessions.write(
      other.id,
      AgentProjectSessionData(projectId: other.id),
    );

    await _pumpEditor(
      tester,
      storage: storage,
      store: store,
      sessions: sessions,
    );

    // 软删除：会话与临时缓存保留，便于恢复后继续续聊。
    await tester.tap(find.byTooltip('作品操作').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(storage.projects[project.id]!.deletedAt, isNotNull);

    expect(sessions.deleted, isNot(contains(project.id)));
    await sessions.writeTemp(project.id, 'keep.tmp', Uint8List.fromList([1]));
    expect(await sessions.readTemp(project.id, 'keep.tmp'), isNotNull);
    // 彻底删除：一并销毁会话与临时数据，其他作品的会话不受影响。
    await tester.tap(find.text('最近删除（保留 30 天）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('彻底删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('彻底删除').last);
    await tester.pumpAndSettle();

    expect(storage.projects.containsKey(project.id), isFalse);
    expect(sessions.deleted, contains(project.id));
    expect(await sessions.listTemp(project.id), isEmpty);
    expect(await sessions.readTemp(project.id, 'keep.tmp'), isNull);
    expect(sessions.deleted, isNot(contains(other.id)));
    expect(await sessions.read(other.id), isA<AgentProjectSessionData>());
  });

  testWidgets('EditorAgentBridge 完整闭环：快照、补丁、合并/另存/放弃与外部篡改保护', (tester) async {
    final storage = EditorStorageFake();
    final original = sampleProject(title: '原作品');
    storage.projects[original.id] = original;
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    final settings = await _settingsRepository(store);
    final adapter = _FakeAdapter([
      (_) async => _turn(
        toolCalls: [
          _call('call-1', 'story_patch', {
            'baseRevision': 0,
            'operations': [
              {
                'op': 'update_args',
                'commandRef': 'c2',
                'args': {'time': '3'},
              },
            ],
          }),
        ],
      ),
      (_) async => _turn(text: '已把等待时间改为 3 秒'),
    ]);
    final sessions = MemoryAgentSessionStore();
    EditorProject? merged;
    EditorProject? savedAsNew;
    final notices = <String>[];
    final bridge = EditorAgentBridge(
      storage: storage,
      store: store,
      aiSettingsRepository: settings,
      chatModelAdapter: adapter,
      imageGenService: ImageGenService(),
      agentSessionStore: sessions,
      previewService: StoryPreviewService(renderer: _FakeRenderer()),
      activeContextProvider: () => const EditorActiveContext(
        sceneRef: 's1',
        beatRef: 'b1',
        commandRefs: ['c1'],
        playheadTimeMs: 250,
      ),
      onProjectMerged: (project) => merged = project,
      onProjectSavedAsNew: (project) => savedAsNew = project,
      onPlayWorkingCopy: (_) async {},
      onCompareBeforeAfter: (_, _) {},
      onLocateIssue: (_) {},
      onNotice: (message, {isError = false}) => notices.add(message),
    );
    addTearDown(bridge.dispose);

    await bridge.bindProject(original);
    expect(bridge.isReady, isTrue);
    expect(bridge.workingCopyName, contains('工作副本'));
    expect(bridge.isChatConfigured, isTrue);
    expect(bridge.activeContext!.sceneRef, 's1');
    expect(bridge.activeContext!.commandRefs, ['c1']);
    expect(bridge.activeContext!.playheadTimeMs, 250);

    await bridge.sendMessage('把等待时间改成 3 秒', const []);
    expect(adapter.requests, hasLength(2));
    final firstUser = adapter.requests.first.messages.firstWhere(
      (message) => message.role == AgentMessageRole.user,
    );
    expect(firstUser.text, contains('[当前编辑器上下文]'));
    expect(firstUser.text, contains('sceneRef: s1'));
    expect(firstUser.text, contains('playheadTimeMs: 250'));
    final firstUserView = bridge.messageViews.firstWhere(
      (view) => view.role == AgentChatRole.user,
    );
    expect(firstUserView.body, '把等待时间改成 3 秒');
    expect(firstUserView.body, isNot(contains('[当前编辑器上下文]')));
    expect(
      bridge
          .workspace!
          .project
          .scenes
          .first
          .beats
          .first
          .commands[1]
          .args['time'],
      '3',
    );
    expect(bridge.messageViews.length, greaterThanOrEqualTo(3));
    expect(bridge.deliverySummary, isNotNull);
    // 交付正文仅在助手消息中展示一次，摘要卡只保留精简状态与待复核提示。
    final assistantViews = bridge.messageViews.where(
      (view) => view.role == AgentChatRole.assistant,
    );
    expect(
      assistantViews.any((view) => view.body.contains('已把等待时间改为 3 秒')),
      isTrue,
    );
    expect(bridge.deliverySummary!.manualReviewNote, contains('画面待人工复核'));
    expect(
      bridge.deliverySummary!.manualReviewNote,
      isNot(contains('视觉检查尚未人工复核')),
    );
    expect(
      bridge.deliverySummary!.manualReviewNote,
      contains('已完成 1 批次修改（当前 v1）'),
    );
    expect(
      bridge.deliverySummary!.manualReviewNote,
      isNot(contains('已把等待时间改为 3 秒')),
    );

    // 原作品被外部篡改：阻止静默覆盖。
    storage.projects[original.id] = original.copyWith(title: '外部修改');
    await bridge.mergeBackToOriginal();
    expect(storage.projects[original.id]!.title, '外部修改');
    expect(bridge.lastActionMessage, isNotNull);
    expect(merged, isNull);

    // 另存为新作品：不覆盖原作品，产出新作品并回调。
    await bridge.saveAsNewProject();
    expect(savedAsNew, isNotNull);
    expect(savedAsNew!.id, isNot(original.id));
    expect(storage.projects.containsKey(savedAsNew!.id), isTrue);
    expect(storage.projects[original.id]!.title, '外部修改');

    // 放弃副本：停止运行、清理临时状态，原作品保持不变。
    final beforeDiscard = storage.projects[original.id]!.title;
    await bridge.discardCopy();
    expect(bridge.controller!.state, BuiltinAgentRunState.stopped);
    expect(storage.projects[original.id]!.title, beforeDiscard);
    expect(bridge.lastActionMessage, contains('放弃工作副本'));

    // 正常合并：同步回编辑器并在回调中交付最新作品。
    final fresh = sampleProject(title: '干净原作品').copyWith(id: 'c' * 32);
    storage.projects[fresh.id] = fresh;
    final adapter2 = _FakeAdapter([
      (_) async => _turn(
        toolCalls: [
          _call('call-1', 'story_patch', {
            'baseRevision': 0,
            'operations': [
              {
                'op': 'update_args',
                'commandRef': 'c2',
                'args': {'time': '4'},
              },
            ],
          }),
        ],
      ),
      (_) async => _turn(text: '完成'),
    ]);
    final bridge2 = EditorAgentBridge(
      storage: storage,
      store: store,
      aiSettingsRepository: settings,
      chatModelAdapter: adapter2,
      imageGenService: ImageGenService(),
      agentSessionStore: sessions,
      previewService: StoryPreviewService(renderer: _FakeRenderer()),
      activeContextProvider: () => const EditorActiveContext(),
      onProjectMerged: (project) => merged = project,
      onProjectSavedAsNew: (_) {},
      onPlayWorkingCopy: (_) async {},
      onCompareBeforeAfter: (_, _) {},
      onLocateIssue: (_) {},
      onNotice: (_, {isError = false}) {},
    );
    addTearDown(bridge2.dispose);
    await bridge2.bindProject(fresh);
    await bridge2.sendMessage('改成 4 秒', const []);
    await bridge2.mergeBackToOriginal();
    expect(merged, isNotNull);
    expect(merged!.id, fresh.id);
    expect(
      storage
          .projects[fresh.id]!
          .scenes
          .first
          .beats
          .first
          .commands[1]
          .args['time'],
      '4',
    );
    expect(bridge2.lastActionIsError, isFalse);
  });

  testWidgets('宽屏并排显示剧情助手与工作区，窄屏全宽切换并可关闭', (tester) async {
    final storage = EditorStorageFake();
    final project = sampleProject(title: '布局作品');
    storage.projects[project.id] = project;
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    final settings = await _settingsRepository(store);

    await _pumpEditor(
      tester,
      storage: storage,
      store: store,
      aiSettings: settings,
      sessions: MemoryAgentSessionStore(),
      incoming: project,
      size: const Size(1280, 800),
    );
    expect(find.byKey(const Key('editor-agent-chat-panel')), findsNothing);

    await tester.tap(find.byKey(const Key('editor-agent-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('editor-agent-chat-panel')), findsOneWidget);
    // 宽屏下原工作区仍保留在页面中并排显示。
    expect(find.byKey(const Key('editor-agent-close')), findsOneWidget);

    await tester.tap(find.byKey(const Key('editor-agent-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('editor-agent-chat-panel')), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await _pumpEditor(
      tester,
      storage: storage,
      store: store,
      aiSettings: settings,
      sessions: MemoryAgentSessionStore(),
      incoming: project,
      size: const Size(390, 800),
    );
    await tester.tap(find.byKey(const Key('editor-agent-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('editor-agent-chat-panel')), findsOneWidget);
    expect(find.text('未配置对话模型'), findsNothing);

    // 再次点击顶栏开关切回工作区。
    await tester.tap(find.byKey(const Key('editor-agent-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('editor-agent-chat-panel')), findsNothing);
  });

  test('发送与补丁前同步未提交输入，手改触发冲突保护且不被覆盖', () async {
    final storage = EditorStorageFake();
    final original = sampleProject(title: '未提交输入作品');
    storage.projects[original.id] = original;
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    final settings = await _settingsRepository(store);
    final adapter = _FakeAdapter([
      (_) async => _turn(
        toolCalls: [
          _call('call-1', 'story_patch', {
            'baseRevision': 0,
            'operations': [
              {
                'op': 'update_args',
                'commandRef': 'c2',
                'args': {'time': '9'},
              },
            ],
          }),
        ],
      ),
      (_) async => _turn(text: '发现用户手改，先读取最新版本'),
    ]);
    late EditorAgentBridge bridge;
    var commitCalls = 0;
    var livePatches = 0;
    bridge = EditorAgentBridge(
      storage: storage,
      store: store,
      aiSettingsRepository: settings,
      chatModelAdapter: adapter,
      imageGenService: ImageGenService(),
      agentSessionStore: MemoryAgentSessionStore(),
      previewService: StoryPreviewService(renderer: _FakeRenderer()),
      activeContextProvider: () => const EditorActiveContext(),
      onProjectMerged: (_) {},
      onProjectSavedAsNew: (_) {},
      onPlayWorkingCopy: (_) async {},
      onCompareBeforeAfter: (_, _) {},
      onLocateIssue: (_) {},
      onNotice: (_, {isError = false}) {},
      onBeforePatchApply: () {
        commitCalls++;
        final workspace = bridge.workspace!;
        workspace.syncExternalProject(
          workspace.project.copyWith(title: '未失焦手改$commitCalls'),
          bumpRevision: true,
        );
      },
      onLivePatchApplied:
          (
            next, {
            required turnId,
            required summary,
            required affectedBeatRefs,
          }) {
            livePatches++;
          },
    );
    addTearDown(bridge.dispose);
    await bridge.bindProject(original);

    await bridge.sendMessage('把等待时间改为 9 秒', const []);

    // 发送前同步一次，补丁落盘前再同步一次；后一次让步版本号领先于 baseRevision。
    expect(commitCalls, 2);
    expect(bridge.workspace!.project.title, '未失焦手改2');
    expect(
      bridge
          .workspace!
          .project
          .scenes
          .first
          .beats
          .first
          .commands[1]
          .args['time'],
      '2',
    );
    expect(livePatches, 0);
    final toolMessages = adapter.requests.last.messages.where(
      (message) => message.role == AgentMessageRole.tool,
    );
    expect(toolMessages.last.text, contains('REVISION_CONFLICT'));
  });

  testWidgets('V2 集成：实时直改、手动同步无假冲突、附件透传与官方素材注入', (tester) async {
    final storage = EditorStorageFake();
    final original = sampleProject(title: 'V2 作品');
    storage.projects[original.id] = original;
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    final settings = await _settingsRepository(store);
    final adapter = _FakeAdapter([
      (_) async => _turn(
        toolCalls: [
          _call('call-1', 'story_patch', {
            'baseRevision': 0,
            'operations': [
              {
                'op': 'update_args',
                'commandRef': 'c2',
                'args': {'time': '3'},
              },
            ],
          }),
        ],
      ),
      (_) async => _turn(text: '已改为 3 秒'),
      (_) async => _turn(
        toolCalls: [
          _call('call-2', 'story_patch', {
            'baseRevision': 2,
            'operations': [
              {
                'op': 'update_args',
                'commandRef': 'c2',
                'args': {'time': '5'},
              },
            ],
          }),
        ],
      ),
      (_) async => _turn(text: '已改为 5 秒'),
    ]);
    final index = EditorMaterialIndex(
      data: const EditorMaterialIndexData(
        backgrounds: {
          'bg_official_test': MaterialMetadata(label: '官方测试背景', scriptCount: 1),
        },
      ),
    );
    final catalog = MediaCatalog(
      variables: const {},
      characters: const {},
      backgroundPpu: const {'bg_corridor': 1.0, 'bg_official_test': 1.0},
    );
    final notices = <String>[];
    EditorProject? liveProject;
    String? liveTurnId;
    String? liveSummary;
    List<String> affected = const [];
    var liveCount = 0;
    final bridge = EditorAgentBridge(
      storage: storage,
      store: store,
      aiSettingsRepository: settings,
      chatModelAdapter: adapter,
      imageGenService: ImageGenService(),
      agentSessionStore: MemoryAgentSessionStore(),
      previewService: StoryPreviewService(renderer: _FakeRenderer()),
      activeContextProvider: () => const EditorActiveContext(),
      materialIndexProvider: () async => index,
      catalogProvider: () async => catalog,
      onProjectMerged: (_) {},
      onProjectSavedAsNew: (_) {},
      onPlayWorkingCopy: (_) async {},
      onCompareBeforeAfter: (_, _) {},
      onLocateIssue: (_) {},
      onNotice: (message, {isError = false}) => notices.add(message),
      onLivePatchApplied:
          (
            next, {
            required turnId,
            required summary,
            required affectedBeatRefs,
          }) {
            liveCount++;
            liveProject = next;
            liveTurnId = turnId;
            liveSummary = summary;
            affected = affectedBeatRefs;
          },
    );
    addTearDown(bridge.dispose);
    await bridge.bindProject(original);
    expect(bridge.isReady, isTrue);

    // 官方素材索引与目录已注入工作区，不阻断编辑器打开。
    final search = await bridge.workspace!.assetSearch(keyword: '官方测试背景');
    expect(
      search.items.any(
        (item) => item.source == 'official' && item.name.contains('官方测试背景'),
      ),
      isTrue,
    );

    // 附件透传：用途映射、工作区登记、发送后清空草案。
    await bridge.sendMessage('参考附件把等待时间改为 3 秒', [
      AgentAttachmentDraft(
        id: 'att-1',
        fileName: 'note.txt',
        sizeBytes: 4,
        mimeType: 'text/plain',
        bytes: Uint8List.fromList([1, 2, 3, 4]),
        usages: const {AttachmentUsage.addToProject},
      ),
      AgentAttachmentDraft(
        id: 'att-2',
        fileName: 'ref.txt',
        sizeBytes: 2,
        mimeType: 'text/plain',
        bytes: Uint8List.fromList([5, 6]),
      ),
    ]);
    expect(adapter.requests, hasLength(2));
    final userText = adapter.requests.first.messages
        .firstWhere((message) => message.role == AgentMessageRole.user)
        .text;
    expect(userText, contains('id=att-1'));
    expect(userText, contains('usages=projectAsset'));
    expect(userText, contains('id=att-2'));
    expect(userText, contains('usages=understand'));
    final attachmentUserView = bridge.messageViews.firstWhere(
      (view) => view.role == AgentChatRole.user,
    );
    expect(attachmentUserView.body, '参考附件把等待时间改为 3 秒');
    expect(attachmentUserView.body, isNot(contains('[用户附件]')));
    expect(attachmentUserView.body, isNot(contains('id=att-1')));
    expect(attachmentUserView.attachments, hasLength(2));
    expect(attachmentUserView.attachments.first.fileName, 'note.txt');
    expect(
      bridge.workspace!.attachments.any((item) => item.ref == 'att-1'),
      isTrue,
    );
    expect(bridge.draftAttachments, isEmpty);

    // 实时直改：回调拿到最新作品、受影响分镜与轮次摘要。
    expect(liveCount, 1);
    expect(liveProject, isNotNull);
    expect(liveProject!.scenes.first.beats.first.commands[1].args['time'], '3');
    expect(liveTurnId, isNotEmpty);
    expect(liveSummary, isNotEmpty);
    expect(affected, isNotEmpty);
    expect(bridge.highlightedBeatRefs, isNotEmpty);
    expect(bridge.turnSummary, isNotNull);
    expect(bridge.hasRollbackSnapshot, isTrue);
    expect(
      bridge.messageViews.where((view) => view.activityGroup != null),
      isNotEmpty,
    );
    expect(
      bridge.messageViews.every((view) => !view.body.startsWith('工具：')),
      isTrue,
    );

    // 手动修改通过 syncManualProject 对齐，后续 AI 写入不报假冲突且保留手动内容。
    final manual = bridge.workspace!.project.copyWith(title: '手动改名');
    bridge.syncManualProject(manual);
    expect(bridge.workspace!.project.title, '手动改名');
    await bridge.sendMessage('继续改为 5 秒', const []);
    expect(adapter.requests, hasLength(4));
    expect(bridge.workspace!.project.title, '手动改名');
    expect(
      bridge
          .workspace!
          .project
          .scenes
          .first
          .beats
          .first
          .commands[1]
          .args['time'],
      '5',
    );
    expect(
      notices.where((text) => text.contains('冲突') || text.contains('外部修改')),
      isEmpty,
    );
    expect(liveCount, 2);
  });

  testWidgets('前后对比弹窗展示实时直改与撤回说明', (tester) async {
    final storage = EditorStorageFake();
    final project = sampleProject(title: '对比作品');
    storage.projects[project.id] = project;
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    final settings = await _settingsRepository(store);
    final adapter = _FakeAdapter([
      (_) async => _turn(
        toolCalls: [
          _call('call-1', 'story_patch', {
            'baseRevision': 0,
            'operations': [
              {
                'op': 'update_args',
                'commandRef': 'c2',
                'args': {'time': '3'},
              },
            ],
          }),
        ],
      ),
      (_) async => _turn(text: '已改为 3 秒'),
    ]);

    await _pumpEditor(
      tester,
      storage: storage,
      store: store,
      aiSettings: settings,
      previewService: StoryPreviewService(renderer: _FakeRenderer()),
      adapter: adapter,
      sessions: MemoryAgentSessionStore(),
      incoming: project,
    );
    await tester.tap(find.byKey(const Key('editor-agent-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('还没有对话'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('agent-chat-input')), '改成 3 秒');
    await tester.pump();
    await tester.ensureVisible(find.byKey(const Key('agent-chat-send')));
    await tester.tap(find.byKey(const Key('agent-chat-send')));
    await tester.pumpAndSettle();
    expect(adapter.requests, isNotEmpty);
    for (
      var i = 0;
      i < 50 && find.byKey(const Key('agent-turn-summary')).evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
    }
    expect(adapter.requests, hasLength(2));
    expect(find.byKey(const Key('agent-turn-summary')), findsOneWidget);
    expect(find.byKey(const Key('agent-summary-play')), findsOneWidget);
    expect(find.byKey(const Key('agent-summary-undo-turn')), findsOneWidget);
    expect(find.byKey(const Key('agent-summary-locate')), findsNothing);
    expect(find.byKey(const Key('agent-summary-more')), findsNothing);

    await tester.tap(find.byKey(const Key('agent-summary-dismiss')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('agent-turn-summary')), findsNothing);
  });

  test('桥接层：旧会话剥离、快捷思考强度持久化与生图卡片生命周期', () async {
    final previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previousHttpOverrides);
    final storage = EditorStorageFake();
    final project = sampleProject(title: '桥接增强作品');
    storage.projects[project.id] = project;
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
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
            modelProfiles: {
              'fake-model': AiModelProfile(
                modelId: 'fake-model',
                supportsThinking: true,
                reasoningEfforts: ['low', 'high'],
                reasoningEffort: 'low',
              ),
            },
          ),
        ],
      ),
      newApiKey: 'chat-key',
    );
    final sessions = MemoryAgentSessionStore();
    final legacySummary = AgentConversationSummary(
      id: 'conv_legacy_meta',
      title: '旧版消息正文',
      createdAt: DateTime.utc(2026, 1, 1),
      updatedAt: DateTime.utc(2026, 1, 1),
      messageCount: 1,
      turnCount: 1,
    );
    await sessions.writeConversation(
      project.id,
      AgentConversationData(
        conversationId: legacySummary.id,
        summary: legacySummary,
        messages: [
          AgentChatMessage.user(
            '[当前编辑器上下文]\nsceneRef: s1\nbeatRef: b1\nplayheadTimeMs: 0\n旧版消息正文\n[用户附件]\n- id=att-old name=a.png mime=image/png size=12 usages=understand\n附件用途说明：仅供理解',
            displayKind: AgentMessageDisplayKind.userPrompt,
          ).toJson(),
        ],
      ),
    );
    await sessions.write(
      project.id,
      AgentProjectSessionData(
        projectId: project.id,
        activeConversationId: legacySummary.id,
        conversations: [legacySummary],
      ),
    );
    final pngBytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
    );
    var generationCalls = 0;
    var downloadAttempts = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final imageBaseUrl = 'http://127.0.0.1:${server.port}/v1';
    server.listen((request) async {
      await request.drain<void>();
      if (request.uri.path.endsWith('/images/generations')) {
        generationCalls++;
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'data': [
              {'url': 'http://127.0.0.1:${server.port}/out.png'},
            ],
          }),
        );
        await request.response.close();
        return;
      }
      if (request.uri.path == '/out.png') {
        downloadAttempts++;
        if (downloadAttempts == 1) {
          request.response.statusCode = 502;
          request.response.write('temporary error');
        } else {
          request.response.headers.contentType = ContentType('image', 'png');
          request.response.add(pngBytes);
        }
        await request.response.close();
        return;
      }
      request.response.statusCode = 404;
      await request.response.close();
    });
    await repo.saveImageConfig(
      AiImageConfig(
        enabled: true,
        baseUrl: imageBaseUrl,
        modelId: 'gpt-image-1',
        allowLanHttp: true,
      ),
      newApiKey: 'img-key',
    );
    final imageGen = ImageGenService(
      requestTimeout: const Duration(seconds: 5),
      downloadTimeout: const Duration(seconds: 5),
    );
    final adapter = _FakeAdapter([
      (_) async => _turn(
        toolCalls: [
          _call('call-img', 'image_propose', {
            'targetBeatRef': 'b1',
            'prompt': '雨夜站台背景',
            'usage': 'background',
          }),
        ],
      ),
      (_) async => _turn(text: '已收到失败详情，建议稍后重试下载。'),
      (_) async => _turn(text: '已采用背景素材。'),
    ]);
    final bridge = EditorAgentBridge(
      storage: storage,
      store: store,
      aiSettingsRepository: repo,
      chatModelAdapter: adapter,
      imageGenService: imageGen,
      agentSessionStore: sessions,
      previewService: StoryPreviewService(renderer: _FakeRenderer()),
      activeContextProvider: () => const EditorActiveContext(),
      onProjectMerged: (_) {},
      onProjectSavedAsNew: (_) {},
      onPlayWorkingCopy: (_) async {},
      onCompareBeforeAfter: (_, _) {},
      onLocateIssue: (_) {},
      onNotice: (_, {isError = false}) {},
    );
    addTearDown(bridge.dispose);

    await bridge.bindProject(project);
    // 旧会话展示层剥离内部上下文与附件尾注，但不改写持久化消息。
    final legacyView = bridge.messageViews.firstWhere(
      (view) => view.role == AgentChatRole.user,
    );
    expect(legacyView.body, '旧版消息正文');
    expect(bridge.controller!.messages.first.text, contains('[当前编辑器上下文]'));

    // 对话输入区思考强度快捷切换会持久化并保留密钥。
    expect(bridge.activeModelReasoningEfforts, ['low', 'high']);
    expect(bridge.activeModelReasoningEffort, 'low');
    await bridge.setActiveModelReasoningEffort('high');
    expect(bridge.activeModelReasoningEffort, 'high');
    expect(repo.current.chat.activeModelProfile!.reasoningEffort, 'high');
    expect(await repo.readChatApiKey(), 'chat-key');

    // 生图流程：下载失败保留卡片 -> 重试下载仅拉取图片 -> 采用到分镜清卡片。
    await bridge.sendMessage('帮我画一张雨夜站台背景', const []);
    expect(bridge.controller!.activeImageProposal, isNotNull);
    expect(
      bridge.controller!.activeImageProposal!.status,
      ImageProposalStatus.pending,
    );
    final proposalViewPending = bridge.messageViews.firstWhere(
      (view) => view.proposal != null,
    );
    expect(proposalViewPending.proposal!.status, ImageProposalStatus.pending);

    final proposal = bridge.controller!.pendingImageProposal!;
    await bridge.controller!.confirmPendingProposal(
      confirmationFingerprint: proposal.confirmationFingerprint,
      requestId: proposal.proposalId,
      continueRun: true,
    );
    expect(
      generationCalls,
      1,
      reason: bridge.controller!.lastImageGenResult?.failure?.sanitizedMessage,
    );
    expect(
      downloadAttempts,
      1,
      reason: bridge.controller!.lastImageGenResult?.failure?.sanitizedMessage,
    );
    expect(
      bridge.controller!.activeImageProposal?.status,
      ImageProposalStatus.downloadFailed,
    );
    final failedView = bridge.messageViews.firstWhere(
      (view) => view.proposal != null,
    );
    expect(failedView.proposal!.status, ImageProposalStatus.downloadFailed);
    expect(failedView.proposalFailure, isNotNull);

    // 取消入口不撤销写租约。
    bridge.proposalActions.onCancel?.call();
    expect(bridge.controller!.session!.canWrite, isTrue);

    // 重试下载只触发图片 GET，不重复调用 /images/generations。
    bridge.proposalActions.onRetryDownload?.call();
    for (
      var i = 0;
      i < 40 &&
          bridge.controller!.activeImageProposal?.status !=
              ImageProposalStatus.completed;
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(generationCalls, 1);
    expect(downloadAttempts, 2);
    final completedView = bridge.messageViews.firstWhere(
      (view) => view.proposal != null,
    );
    expect(completedView.proposalImages, hasLength(1));

    // 采用后清空 activeImageProposal 并把素材导入工作区。
    bridge.proposalActions.onApplyToBeat?.call(
      completedView.proposalImages.first,
    );
    for (
      var i = 0;
      i < 40 && bridge.controller!.activeImageProposal != null;
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(bridge.controller!.activeImageProposal, isNull);
    expect(bridge.controller!.session!.canWrite, isTrue);
  });
  test('历史压缩摘要系统消息标为历史压缩而非附件确认', () async {
    final storage = EditorStorageFake();
    final project = sampleProject(title: '历史压缩测试');
    storage.projects[project.id] = project;
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    final settings = await _settingsRepository(store);
    final sessions = MemoryAgentSessionStore();
    final compressSummary = AgentConversationSummary(
      id: 'conv_compress_notice',
      title: '压缩测试',
      createdAt: DateTime.utc(2026, 1, 1),
      updatedAt: DateTime.utc(2026, 1, 1),
      messageCount: 1,
    );
    await sessions.writeConversation(
      project.id,
      AgentConversationData(
        conversationId: compressSummary.id,
        summary: compressSummary,
        messages: [
          AgentChatMessage.system(
            '【历史压缩摘要】已压缩 2 条早期消息。\n'
            '涉及工具：asset_import（只接受本轮登记的附件）、image_propose（生图方案）',
          ).toJson(),
        ],
      ),
    );
    await sessions.write(
      project.id,
      AgentProjectSessionData(
        projectId: project.id,
        activeConversationId: compressSummary.id,
        conversations: [compressSummary],
      ),
    );
    final bridge = EditorAgentBridge(
      storage: storage,
      store: store,
      aiSettingsRepository: settings,
      chatModelAdapter: _FakeAdapter([]),
      imageGenService: ImageGenService(),
      agentSessionStore: sessions,
      previewService: StoryPreviewService(renderer: _FakeRenderer()),
      activeContextProvider: () => const EditorActiveContext(),
      onProjectMerged: (_) {},
      onProjectSavedAsNew: (_) {},
      onPlayWorkingCopy: (_) async {},
      onCompareBeforeAfter: (_, _) {},
      onLocateIssue: (_) {},
      onNotice: (_, {isError = false}) {},
    );
    addTearDown(bridge.dispose);
    await bridge.bindProject(project);
    final activity = bridge.messageViews.firstWhere(
      (view) => view.activityGroup != null,
    );
    expect(activity.activityGroup!.summary, contains('历史压缩'));
    expect(activity.activityGroup!.summary, isNot(contains('附件确认')));
  });

  test('桥接层实时透传流式正文与正在执行的工具步骤', () async {
    final storage = EditorStorageFake();
    final project = sampleProject(title: '实时流测试');
    storage.projects[project.id] = project;
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    final settings = await _settingsRepository(store);
    final firstGate = Completer<void>();
    final bridge = EditorAgentBridge(
      storage: storage,
      store: store,
      aiSettingsRepository: settings,
      chatModelAdapter: _FakeAdapter([
        (request) async {
          request.onPartialText?.call('正在分析分镜');
          await firstGate.future;
          return _turn(
            text: '正在分析分镜。',
            toolCalls: [
              AgentToolCall(
                id: 'live-1',
                name: 'story_read',
                arguments: const {'view': 'outline'},
              ),
            ],
          );
        },
        (_) async => _turn(text: '分析完成'),
      ]),
      imageGenService: ImageGenService(),
      agentSessionStore: MemoryAgentSessionStore(),
      previewService: StoryPreviewService(renderer: _FakeRenderer()),
      activeContextProvider: () => const EditorActiveContext(),
      onProjectMerged: (_) {},
      onProjectSavedAsNew: (_) {},
      onPlayWorkingCopy: (_) async {},
      onCompareBeforeAfter: (_, _) {},
      onLocateIssue: (_) {},
      onNotice: (_, {isError = false}) {},
    );
    addTearDown(bridge.dispose);
    await bridge.bindProject(project);

    final seenStatusLabels = <String>[];
    var sawActiveToolStep = false;
    bridge.addListener(() {
      seenStatusLabels.add(bridge.statusLabel);
      for (final view in bridge.messageViews) {
        final group = view.activityGroup;
        if (group == null) continue;
        if (group.isRunning &&
            group.steps.any(
              (s) =>
                  s.id == 'active-tool' &&
                  s.label == '读取分镜结构' &&
                  s.status == AgentActivityStepStatus.running,
            )) {
          sawActiveToolStep = true;
        }
      }
    });

    final runFuture = bridge.sendMessage('帮我检查分镜', const []);
    await Future<void>.delayed(Duration.zero);
    expect(bridge.isWorking, isTrue);
    expect(bridge.statusLabel, '正在生成回复');
    expect(
      bridge.messageViews.any(
        (v) => v.id == 'streaming-assistant' && v.body == '正在分析分镜',
      ),
      isTrue,
    );

    firstGate.complete();
    await runFuture;

    expect(seenStatusLabels, contains('正在读取分镜结构'));
    expect(sawActiveToolStep, isTrue);

    expect(
      bridge.messageViews.any((v) => v.id == 'streaming-assistant'),
      isFalse,
    );
    expect(
      bridge.messageViews.any(
        (v) => v.role == AgentChatRole.assistant && v.body == '正在分析分镜。',
      ),
      isTrue,
    );
    expect(
      bridge.messageViews.any(
        (v) => v.role == AgentChatRole.assistant && v.body == '分析完成',
      ),
      isTrue,
    );
  });

  test('试播回传 JPEG，仅保留当前轮试播图片，无改动轮次隐藏交付卡', () async {
    final storage = EditorStorageFake();
    final assetBytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
    );
    final asset = EditorAsset.create(
      'bg_test.png',
      assetBytes,
      width: 1,
      height: 1,
    );
    final project = EditorProject(
      id: 'proj_real_preview',
      title: '真实离屏渲染',
      scenes: [
        EditorScene('第一幕', [
          StoryBeat('开场', [
            EditCommand('background', {'image': asset.key}),
            EditCommand('dialogue', {'name': '旁白', 'text': '测试真实出图。'}),
          ]),
        ]),
      ],
      assets: {asset.key: asset},
    );
    storage.projects[project.id] = project;
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    final resources = EditorPreviewResources(store);
    addTearDown(resources.dispose);
    final repo = await _settingsRepository(store);
    final adapter = _FakeAdapter([
      (_) async => _turn(
        toolCalls: [
          AgentToolCall(
            id: 'rp-1',
            name: 'story_patch',
            arguments: const {
              'baseRevision': 0,
              'operations': [
                {
                  'op': 'update_args',
                  'commandRef': 'c2',
                  'args': {'text': '已验证真实渲染。'},
                },
              ],
            },
          ),
        ],
      ),
      (_) async => _turn(text: '已完成渲染验证。'),
    ]);
    adapter.handlers.add((_) async => _turn(text: '这是只读答复。'));
    final sessionStore = MemoryAgentSessionStore();
    final bridge = EditorAgentBridge(
      storage: storage,
      store: store,
      aiSettingsRepository: repo,
      chatModelAdapter: adapter,
      agentSessionStore: sessionStore,
      previewResources: resources,
      activeContextProvider: () => const EditorActiveContext(),
      onProjectMerged: (_) {},
      onProjectSavedAsNew: (_) {},
      onPlayWorkingCopy: (_) async {},
      onCompareBeforeAfter: (_, _) {},
      onLocateIssue: (_) {},
      onNotice: (_, {isError = false}) {},
    );
    addTearDown(bridge.dispose);
    await bridge.bindProject(project);
    await bridge.sendMessage('修改台词并验证画面', [
      AgentAttachmentDraft(
        id: 'att-reference',
        fileName: 'reference.png',
        sizeBytes: assetBytes.length,
        mimeType: 'image/png',
        bytes: assetBytes,
      ),
    ]);

    expect(bridge.deliverySummary?.statusLabel, '通过');
    expect(bridge.turnSummary?.statusLabel, '通过');
    final toolMsg = adapter.requests[1].messages.firstWhere(
      (m) => m.role == AgentMessageRole.tool && m.toolCallId == 'rp-1',
    );
    final decoded = jsonDecode(toolMsg.text) as Map<String, Object?>;
    final preview = decoded['preview'] as Map<String, Object?>;
    expect(preview['framesRenderedWithAssets'], isTrue);
    expect(preview['verdict'], 'passed');
    final frames = preview['frames'] as List<Object?>;
    expect(frames, isNotEmpty);
    expect((frames.first as Map<String, Object?>)['hasPng'], isTrue);
    final feedback = adapter.requests[1].messages.lastWhere(
      (m) => m.role == AgentMessageRole.user && m.text.contains('自动试播结果'),
    );
    expect(feedback.images, isNotEmpty);
    expect(feedback.images.first.mimeType, 'image/jpeg');
    expect(feedback.images.first.bytes.take(3), [0xff, 0xd8, 0xff]);
    final frameId = feedback.images.first.frameId!;
    final conv1 = (await sessionStore.readConversation(
      project.id,
      bridge.activeConversationId!,
    ))!;
    expect(
      conv1.messages
          .map(AgentChatMessage.fromJson)
          .singleWhere(
            (m) => m.displayKind == AgentMessageDisplayKind.previewFeedback,
          )
          .images
          .first
          .mimeType,
      'image/jpeg',
    );

    await bridge.sendMessage('只解释上一轮修改', const []);

    expect(bridge.turnSummary, isNull);
    expect(bridge.deliverySummary, isNull);
    final conv2 = (await sessionStore.readConversation(
      project.id,
      bridge.activeConversationId!,
    ))!;
    for (final messages in [
      adapter.requests.last.messages,
      conv2.messages.map(AgentChatMessage.fromJson),
    ]) {
      final history = messages.singleWhere(
        (m) => m.displayKind == AgentMessageDisplayKind.previewFeedback,
      );
      expect(history.images, isEmpty);
      expect(history.text, contains(frameId));
      expect(history.text, contains('已移除'));
      final original = messages.firstWhere(
        (m) => m.displayKind == AgentMessageDisplayKind.userPrompt,
      );
      expect(original.images.single.bytes, assetBytes);
      expect(original.images.single.mimeType, 'image/png');
    }
  });

  test('底栏模型切换：多供应商候选、持久化切换、思考强度跟随与图片警告', () async {
    final storage = EditorStorageFake();
    final project = sampleProject(title: '模型切换作品');
    storage.projects[project.id] = project;
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    final repo = AiSettingsRepository(
      store: store,
      secretStore: MemoryAiSecretStore(),
    );
    await repo.loadSettings();
    await repo.saveChatConfig(const AiChatConfig(enabled: true));
    await repo.saveChatProvider(
      const AiChatProviderProfile(
        id: 'openai',
        name: 'OpenAI',
        protocol: ChatApiProtocol.openaiCompletions,
        baseUrl: 'https://api.openai.com/v1',
        activeModelId: 'gpt-4.1',
        sortOrder: 2,
        modelProfiles: {
          'gpt-4.1': AiModelProfile(
            modelId: 'gpt-4.1',
            displayName: 'GPT-4.1',
            supportsVision: true,
            supportsThinking: true,
            reasoningEfforts: ['low', 'high'],
            reasoningEffort: 'low',
          ),
          'text-only': AiModelProfile(
            modelId: 'text-only',
            displayName: '纯文本模型',
            supportsVision: false,
            supportsThinking: true,
            reasoningEfforts: ['minimal', 'max'],
            reasoningEffort: 'max',
          ),
        },
      ),
      newApiKey: 'openai-key',
      setActive: true,
    );
    await repo.saveChatProvider(
      const AiChatProviderProfile(
        id: 'anthropic',
        protocol: ChatApiProtocol.anthropicMessages,
        baseUrl: 'https://api.anthropic.com',
        activeModelId: 'claude-sonnet',
        sortOrder: 1,
      ),
    );
    final adapter = _FakeAdapter([(_) async => _turn(text: '收到')]);
    var openedSettings = 0;
    final bridge = EditorAgentBridge(
      storage: storage,
      store: store,
      aiSettingsRepository: repo,
      chatModelAdapter: adapter,
      imageGenService: ImageGenService(),
      agentSessionStore: MemoryAgentSessionStore(),
      previewService: StoryPreviewService(renderer: _FakeRenderer()),
      activeContextProvider: () => const EditorActiveContext(),
      attachmentPicker:
          ({int maxCount = maxAgentAttachmentsPerMessage}) async =>
              PickAgentAttachmentsResult(
                items: [
                  PickedAgentAttachment(
                    name: 'reference.png',
                    bytes: Uint8List.fromList([1, 2, 3]),
                    mimeType: 'image/png',
                  ),
                ],
              ),
      onProjectMerged: (_) {},
      onProjectSavedAsNew: (_) {},
      onPlayWorkingCopy: (_) async {},
      onCompareBeforeAfter: (_, _) {},
      onLocateIssue: (_) {},
      onNotice: (_, {isError = false}) {},
      onOpenAiSettings: () => openedSettings++,
    );
    addTearDown(bridge.dispose);
    await bridge.refreshAiSettings();
    await bridge.bindProject(project);
    expect(bridge.onOpenAiSettings, isNotNull);
    bridge.onOpenAiSettings!.call();
    expect(openedSettings, 1);

    final options = bridge.modelSwitchOptions;
    expect(options.map((option) => option.value).toList(), [
      'anthropic::claude-sonnet',
      'openai::gpt-4.1',
      'openai::text-only',
    ]);
    final anthropicOption = options[0];
    expect(anthropicOption.providerLabel, 'Anthropic');
    expect(anthropicOption.modelLabel, 'claude-sonnet');
    expect(anthropicOption.protocolLabel, 'Anthropic');
    expect(anthropicOption.hasApiKey, isFalse);
    expect(anthropicOption.supportsVision, isTrue);
    final visionOption = options[1];
    expect(visionOption.providerLabel, 'OpenAI');
    expect(visionOption.modelLabel, 'GPT-4.1');
    expect(visionOption.protocolLabel, 'Chat Completions');
    expect(visionOption.hasApiKey, isTrue);
    expect(visionOption.supportsVision, isTrue);
    final textOnlyOption = options[2];
    expect(textOnlyOption.modelLabel, '纯文本模型');
    expect(textOnlyOption.supportsVision, isFalse);
    expect(textOnlyOption.hasApiKey, isTrue);
    expect(bridge.activeModelSwitchValue, 'openai::gpt-4.1');

    await bridge.sendMessage('你好', const []);
    final messageCount = bridge.controller!.messages.length;
    expect(messageCount, greaterThan(0));

    await bridge.addAttachments();
    expect(bridge.draftAttachments, hasLength(1));
    expect(bridge.modelSwitchNotice, isNull);

    await bridge.switchActiveModel(textOnlyOption);
    expect(repo.current.chat.activeProviderId, 'openai');
    expect(repo.current.chat.activeProvider.activeModelId, 'text-only');
    expect(bridge.activeModelSwitchValue, 'openai::text-only');
    expect(bridge.controller!.messages.length, messageCount);
    expect(bridge.activeModelReasoningEfforts, ['minimal', 'max']);
    expect(bridge.activeModelReasoningEffort, 'max');
    expect(bridge.modelSwitchNotice, isNotNull);
    expect(bridge.modelSwitchNotice, contains('不支持图片'));

    await bridge.setActiveModelReasoningEffort('minimal');
    expect(bridge.activeModelReasoningEffort, 'minimal');
    expect(repo.current.chat.activeProviderId, 'openai');

    await bridge.switchActiveModel(anthropicOption);
    expect(repo.current.chat.activeProviderId, 'anthropic');
    expect(repo.current.chat.activeProvider.activeModelId, 'claude-sonnet');
    expect(bridge.activeModelSwitchValue, 'anthropic::claude-sonnet');
    expect(bridge.controller!.messages.length, messageCount);
    expect(bridge.activeModelReasoningEfforts, isEmpty);
    expect(bridge.modelSwitchNotice, isNull);
    expect(await repo.readChatApiKey(), isEmpty);

    await bridge.switchActiveModel(visionOption);
    expect(repo.current.chat.activeProviderId, 'openai');
    expect(repo.current.chat.activeProvider.activeModelId, 'gpt-4.1');
    expect(bridge.activeModelSwitchValue, 'openai::gpt-4.1');
    expect(bridge.controller!.messages.length, messageCount);
    expect(bridge.modelSwitchNotice, isNull);
    expect(await repo.readChatApiKey(), 'openai-key');
  });

  test('运行中调用 switchActiveModel 被忽略', () async {
    final storage = EditorStorageFake();
    final project = sampleProject(title: '运行中切换作品');
    storage.projects[project.id] = project;
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    final repo = AiSettingsRepository(
      store: store,
      secretStore: MemoryAiSecretStore(),
    );
    await repo.loadSettings();
    await repo.saveChatConfig(const AiChatConfig(enabled: true));
    await repo.saveChatProvider(
      const AiChatProviderProfile(
        id: 'openai',
        name: 'OpenAI',
        protocol: ChatApiProtocol.openaiCompletions,
        baseUrl: 'https://api.openai.com/v1',
        activeModelId: 'gpt-4.1',
        modelProfiles: {
          'gpt-4.1': AiModelProfile(modelId: 'gpt-4.1'),
          'gpt-4.1-mini': AiModelProfile(modelId: 'gpt-4.1-mini'),
        },
      ),
      newApiKey: 'openai-key',
      setActive: true,
    );
    final gate = Completer<void>();
    final bridge = EditorAgentBridge(
      storage: storage,
      store: store,
      aiSettingsRepository: repo,
      chatModelAdapter: _FakeAdapter([
        (_) async {
          await gate.future;
          return _turn(text: '完成');
        },
      ]),
      imageGenService: ImageGenService(),
      agentSessionStore: MemoryAgentSessionStore(),
      previewService: StoryPreviewService(renderer: _FakeRenderer()),
      activeContextProvider: () => const EditorActiveContext(),
      onProjectMerged: (_) {},
      onProjectSavedAsNew: (_) {},
      onPlayWorkingCopy: (_) async {},
      onCompareBeforeAfter: (_, _) {},
      onLocateIssue: (_) {},
      onNotice: (_, {isError = false}) {},
    );
    addTearDown(bridge.dispose);
    await bridge.refreshAiSettings();
    await bridge.bindProject(project);
    final target = bridge.modelSwitchOptions.firstWhere(
      (option) => option.modelId == 'gpt-4.1-mini',
    );

    final runFuture = bridge.sendMessage('等我回复', const []);
    await Future<void>.delayed(Duration.zero);
    expect(bridge.isRunning, isTrue);
    await bridge.switchActiveModel(target);
    expect(repo.current.chat.activeProvider.activeModelId, 'gpt-4.1');
    expect(bridge.activeModelSwitchValue, 'openai::gpt-4.1');

    gate.complete();
    await runFuture;
    expect(bridge.isRunning, isFalse);
  });

  testWidgets('bindProject 异步加载窗口内 syncManualProject 不丢失手改', (tester) async {
    final storage = EditorStorageFake();
    final original = sampleProject(title: '原始标题');
    storage.projects[original.id] = original;
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    final settings = await _settingsRepository(store);
    final sessions = _DelayedSessionStore();
    final notices = <String>[];
    final bridge = EditorAgentBridge(
      storage: storage,
      store: store,
      aiSettingsRepository: settings,
      chatModelAdapter: _FakeAdapter(const []),
      imageGenService: ImageGenService(),
      agentSessionStore: sessions,
      previewService: StoryPreviewService(renderer: _FakeRenderer()),
      activeContextProvider: () => const EditorActiveContext(),
      onProjectMerged: (_) {},
      onProjectSavedAsNew: (_) {},
      onPlayWorkingCopy: (_) async {},
      onCompareBeforeAfter: (_, _) {},
      onLocateIssue: (_) {},
      onNotice: (message, {isError = false}) => notices.add(message),
    );
    addTearDown(bridge.dispose);

    final bindFuture = bridge.bindProject(original);
    await sessions.readStarted.future;
    final manual = original.copyWith(title: '加载窗口内手改标题');
    bridge.syncManualProject(manual);
    expect(bridge.workspace, isNull);

    sessions.readGate.complete();
    await bindFuture;
    expect(bridge.workspace, isNotNull);
    expect(bridge.workspace!.project.title, '加载窗口内手改标题');
  });

  test('桥接层多会话 API：状态透出、新建/切换/重命名/删除/清空与过期提示', () async {
    final storage = EditorStorageFake();
    final project = sampleProject(title: '桥接多会话');
    storage.projects[project.id] = project;
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    final settings = await _settingsRepository(store);
    final sessions = MemoryAgentSessionStore();
    final adapter = _FakeAdapter([
      (_) async => const ChatTurnResult(text: '第一段答复', modelId: 'fake'),
      (_) async => const ChatTurnResult(text: '第二段答复', modelId: 'fake'),
    ]);
    final bridge = EditorAgentBridge(
      storage: storage,
      store: store,
      aiSettingsRepository: settings,
      chatModelAdapter: adapter,
      imageGenService: ImageGenService(),
      agentSessionStore: sessions,
      previewService: StoryPreviewService(renderer: _FakeRenderer()),
      activeContextProvider: () => const EditorActiveContext(),
      onProjectMerged: (_) {},
      onProjectSavedAsNew: (_) {},
      onPlayWorkingCopy: (_) async {},
      onCompareBeforeAfter: (_, _) {},
      onLocateIssue: (_) {},
      onNotice: (_, {isError = false}) {},
    );
    addTearDown(bridge.dispose);

    await bridge.bindProject(project);
    expect(bridge.activeConversationId, isNull);
    expect(bridge.activeConversationTitle, '剧情助手');
    expect(bridge.conversationHistoryState.items, isEmpty);
    expect(bridge.conversationHistoryState.maxConversations, 50);

    await bridge.sendMessage('第一段需求', const []);
    final id1 = bridge.activeConversationId!;
    expect(bridge.activeConversationTitle, '第一段需求');
    expect(bridge.conversations, hasLength(1));
    expect(bridge.conversationHistoryState.activeConversationId, id1);

    await bridge.startNewConversation();
    expect(bridge.activeConversationId, isNull);
    expect(bridge.activeConversationTitle, '剧情助手');
    expect(bridge.conversations, hasLength(1));

    await bridge.sendMessage('第二段需求', const []);
    final id2 = bridge.activeConversationId!;
    expect(bridge.conversations, hasLength(2));

    expect(await bridge.renameConversation(id1, '重命名对话一'), isTrue);
    bridge.syncManualProject(project.copyWith(title: '外部改稿'));
    expect(await bridge.switchConversation(id1), isTrue);
    expect(bridge.activeConversationTitle, '重命名对话一');
    expect(bridge.hasStaleProjectRevisionNotice, isTrue);
    bridge.dismissStaleProjectRevisionNotice();
    expect(bridge.hasStaleProjectRevisionNotice, isFalse);

    await bridge.deleteConversation(id1);
    expect(bridge.activeConversationId, id2);
    expect(bridge.conversations, hasLength(1));

    await bridge.clearAllConversations();
    expect(bridge.activeConversationId, isNull);
    expect(bridge.conversations, isEmpty);
    expect(bridge.conversationHistoryState.items, isEmpty);
  });

  testWidgets('顶栏展示对话标题，历史弹窗支持恢复、跨版本提示、重命名、删除与清空', (tester) async {
    final storage = EditorStorageFake();
    final project = sampleProject(title: '多会话作品');
    storage.projects[project.id] = project;
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    final settings = await _settingsRepository(store);
    final adapter = _FakeAdapter([
      (_) async => _turn(text: '第一段历史回复'),
      (_) async => _turn(
        toolCalls: [
          _call('call-1', 'story_patch', {
            'baseRevision': 0,
            'operations': [
              {
                'op': 'update_args',
                'commandRef': 'c2',
                'args': {'time': '5'},
              },
            ],
          }),
        ],
      ),
      (_) async => _turn(text: '已把等待改为 5 秒'),
    ]);

    await _pumpEditor(
      tester,
      storage: storage,
      store: store,
      aiSettings: settings,
      previewService: StoryPreviewService(renderer: _FakeRenderer()),
      adapter: adapter,
      sessions: MemoryAgentSessionStore(),
      incoming: project,
    );
    await tester.tap(find.byKey(const Key('editor-agent-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('剧情助手'), findsWidgets);

    await _sendEditorAgentMessage(tester, '第一段提问');
    await _waitForFinder(tester, find.textContaining('第一段历史回复'));
    expect(find.text('第一段提问'), findsWidgets);

    // 空闲态「新对话」免弹窗且无损保留旧对话。
    await tester.tap(find.byKey(const Key('editor-agent-new')));
    await tester.pumpAndSettle();
    expect(find.text('开始新对话'), findsNothing);
    expect(find.text('第一段提问'), findsNothing);
    expect(find.textContaining('第一段历史回复'), findsNothing);

    await _sendEditorAgentMessage(tester, '第二段提问');
    await _waitForFinder(tester, find.textContaining('已把等待改为 5 秒'));
    expect(find.text('第二段提问'), findsWidgets);

    // 顶栏历史按钮打开独立弹窗并展示两条记录。
    await tester.tap(find.byKey(const Key('editor-agent-history')));
    await tester.pumpAndSettle();
    final dialog = find.byType(AkDialog);
    expect(dialog, findsOneWidget);
    expect(
      find.descendant(of: dialog, matching: find.text('历史对话')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('第一段提问')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('第二段提问')),
      findsOneWidget,
    );

    // 点击历史条目恢复对话，并因作品版本已前进给出跨版本续聊提示。
    await tester.tap(_historyItemByTitle('第一段提问'));
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    expect(find.textContaining('第一段历史回复'), findsOneWidget);
    expect(
      find.byKey(const Key('agent-chat-stale-project-notice')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const Key('agent-chat-stale-project-notice-dismiss')),
    );
    await tester.pump();
    expect(
      find.byKey(const Key('agent-chat-stale-project-notice')),
      findsNothing,
    );

    // 重命名另一条对话。
    await tester.tap(find.byKey(const Key('editor-agent-history')));
    await tester.pumpAndSettle();
    await _openHistoryItemMenu(tester, '第二段提问');
    await tester.tap(find.text('重命名'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('agent-history-rename-input')),
      '改名后的对话',
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('agent-history-rename-confirm')));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: find.byType(AkDialog), matching: find.text('改名后的对话')),
      findsOneWidget,
    );

    // 删除当前对话。
    await _openHistoryItemMenu(tester, '第一段提问');
    await tester.tap(find.text('删除对话'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('agent-history-delete-confirm')));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: find.byType(AkDialog), matching: find.text('第一段提问')),
      findsNothing,
    );

    // 清空全部对话。
    await tester.tap(find.byKey(const Key('agent-history-clear-all')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('agent-history-clear-confirm')));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AkDialog),
        matching: find.text('还没有历史对话'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('agent-history-close')));
    await tester.pumpAndSettle();
  });

  testWidgets('运行时禁用历史和新对话，完成或停止后可恢复，迟到回复不会串入', (tester) async {
    final storage = EditorStorageFake();
    final project = sampleProject(title: '保护作品');
    storage.projects[project.id] = project;
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    final settings = await _settingsRepository(store);
    final gate1 = Completer<ChatTurnResult>();
    final gate2 = Completer<ChatTurnResult>();
    final adapter = _FakeAdapter([(_) => gate1.future, (_) => gate2.future]);

    await _pumpEditor(
      tester,
      storage: storage,
      store: store,
      aiSettings: settings,
      previewService: StoryPreviewService(renderer: _FakeRenderer()),
      adapter: adapter,
      sessions: MemoryAgentSessionStore(),
      incoming: project,
    );
    await tester.tap(find.byKey(const Key('editor-agent-toggle')));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('agent-chat-input')), '慢任务一');
    await tester.pump();
    await tester.ensureVisible(find.byKey(const Key('agent-chat-send')));
    await tester.tap(find.byKey(const Key('agent-chat-send')));
    await _pumpFrames(tester);
    expect(find.text('慢任务一'), findsWidgets);

    final history = find.byKey(const Key('editor-agent-history'));
    final create = find.byKey(const Key('editor-agent-new'));
    void checkActions(bool enabled) {
      for (final finder in [history, create]) {
        expect(tester.widget<AkIconButton>(finder).onPressed != null, enabled);
      }
    }

    checkActions(false);
    gate1.complete(_turn(text: '第一轮已经完成'));
    await tester.pumpAndSettle();
    checkActions(true);
    await tester.tap(create);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('agent-chat-input')), '慢任务二');
    await tester.pump();
    await tester.ensureVisible(find.byKey(const Key('agent-chat-send')));
    await tester.tap(find.byKey(const Key('agent-chat-send')));
    await _pumpFrames(tester);
    checkActions(false);
    await tester.tap(find.byKey(const Key('agent-chat-stop')));
    await tester.pumpAndSettle();
    checkActions(true);
    await tester.tap(history);
    await tester.pumpAndSettle();
    await tester.tap(_historyItemByTitle('慢任务一'));
    await tester.pumpAndSettle();
    gate2.complete(_turn(text: '第二轮迟到回复'));
    await _pumpFrames(tester);
    expect(find.byKey(const Key('agent-history-close')), findsNothing);
    expect(find.textContaining('第一轮已经完成'), findsOneWidget);
    expect(find.textContaining('第二轮迟到回复'), findsNothing);
  });

  test('桥接层：静默累计触发进度同步后渲染进度气泡与前后折叠活动条且不含瞬态提示', () async {
    final storage = EditorStorageFake();
    final project = sampleProject(title: '进度同步渲染');
    storage.projects[project.id] = project;
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    final settings = await _settingsRepository(store);
    final adapter = _FakeAdapter([
      for (var i = 0; i < 12; i++)
        (_) async => _turn(
          toolCalls: [
            _call('silent-$i', 'story_read', {'view': 'outline'}),
          ],
        ),
      (_) async => _turn(
        text: '已完成前半段结构检查，接下来继续核对末尾。',
        toolCalls: [
          _call('progress-tool', 'story_read', {'view': 'outline'}),
        ],
      ),
      (_) async => _turn(text: '全部完成'),
    ]);
    final bridge = EditorAgentBridge(
      storage: storage,
      store: store,
      aiSettingsRepository: settings,
      chatModelAdapter: adapter,
      imageGenService: ImageGenService(),
      agentSessionStore: MemoryAgentSessionStore(),
      previewService: StoryPreviewService(renderer: _FakeRenderer()),
      activeContextProvider: () => const EditorActiveContext(),
      onProjectMerged: (_) {},
      onProjectSavedAsNew: (_) {},
      onPlayWorkingCopy: (_) async {},
      onCompareBeforeAfter: (_, _) {},
      onLocateIssue: (_) {},
      onNotice: (_, {isError = false}) {},
    );
    addTearDown(bridge.dispose);
    await bridge.bindProject(project);

    await bridge.sendMessage('检查结构', const []);

    expect(adapter.requests, hasLength(14));
    expect(adapter.requests[12].messages.last.text, contains('[进度同步提示]'));
    expect(
      adapter.requests[13].messages.any((m) => m.text.contains('[进度同步提示]')),
      isFalse,
    );

    final views = bridge.messageViews;
    expect(views.any((view) => view.body.contains('[进度同步提示]')), isFalse);
    for (final view in views) {
      final group = view.activityGroup;
      if (group == null) continue;
      expect(group.summary, isNot(contains('[进度同步提示]')));
      for (final step in group.steps) {
        expect(step.label, isNot(contains('[进度同步提示]')));
      }
    }

    final progressIndex = views.indexWhere(
      (view) =>
          view.role == AgentChatRole.assistant &&
          view.body == '已完成前半段结构检查，接下来继续核对末尾。',
    );
    expect(progressIndex, greaterThan(0));
    expect(views[progressIndex - 1].activityGroup, isNotNull);
    expect(views[progressIndex + 1].activityGroup, isNotNull);
    expect(
      views.any(
        (view) => view.role == AgentChatRole.assistant && view.body == '全部完成',
      ),
      isTrue,
    );
  });

  test('桥接层：会话存储读取异常时 bindProject 降级为空白会话且手动同步不卡死', () async {
    final storage = EditorStorageFake();
    final project = sampleProject(title: '会话异常降级');
    storage.projects[project.id] = project;
    final store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    final settings = await _settingsRepository(store);
    final bridge = EditorAgentBridge(
      storage: storage,
      store: store,
      aiSettingsRepository: settings,
      chatModelAdapter: _FakeAdapter(const []),
      imageGenService: ImageGenService(),
      agentSessionStore: _ThrowingSessionStore(),
      previewService: StoryPreviewService(renderer: _FakeRenderer()),
      activeContextProvider: () => const EditorActiveContext(),
      onProjectMerged: (_) {},
      onProjectSavedAsNew: (_) {},
      onPlayWorkingCopy: (_) async {},
      onCompareBeforeAfter: (_, _) {},
      onLocateIssue: (_) {},
      onNotice: (_, {isError = false}) {},
    );
    addTearDown(bridge.dispose);

    await bridge.bindProject(project);

    expect(bridge.isReady, isTrue);
    expect(bridge.errorText, contains('读取历史会话失败'));

    final edited = project.copyWith(title: '手动修改后的标题');
    bridge.syncManualProject(edited);
    expect(bridge.workspace?.project.title, '手动修改后的标题');
    expect(bridge.originalProject?.title, '手动修改后的标题');
  });
}

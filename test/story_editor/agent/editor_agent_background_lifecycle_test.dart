import 'dart:async';

import 'package:arknights_story_player/app/theme/components/components.dart';
import 'package:arknights_story_player/story_editor/agent/agent_background_status_bar.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/agent/editor_agent_session_manager.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/preview_runner/preview_runner.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:arknights_story_player/story_editor/story_editor_page.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/editor_storage_fake.dart';
import '../../helpers/memory_cache.dart';
import 'agent_core_test_helpers.dart';

EditorProject _project(
  String id,
  String title, {
  String dialogue = '开场台词。',
  String delayTime = '1',
}) => EditorProject(
  id: id,
  title: title,
  scenes: [
    EditorScene('第一幕', [
      StoryBeat('开场', [
        EditCommand('dialogue', {'name': '阿米娅', 'text': dialogue}),
        EditCommand('delay', {'time': delayTime}),
      ]),
    ]),
  ],
  updatedAt: DateTime.utc(2026, 1, 1),
);

AgentToolCall _patchDelay(String id, String time, int baseRevision) =>
    agentCall(id, 'story_patch', {
      'baseRevision': baseRevision,
      'operations': [
        {
          'op': 'update_args',
          'commandRef': 'c2',
          'args': {'time': time},
        },
      ],
    });

String _delayTimeOf(EditorProject project) =>
    project.scenes.first.beats.first.commands[1].args['time']!;

Future<void> _pumpFrames(
  WidgetTester tester, {
  int count = 8,
  Duration step = const Duration(milliseconds: 80),
}) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() predicate, {
  int maxSteps = 80,
  String reason = '等待条件超时',
}) async {
  for (var i = 0; i < maxSteps && !predicate(); i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(predicate(), isTrue, reason: reason);
}

Future<void> _sendAgentMessage(WidgetTester tester, String text) async {
  final input = find.byKey(const Key('agent-chat-input'));
  await _waitFor(tester, () => input.evaluate().isNotEmpty, reason: '输入框未出现');
  await tester.enterText(input, text);
  await tester.pump(const Duration(milliseconds: 50));
  final send = find.byKey(const Key('agent-chat-send'));
  await tester.ensureVisible(send);
  await tester.tap(send);
  await _pumpFrames(tester, count: 4);
}

ImageGenService _stubImageGen() => ImageGenService(
  clientFactory: () => MockClient((_) async => http.Response('{}', 500)),
);

Future<void> _openEditorAgent(WidgetTester tester) async {
  // 等待可选的素材索引/目录加载超时降级，并完成工作副本初始化。
  await tester.pump(const Duration(seconds: 9));
  await _pumpFrames(tester, count: 6);
  final toggle = find.byKey(const Key('editor-agent-toggle'));
  await _waitFor(tester, () => toggle.evaluate().isNotEmpty, reason: '助手按钮未出现');
  await tester.tap(toggle);
  await _pumpFrames(tester, count: 6);
  await _waitFor(
    tester,
    () => find.byKey(const Key('agent-chat-input')).evaluate().isNotEmpty,
    maxSteps: 120,
    reason: '助手聊天输入框未就绪',
  );
}

void main() {
  tearDown(() {
    AkToast.hide();
  });

  group('后台剧情助手生命周期', () {
    testWidgets('切顶层菜单不断流，切回保留原作品与助手面板并正常交付补丁', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final storage = EditorStorageFake();
      final projectA = _project('a' * 32, '作品 A', delayTime: '1');
      storage.projects[projectA.id] = projectA;
      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      final settings = await createTestSettingsRepository(store);
      final sessions = MemoryAgentSessionStore();
      final handle = EditorAgentHostHandle();
      addTearDown(handle.dispose);

      final requestStarted = Completer<ChatTurnRequest>();
      final gate = Completer<void>();
      ChatTurnRequest? firstRequest;
      final adapter = FakeChatModelAdapter([
        (req) async {
          firstRequest = req;
          if (!requestStarted.isCompleted) requestStarted.complete(req);
          await gate.future;
          return agentTurn(toolCalls: [_patchDelay('call-1', '5', 0)]);
        },
        (_) async => agentTurn(text: '已改为 5 秒'),
      ]);

      final active = ValueNotifier<bool>(true);
      addTearDown(active.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: active,
              builder: (_, isActive, _) => StoryEditorPage(
                storage: storage,
                store: store,
                aiSettingsRepository: settings,
                chatModelAdapter: adapter,
                imageGenService: _stubImageGen(),
                agentSessionStore: sessions,
                previewService: StoryPreviewService(
                  renderer: FakePreviewFrameRenderer(),
                ),
                agentHostHandle: handle,
                incoming: projectA,
                active: isActive,
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester, count: 10);
      await _openEditorAgent(tester);
      await _sendAgentMessage(tester, '把等待改成 5 秒');
      await _waitFor(
        tester,
        () => requestStarted.isCompleted,
        reason: '模型请求未启动',
      );
      expect(firstRequest?.cancelToken?.isCancelled, isFalse);

      // 模拟切走顶层菜单：不中断请求，不重置作品，任务发布到宿主管柄。
      active.value = false;
      await _pumpFrames(tester, count: 6);
      expect(firstRequest?.cancelToken?.isCancelled, isFalse);
      expect(handle.hasRunningTasks, isTrue);
      expect(handle.tasks, hasLength(1));
      expect(handle.tasks.first.projectId, projectA.id);
      expect(handle.tasks.first.state, AgentBackgroundTaskState.running);
      expect(handle.navBadgeCount, 1);

      // 模拟切回创作菜单：保持原作品与展开的助手面板。
      active.value = true;
      await _pumpFrames(tester, count: 6);
      expect(find.byKey(const Key('agent-chat-input')), findsOneWidget);
      expect(find.text('作品 A'), findsWidgets);
      expect(handle.tasks, isEmpty);

      // 放行响应，补丁应正常应用并落盘。
      gate.complete();
      await _waitFor(
        tester,
        () => _delayTimeOf(storage.projects[projectA.id]!) == '5',
        maxSteps: 120,
        reason: '切回后补丁未应用并落盘',
      );
      await _waitFor(
        tester,
        () => find.text('已改为 5 秒').evaluate().isNotEmpty,
        maxSteps: 100,
        reason: '助手最终回复未显示',
      );
      await _pumpFrames(tester, count: 6);
    });

    testWidgets('返回本地作品不断流，目录卡片显示徽标，状态条可一键返回并展开助手', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final storage = EditorStorageFake();
      final projectA = _project('a' * 32, '航行日志', delayTime: '1');
      storage.projects[projectA.id] = projectA;
      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      final settings = await createTestSettingsRepository(store);
      final sessions = MemoryAgentSessionStore();

      final requestStarted = Completer<ChatTurnRequest>();
      final gate = Completer<void>();
      ChatTurnRequest? firstRequest;
      final adapter = FakeChatModelAdapter([
        (req) async {
          firstRequest = req;
          if (!requestStarted.isCompleted) requestStarted.complete(req);
          await gate.future;
          return agentTurn(text: '后台分析完成');
        },
      ]);

      // 不传 agentHostHandle，同时验证内嵌兜底状态条渲染。
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StoryEditorPage(
              storage: storage,
              store: store,
              aiSettingsRepository: settings,
              chatModelAdapter: adapter,
              imageGenService: _stubImageGen(),
              agentSessionStore: sessions,
              previewService: StoryPreviewService(
                renderer: FakePreviewFrameRenderer(),
              ),
              incoming: projectA,
            ),
          ),
        ),
      );
      await _pumpFrames(tester, count: 10);
      await _openEditorAgent(tester);
      await _sendAgentMessage(tester, '帮我检查节奏');
      await _waitFor(tester, () => requestStarted.isCompleted);

      // 返回本地作品目录。
      await tester.tap(find.byTooltip('本地作品'));
      await _pumpFrames(tester, count: 6);
      expect(firstRequest?.cancelToken?.isCancelled, isFalse);
      expect(find.text('我的作品'), findsOneWidget);
      expect(find.text('助手运行中'), findsOneWidget);
      expect(find.byKey(const Key('agent-background-status-bar')), findsOneWidget);

      // 点击状态条返回按钮，回到原作品并自动展开助手面板。
      await tester.tap(find.byKey(Key('agent-bg-return-${projectA.id}')));
      await _pumpFrames(tester, count: 8);
      expect(find.byKey(const Key('agent-chat-input')), findsOneWidget);
      expect(find.text('航行日志'), findsWidgets);
      expect(find.byKey(const Key('agent-background-status-bar')), findsNothing);

      gate.complete();
      await _waitFor(
        tester,
        () => find.text('后台分析完成').evaluate().isNotEmpty,
        maxSteps: 100,
      );
      await _pumpFrames(tester, count: 6);
    });

    testWidgets('切到作品 B 时作品 A 后台运行并落盘，且不串扰作品 B 内容与上下文', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final storage = EditorStorageFake();
      final projectA = _project(
        'a' * 32,
        '作品 A',
        dialogue: '这是甲作品专属台词。',
        delayTime: '1',
      );
      final projectB = _project(
        'b' * 32,
        '作品 B',
        dialogue: '这是乙作品专属台词。',
        delayTime: '2',
      );
      storage.projects[projectA.id] = projectA;
      storage.projects[projectB.id] = projectB;
      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      final settings = await createTestSettingsRepository(store);
      final sessions = MemoryAgentSessionStore();

      final startedA = Completer<void>();
      final gateA = Completer<void>();
      final recordedRequests = <ChatTurnRequest>[];
      final adapter = FakeChatModelAdapter([
        (req) async {
          recordedRequests.add(req);
          if (!startedA.isCompleted) startedA.complete();
          await gateA.future;
          return agentTurn(toolCalls: [_patchDelay('call-a', '9', 0)]);
        },
        (req) async {
          recordedRequests.add(req);
          return agentTurn(text: '甲作品已改为 9 秒');
        },
      ]);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StoryEditorPage(
              storage: storage,
              store: store,
              aiSettingsRepository: settings,
              chatModelAdapter: adapter,
              imageGenService: _stubImageGen(),
              agentSessionStore: sessions,
              previewService: StoryPreviewService(
                renderer: FakePreviewFrameRenderer(),
              ),
              incoming: projectA,
            ),
          ),
        ),
      );
      await _pumpFrames(tester, count: 10);
      await _openEditorAgent(tester);
      await _sendAgentMessage(tester, '把等待改成 9 秒');
      await _waitFor(tester, () => startedA.isCompleted);

      // 返回目录并打开作品 B。
      await tester.tap(find.byTooltip('本地作品'));
      await _pumpFrames(tester, count: 6);
      await tester.tap(find.text('作品 B'));
      await _pumpFrames(tester, count: 8);
      expect(find.text('作品 B'), findsWidgets);
      expect(find.byKey(const Key('agent-background-status-bar')), findsOneWidget);

      // 在作品 B 的指令列表中选中其台词（跳过舞台预览文字），确保不会混入作品 A 请求上下文。
      final lineB = find.textContaining('这是乙作品专属台词');
      if (lineB.evaluate().isNotEmpty) {
        await tester.tap(lineB.last);
        await _pumpFrames(tester, count: 3);
      }

      // 放行作品 A 的后台补丁并等待持久化。
      gateA.complete();
      await _waitFor(
        tester,
        () => _delayTimeOf(storage.projects[projectA.id]!) == '9',
        maxSteps: 120,
        reason: '作品 A 后台补丁未写入 storage',
      );
      await _waitFor(
        tester,
        () => recordedRequests.length >= 2,
        maxSteps: 100,
        reason: '作品 A 第二轮总结请求未发出',
      );

      // 作品 B 的存储与界面不受影响。
      expect(_delayTimeOf(storage.projects[projectB.id]!), '2');
      expect(find.text('作品 B'), findsWidgets);
      expect(
        recordedRequests.every(
          (req) => !req.messages.any((m) => m.text.contains('这是乙作品专属台词')),
        ),
        isTrue,
        reason: '作品 A 的请求上下文不应混入作品 B 内容',
      );
      // 作品 A 完成后状态条应转为完成态，并提示「返回」。
      await _waitFor(
        tester,
        () => find.textContaining('已完成').evaluate().isNotEmpty,
        maxSteps: 100,
        reason: '未看到作品 A 完成通知',
      );
      await _pumpFrames(tester, count: 6);
    });

    testWidgets('软删除运行中作品时提示后台运行并终止任务，避免被后台覆写', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final storage = EditorStorageFake();
      final projectA = _project('a' * 32, '待删除作品', delayTime: '1');
      storage.projects[projectA.id] = projectA;
      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      final settings = await createTestSettingsRepository(store);
      final sessions = MemoryAgentSessionStore();

      final requestStarted = Completer<ChatTurnRequest>();
      final gate = Completer<void>();
      ChatTurnRequest? firstRequest;
      final adapter = FakeChatModelAdapter([
        (req) async {
          firstRequest = req;
          if (!requestStarted.isCompleted) requestStarted.complete(req);
          await gate.future;
          return agentTurn(toolCalls: [_patchDelay('call-del', '8', 0)]);
        },
        (_) async => agentTurn(text: '不应执行'),
      ]);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StoryEditorPage(
              storage: storage,
              store: store,
              aiSettingsRepository: settings,
              chatModelAdapter: adapter,
              imageGenService: _stubImageGen(),
              agentSessionStore: sessions,
              previewService: StoryPreviewService(
                renderer: FakePreviewFrameRenderer(),
              ),
              incoming: projectA,
            ),
          ),
        ),
      );
      await _pumpFrames(tester, count: 10);
      await _openEditorAgent(tester);
      await _sendAgentMessage(tester, '改写等待时间');
      await _waitFor(tester, () => requestStarted.isCompleted);

      // 回到目录并通过操作菜单发起软删除。
      await tester.tap(find.byTooltip('本地作品'));
      await _pumpFrames(tester, count: 6);
      await tester.tap(find.byTooltip('作品操作'));
      await _pumpFrames(tester, count: 4);
      await tester.tap(find.text('删除'));
      await _pumpFrames(tester, count: 4);

      expect(find.textContaining('后台运行'), findsOneWidget);
      await tester.tap(find.text('删除').last);
      await _waitFor(
        tester,
        () => storage.projects[projectA.id]?.deletedAt != null,
        maxSteps: 100,
        reason: '作品未移入最近删除',
      );
      expect(firstRequest?.cancelToken?.isCancelled, isTrue);

      // 即使挂起请求随后结束，也不能覆盖删除标记或修改原作品。
      gate.complete();
      await _pumpFrames(tester, count: 10);
      final saved = storage.projects[projectA.id]!;
      expect(saved.deletedAt, isNotNull);
      expect(_delayTimeOf(saved), '1');
      expect(find.byKey(const Key('agent-background-status-bar')), findsNothing);
    });

    testWidgets('EditorAgentHostHandle 驱动导航角标、全局状态条返回与清除未读提示', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final storage = EditorStorageFake();
      final projectA = _project('a' * 32, '星辰草稿', delayTime: '1');
      storage.projects[projectA.id] = projectA;
      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      final settings = await createTestSettingsRepository(store);
      final sessions = MemoryAgentSessionStore();
      final handle = EditorAgentHostHandle();
      addTearDown(handle.dispose);

      final requestStarted = Completer<void>();
      final gate = Completer<void>();
      final adapter = FakeChatModelAdapter([
        (_) async {
          if (!requestStarted.isCompleted) requestStarted.complete();
          await gate.future;
          return agentTurn(text: '星辰草稿润色完成');
        },
      ]);

      final active = ValueNotifier<bool>(true);
      addTearDown(active.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: Listenable.merge([active, handle]),
              builder: (_, _) => Column(
                children: [
                  Expanded(
                    child: StoryEditorPage(
                      storage: storage,
                      store: store,
                      aiSettingsRepository: settings,
                      chatModelAdapter: adapter,
                      imageGenService: _stubImageGen(),
                      agentSessionStore: sessions,
                      previewService: StoryPreviewService(
                        renderer: FakePreviewFrameRenderer(),
                      ),
                      agentHostHandle: handle,
                      incoming: projectA,
                      active: active.value,
                    ),
                  ),
                  if (handle.tasks.isNotEmpty)
                    AgentBackgroundStatusBar(
                      items: agentBackgroundBarItems(handle.tasks),
                      onReturnToProject: (projectId) {
                        active.value = true;
                        handle.requestOpenProject(projectId);
                      },
                      onStopProject: (projectId) {
                        unawaited(handle.requestStopProject(projectId));
                      },
                      onDismissItem: handle.requestDismissNotice,
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester, count: 10);
      await _openEditorAgent(tester);
      await _sendAgentMessage(tester, '润色第一句');
      await _waitFor(tester, () => requestStarted.isCompleted);

      // 切到外部页面，检查角标计数与全局状态条。
      active.value = false;
      await _pumpFrames(tester, count: 6);
      expect(handle.navBadgeCount, 1);
      expect(find.byKey(const Key('agent-background-status-bar')), findsOneWidget);

      // 后台完成任务后，状态条切为完成态并仍计入未读角标。
      gate.complete();
      await _waitFor(
        tester,
        () =>
            handle.tasks.isNotEmpty &&
            handle.tasks.first.state == AgentBackgroundTaskState.completed,
        maxSteps: 100,
        reason: '未收到后台完成任务状态',
      );
      expect(handle.navBadgeCount, 1);

      // 点击全局状态条返回按钮，触发打开作品并清除未读完成提示。
      await tester.tap(find.byKey(Key('agent-bg-return-${projectA.id}')));
      await _pumpFrames(tester, count: 8);
      expect(active.value, isTrue);
      expect(handle.navBadgeCount, 0);
      expect(find.byKey(const Key('agent-background-status-bar')), findsNothing);
      expect(find.byKey(const Key('agent-chat-input')), findsOneWidget);
      expect(find.text('星辰草稿润色完成'), findsOneWidget);
    });
  });
}

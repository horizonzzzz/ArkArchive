import 'dart:async';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/agent/editor_agent_bridge.dart';
import 'package:arknights_story_player/story_editor/agent/editor_agent_session_manager.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/platform/editor_file_picker.dart';
import 'package:arknights_story_player/story_editor/preview_runner/preview_runner.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../helpers/editor_storage_fake.dart';
import '../../helpers/memory_cache.dart';
import '../shared/test_helpers.dart';
import 'agent_core_test_helpers.dart';

EditorProject _project(String id, String title) =>
    sampleProject(title: title).copyWith(id: id);

Future<void> _waitUntil(
  bool Function() predicate, {
  String reason = '等待条件超时',
}) async {
  for (var i = 0; i < 100; i++) {
    if (predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(predicate(), isTrue, reason: reason);
}

Future<void> _flushMicrotasks() async {
  for (var i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late EditorStorageFake storage;
  late AssetStore store;
  late AiSettingsRepository settings;
  late MemoryAgentSessionStore sessions;

  setUp(() async {
    storage = EditorStorageFake();
    store = AssetStore(cache: MemoryCache());
    addTearDown(store.close);
    settings = await createTestSettingsRepository(store);
    sessions = MemoryAgentSessionStore();
  });

  EditorAgentBridge buildBridge({
    required String projectId,
    required EditorAgentSessionManager manager,
    required ChatModelAdapter adapter,
    AiSettingsRepository? settingsRepository,
    Future<PickAgentAttachmentsResult> Function({int maxCount})?
    attachmentPicker,
    void Function(String message, {bool isError})? onNotice,
    void Function()? onRunStarting,
  }) {
    return EditorAgentBridge(
      storage: storage,
      store: store,
      aiSettingsRepository: settingsRepository ?? settings,
      chatModelAdapter: adapter,
      imageGenService: ImageGenService(
        clientFactory: () => MockClient((_) async => http.Response('{}', 500)),
      ),
      agentSessionStore: sessions,
      previewService: StoryPreviewService(
        renderer: FakePreviewFrameRenderer(),
        catalog: testMediaCatalog(),
      ),
      activeContextProvider: () => const EditorActiveContext(),
      onProjectMerged: (_) {},
      onProjectSavedAsNew: (_) {},
      onPlayWorkingCopy: (_) async {},
      onCompareBeforeAfter: (_, _) {},
      onLocateIssue: (_) {},
      onNotice: onNotice ?? (_, {isError = false}) {},
      materialIndexProvider: () async => EditorMaterialIndex(),
      catalogProvider: () async => testMediaCatalog(),
      attachmentPicker: attachmentPicker,
      canStartNewRun: () => manager.canStartRun(projectId),
      startRunBlockedReason: () => manager.startRunBlockedReason(projectId),
      onRunStarting: onRunStarting,
    );
  }

  group('EditorAgentSessionManager', () {
    test('切换作品时保留运行中会话，切回复用同一 bridge 实例', () async {
      final projectA = _project('a' * 32, '作品 A');
      final projectB = _project('b' * 32, '作品 B');
      storage.projects[projectA.id] = projectA;
      storage.projects[projectB.id] = projectB;

      final gateA = Completer<void>();
      final startedA = Completer<void>();
      final createdIds = <String>[];

      final manager = EditorAgentSessionManager(
        bridgeFactory: (projectId, mgr) {
          createdIds.add(projectId);
          return buildBridge(
            projectId: projectId,
            manager: mgr,
            adapter: FakeChatModelAdapter([
              (_) async {
                if (!startedA.isCompleted) startedA.complete();
                await gateA.future;
                return agentTurn(text: 'A 已完成');
              },
            ]),
          );
        },
      );
      addTearDown(manager.dispose);

      final bridgeA = manager.acquire(projectA);
      await _waitUntil(() => bridgeA.isReady, reason: 'bridgeA 应完成绑定');

      final sendA = bridgeA.sendMessage('运行任务 A', const []);
      await startedA.future;
      expect(bridgeA.isActiveInBackground, isTrue);
      expect(manager.runningCount, 1);

      manager.setFocusedProject(null);
      expect(manager.bridgeFor(projectA.id), same(bridgeA));
      expect(manager.isProjectActive(projectA.id), isTrue);

      final bridgeB = manager.acquire(projectB);
      await _waitUntil(() => bridgeB.isReady, reason: 'bridgeB 应完成绑定');
      expect(manager.bridgeFor(projectA.id), same(bridgeA));

      final reusedA = manager.acquire(projectA);
      expect(reusedA, same(bridgeA));
      expect(createdIds.where((id) => id == projectA.id), hasLength(1));

      gateA.complete();
      await sendA;
      expect(bridgeA.isActiveInBackground, isFalse);
      expect(manager.runningCount, 0);
    });

    test('非运行态空闲会话在失焦或切换作品后被回收', () async {
      final projectA = _project('a' * 32, '空闲 A');
      final projectB = _project('b' * 32, '作品 B');
      storage.projects[projectA.id] = projectA;
      storage.projects[projectB.id] = projectB;

      final manager = EditorAgentSessionManager(
        bridgeFactory: (projectId, mgr) => buildBridge(
          projectId: projectId,
          manager: mgr,
          adapter: FakeChatModelAdapter(const []),
        ),
      );
      addTearDown(manager.dispose);

      final bridgeA = manager.acquire(projectA);
      await _waitUntil(() => bridgeA.isReady);
      expect(manager.bridgeFor(projectA.id), same(bridgeA));

      // 切换到 B 后，空闲的 A 应被回收。
      final bridgeB = manager.acquire(projectB);
      await _waitUntil(() => bridgeB.isReady);
      expect(manager.bridgeFor(projectA.id), isNull);

      // setFocusedProject(null) 后，空闲的 B 也应被回收。
      manager.setFocusedProject(null);
      expect(manager.bridgeFor(projectB.id), isNull);
    });

    test('并发上限拦截第 3 个作品并保留附件草案，停止 1 个后可正常启动', () async {
      final projectA = _project('a' * 32, '作品 A');
      final projectB = _project('b' * 32, '作品 B');
      final projectC = _project('c' * 32, '作品 C');
      storage.projects[projectA.id] = projectA;
      storage.projects[projectB.id] = projectB;
      storage.projects[projectC.id] = projectC;

      final gates = {
        projectA.id: Completer<void>(),
        projectB.id: Completer<void>(),
        projectC.id: Completer<void>(),
      };
      final started = {
        projectA.id: Completer<void>(),
        projectB.id: Completer<void>(),
        projectC.id: Completer<void>(),
      };
      final notices = <String, List<String>>{};
      var runStartingCallsC = 0;

      final manager = EditorAgentSessionManager(
        maxConcurrentRunning: 2,
        bridgeFactory: (projectId, mgr) => buildBridge(
          projectId: projectId,
          manager: mgr,
          onNotice: (message, {isError = false}) {
            notices.putIfAbsent(projectId, () => <String>[]).add(message);
          },
          onRunStarting: projectId == projectC.id
              ? () => runStartingCallsC++
              : null,
          attachmentPicker: projectId == projectC.id
              ? ({int maxCount = 8}) async => PickAgentAttachmentsResult(
                  items: [
                    PickedAgentAttachment(
                      name: 'note.txt',
                      bytes: Uint8List.fromList([1, 2, 3]),
                      mimeType: 'text/plain',
                    ),
                  ],
                )
              : null,
          adapter: FakeChatModelAdapter([
            (_) async {
              final s = started[projectId]!;
              if (!s.isCompleted) s.complete();
              await gates[projectId]!.future;
              return agentTurn(text: 'done $projectId');
            },
          ]),
        ),
      );
      addTearDown(manager.dispose);

      final bridgeA = manager.acquire(projectA);
      await _waitUntil(() => bridgeA.isReady);
      final sendA = bridgeA.sendMessage('A', const []);
      await started[projectA.id]!.future;

      final bridgeB = manager.acquire(projectB);
      await _waitUntil(() => bridgeB.isReady);
      final sendB = bridgeB.sendMessage('B', const []);
      await started[projectB.id]!.future;

      final bridgeC = manager.acquire(projectC);
      await _waitUntil(() => bridgeC.isReady);
      await bridgeC.addAttachments();
      expect(bridgeC.draftAttachments, hasLength(1));
      expect(manager.runningCount, 2);

      // 拦截时不应触发 onRunStarting，不清空附件草案，也不应发送模型请求。
      await bridgeC.sendMessage('C', bridgeC.draftAttachments);
      expect(runStartingCallsC, 0);
      expect(bridgeC.draftAttachments, hasLength(1));
      expect(started[projectC.id]!.isCompleted, isFalse);
      expect(
        notices[projectC.id],
        contains('同时运行的剧情助手已达上限（最多 2 个），请等待或停止其他作品的助手后再试'),
      );

      // 停止 A 后，并发槽位释放，C 可以正常启动。
      await manager.stopAndDispose(projectA.id);
      gates[projectA.id]!.complete();
      await sendA;
      expect(manager.runningCount, 1);

      final sendC = bridgeC.sendMessage('C', const []);
      await started[projectC.id]!.future;
      expect(runStartingCallsC, 1);
      expect(manager.runningCount, 2);

      gates[projectB.id]!.complete();
      gates[projectC.id]!.complete();
      await Future.wait([sendB, sendC]);
    });

    test('后台完成与失败触发通知、微任务回收空闲 bridge，且可通过 dismissNotice 或 syncVisibility 清除', () async {
      final projectA = _project('a' * 32, '完成 A');
      final projectB = _project('b' * 32, '失败 B');
      storage.projects[projectA.id] = projectA;
      storage.projects[projectB.id] = projectB;

      final visibleIds = <String>{};
      final events = <AgentBackgroundTaskInfo>[];
      final gateA = Completer<void>();
      final gateB = Completer<void>();
      final startedA = Completer<void>();
      final startedB = Completer<void>();

      final manager = EditorAgentSessionManager(
        isProjectAgentVisible: visibleIds.contains,
        onBackgroundEvent: events.add,
        bridgeFactory: (projectId, mgr) {
          if (projectId == projectA.id) {
            return buildBridge(
              projectId: projectId,
              manager: mgr,
              adapter: FakeChatModelAdapter([
                (_) async {
                  if (!startedA.isCompleted) startedA.complete();
                  await gateA.future;
                  return agentTurn(text: 'A 后台完成');
                },
              ]),
            );
          }
          return buildBridge(
            projectId: projectId,
            manager: mgr,
            adapter: FakeChatModelAdapter([
              (_) async {
                if (!startedB.isCompleted) startedB.complete();
                await gateB.future;
                throw StateError('模拟后台失败');
              },
            ]),
          );
        },
      );
      addTearDown(manager.dispose);

      final bridgeA = manager.acquire(projectA);
      await _waitUntil(() => bridgeA.isReady);
      final sendA = bridgeA.sendMessage('任务 A', const []);
      await startedA.future;

      final bridgeB = manager.acquire(projectB);
      await _waitUntil(() => bridgeB.isReady);
      final sendB = bridgeB.sendMessage('任务 B', const []);
      await startedB.future;

      // 失焦使两个任务都在后台运行。
      manager.setFocusedProject(null);
      gateA.complete();
      await sendA;
      gateB.complete();
      await sendB;
      await _flushMicrotasks();

      // 非聚焦空闲 bridge 已被微任务安全回收，但终态通知仍保留。
      expect(manager.bridgeFor(projectA.id), isNull);
      expect(manager.bridgeFor(projectB.id), isNull);
      expect(
        events.map((e) => (e.projectId, e.state)),
        containsAll([
          (projectA.id, AgentBackgroundTaskState.completed),
          (projectB.id, AgentBackgroundTaskState.failed),
        ]),
      );

      final tasks = manager.activeTasks();
      expect(tasks, hasLength(2));
      expect(tasks.first.projectId, projectB.id);
      expect(tasks.first.state, AgentBackgroundTaskState.failed);
      expect(tasks.last.projectId, projectA.id);
      expect(tasks.last.state, AgentBackgroundTaskState.completed);

      // dismissNotice 清除 A 的通知。
      manager.dismissNotice(projectA.id);
      expect(manager.taskForProject(projectA.id), isNull);
      expect(manager.activeTasks(), hasLength(1));

      // B 变为可见后调用 syncVisibility 自动清除通知。
      visibleIds.add(projectB.id);
      manager.syncVisibility();
      expect(manager.taskForProject(projectB.id), isNull);
      expect(manager.activeTasks(), isEmpty);
    });

    test('activeTasks 排序优先级：awaitingConfirm > running > failed > completed', () async {
      final pConfirm = _project('1' * 32, '待确认');
      final pRunning = _project('2' * 32, '运行中');
      final pFailed = _project('3' * 32, '已失败');
      final pCompleted = _project('4' * 32, '已完成');
      for (final p in [pConfirm, pRunning, pFailed, pCompleted]) {
        storage.projects[p.id] = p;
      }

      // image_propose 仅在生图服务已配置时才会进入 awaitingImageConfirmation 暂停态。
      final confirmSettings = await createTestSettingsRepository(
        store,
        imageConfig: const AiImageConfig(
          enabled: true,
          baseUrl: agentTestImageBaseUrl,
          modelId: 'gpt-image-1',
        ),
        imageApiKey: 'img-key',
      );

      final gateRunning = Completer<void>();
      final gateFailed = Completer<void>();
      final gateCompleted = Completer<void>();
      final startedRunning = Completer<void>();
      final startedConfirm = Completer<void>();
      final startedFailed = Completer<void>();
      final startedCompleted = Completer<void>();
      final events = <AgentBackgroundTaskInfo>[];

      final manager = EditorAgentSessionManager(
        maxConcurrentRunning: 4,
        onBackgroundEvent: events.add,
        bridgeFactory: (projectId, mgr) {
          if (projectId == pConfirm.id) {
            return buildBridge(
              projectId: projectId,
              manager: mgr,
              settingsRepository: confirmSettings,
              adapter: FakeChatModelAdapter([
                (_) async {
                  if (!startedConfirm.isCompleted) startedConfirm.complete();
                  return agentTurn(
                    toolCalls: [
                      agentCall('call-img', 'image_propose', {
                        'targetBeatRef': 'b1',
                        'prompt': '站台背景',
                        'usage': 'background',
                      }),
                    ],
                  );
                },
              ]),
            );
          }
          if (projectId == pRunning.id) {
            return buildBridge(
              projectId: projectId,
              manager: mgr,
              adapter: FakeChatModelAdapter([
                (_) async {
                  if (!startedRunning.isCompleted) startedRunning.complete();
                  await gateRunning.future;
                  return agentTurn(text: 'done');
                },
              ]),
            );
          }
          if (projectId == pFailed.id) {
            return buildBridge(
              projectId: projectId,
              manager: mgr,
              adapter: FakeChatModelAdapter([
                (_) async {
                  if (!startedFailed.isCompleted) startedFailed.complete();
                  await gateFailed.future;
                  throw StateError('boom');
                },
              ]),
            );
          }
          return buildBridge(
            projectId: projectId,
            manager: mgr,
            adapter: FakeChatModelAdapter([
              (_) async {
                if (!startedCompleted.isCompleted) startedCompleted.complete();
                await gateCompleted.future;
                return agentTurn(text: 'completed');
              },
            ]),
          );
        },
      );
      addTearDown(manager.dispose);

      // 故意让低优先级任务更晚更新，确保排序首先依据状态优先级。
      final bConfirm = manager.acquire(pConfirm);
      await _waitUntil(() => bConfirm.isReady);
      final confirmFuture = bConfirm.sendMessage('画一张图', const []);
      await startedConfirm.future;
      await _waitUntil(
        () =>
            manager.taskForProject(pConfirm.id)?.state ==
            AgentBackgroundTaskState.awaitingConfirm,
      );
      await confirmFuture;

      final bRunning = manager.acquire(pRunning);
      await _waitUntil(() => bRunning.isReady);
      final runningFuture = bRunning.sendMessage('继续运行', const []);
      await startedRunning.future;

      final bFailed = manager.acquire(pFailed);
      await _waitUntil(() => bFailed.isReady);
      final failedFuture = bFailed.sendMessage('触发失败', const []);
      await startedFailed.future;
      manager.setFocusedProject(null);
      gateFailed.complete();
      await failedFuture;

      final bCompleted = manager.acquire(pCompleted);
      await _waitUntil(() => bCompleted.isReady);
      final completedFuture = bCompleted.sendMessage('触发完成', const []);
      await startedCompleted.future;
      manager.setFocusedProject(null);
      gateCompleted.complete();
      await completedFuture;
      await _flushMicrotasks();

      final ordered = manager.activeTasks();
      expect(
        ordered.map((e) => e.state).toList(),
        [
          AgentBackgroundTaskState.awaitingConfirm,
          AgentBackgroundTaskState.running,
          AgentBackgroundTaskState.failed,
          AgentBackgroundTaskState.completed,
        ],
      );
      expect(
        events.any(
          (e) =>
              e.projectId == pConfirm.id &&
              e.state == AgentBackgroundTaskState.awaitingConfirm,
        ),
        isTrue,
      );

      gateRunning.complete();
      await runningFuture;
      await _flushMicrotasks();
    });

    test('stopAndDispose、stopAndDisposeAll 与 updateProjectTitle 正确同步状态', () async {
      final projectA = _project('a' * 32, '原名 A');
      final projectB = _project('b' * 32, '原名 B');
      storage.projects[projectA.id] = projectA;
      storage.projects[projectB.id] = projectB;

      final gateA = Completer<void>();
      final gateB = Completer<void>();
      final startedA = Completer<void>();
      final startedB = Completer<void>();

      final manager = EditorAgentSessionManager(
        bridgeFactory: (projectId, mgr) => buildBridge(
          projectId: projectId,
          manager: mgr,
          adapter: FakeChatModelAdapter([
            (_) async {
              final s = projectId == projectA.id ? startedA : startedB;
              if (!s.isCompleted) s.complete();
              await (projectId == projectA.id ? gateA : gateB).future;
              return agentTurn(text: 'done');
            },
          ]),
        ),
      );
      addTearDown(manager.dispose);

      final bridgeA = manager.acquire(projectA);
      await _waitUntil(() => bridgeA.isReady);
      final sendA = bridgeA.sendMessage('A', const []);
      await startedA.future;

      final bridgeB = manager.acquire(projectB);
      await _waitUntil(() => bridgeB.isReady);
      final sendB = bridgeB.sendMessage('B', const []);
      await startedB.future;

      manager.updateProjectTitle(projectA.id, '新标题 A');
      expect(bridgeA.originalProject!.title, '新标题 A');
      expect(manager.taskForProject(projectA.id)?.projectTitle, '新标题 A');

      // isSameProjectSnapshot 判断引用等价性。
      expect(bridgeA.isSameProjectSnapshot(bridgeA.workspace!.project), isTrue);
      expect(
        bridgeA.isSameProjectSnapshot(projectA.copyWith(title: '新副本')),
        isFalse,
      );

      await manager.stopAndDispose(projectA.id);
      gateA.complete();
      await sendA;
      expect(manager.bridgeFor(projectA.id), isNull);
      expect(manager.runningCount, 1);

      await manager.stopAndDisposeAll();
      gateB.complete();
      await sendB;
      expect(manager.bridgeFor(projectB.id), isNull);
      expect(manager.hasActiveTasks, isFalse);
      expect(manager.activeTasks(), isEmpty);
    });
  });

  group('EditorAgentHostHandle', () {
    test('publishTasks 去重、pendingOpenProjectId 延迟派发与防旧 owner 误解绑', () async {
      final handle = EditorAgentHostHandle();
      var notifyCount = 0;
      handle.addListener(() => notifyCount++);

      final task = AgentBackgroundTaskInfo(
        projectId: 'p1',
        projectTitle: '作品 1',
        state: AgentBackgroundTaskState.running,
        statusLabel: '正在执行',
        activeConversationTitle: '主对话',
        updatedAt: DateTime.utc(2026, 1, 1),
      );
      handle.publishTasks([task], hasRunning: true);
      expect(notifyCount, 1);
      expect(handle.navBadgeCount, 1);
      expect(handle.hasRunningTasks, isTrue);

      // 相同内容不重复通知。
      handle.publishTasks([task], hasRunning: true);
      expect(notifyCount, 1);

      // 未 attach 前暂存请求，attach 后立即派发。
      handle.requestOpenProject('p1');
      final openedByOld = <String>[];
      final openedByNew = <String>[];
      final stoppedByNew = <String>[];
      final dismissedByNew = <String>[];
      var stopAllCalls = 0;

      final oldOwner = Object();
      final newOwner = Object();
      handle.attachHandlers(
        owner: oldOwner,
        onOpenProject: openedByOld.add,
        onStopProject: (_) async {},
        onDismissNotice: (_) {},
        onStopAll: () async {},
      );
      expect(openedByOld, ['p1']);
      handle.attachHandlers(
        owner: newOwner,
        onOpenProject: openedByNew.add,
        onStopProject: (id) async => stoppedByNew.add(id),
        onDismissNotice: dismissedByNew.add,
        onStopAll: () async => stopAllCalls++,
      );
      // 旧 owner 卸载不应误清掉新 owner 已经接管的回调。
      handle.detachHandlers(oldOwner);

      handle.requestOpenProject('p2');
      await handle.requestStopProject('p2');
      handle.requestDismissNotice('p2');
      await handle.requestStopAll();

      expect(openedByNew, ['p2']);
      expect(stoppedByNew, ['p2']);
      expect(dismissedByNew, ['p2']);
      expect(stopAllCalls, 1);

      // 真正的 owner 卸载后不再转发。
      handle.detachHandlers(newOwner);
      handle.requestOpenProject('p3');
      expect(openedByNew, ['p2']);
    });
  });
}

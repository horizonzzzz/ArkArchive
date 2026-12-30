import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/builtin_agent_controller.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/preview_runner/preview_runner.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'agent_core_test_helpers.dart';

void main() {
  group('上下文历史压缩', () {
    test('上下文压缩触发阈值矩阵', () async {
      // 场景：35. 超过 40 条短消息但未达 256K×85% 阈值时不触发压缩
      {
        final env = await openAgentTestEnv();
        await env.seedConversation([
          for (var i = 0; i < 50; i++)
            (i.isEven
                    ? AgentChatMessage.user(
                        '短消息$i',
                        displayKind: AgentMessageDisplayKind.userPrompt,
                      )
                    : AgentChatMessage.assistant(
                        '短回复$i',
                        displayKind: AgentMessageDisplayKind.assistantText,
                      ))
                .toJson(),
        ]);
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(text: '已完成'),
        ]);
        final controller = env.controller(adapter);
        await controller.restoreFromStore();
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('继续');

        expect(controller.contextSummary, isNull);
        expect(controller.compressedMessageCount, 0);
        expect(controller.messages.length, 52);
        expect(
          adapter.requests.single.messages
              .where((message) => message.role == AgentMessageRole.system)
              .length,
          1,
        );
      }
      // 场景：36. 小上下文模型按本地估算达到阈值时触发压缩
      {
        final env = await openAgentTestEnv();
        await env.seedConversation([
          for (var i = 0; i < 20; i++)
            (i.isEven
                    ? AgentChatMessage.user(
                        '历史消息内容用于触发本地上下文估算压缩$i',
                        displayKind: AgentMessageDisplayKind.userPrompt,
                      )
                    : AgentChatMessage.assistant(
                        '历史回复内容用于触发本地上下文估算压缩$i',
                        displayKind: AgentMessageDisplayKind.assistantText,
                      ))
                .toJson(),
        ]);
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(text: '已完成'),
        ]);
        final controller = env.controller(
          adapter,
          settings: testAiSettings(
            modelProfiles: const {
              agentTestModelId: AiModelProfile(
                modelId: agentTestModelId,
                contextWindowTokens: 600,
              ),
            },
          ),
        );
        await controller.restoreFromStore();
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('触发压缩');

        expect(controller.contextSummary, isNotNull);
        expect(controller.compressedMessageCount, greaterThan(0));
        expect(controller.messages.length, 22);
        expect(
          adapter.requests.single.messages.any(
            (message) =>
                message.role == AgentMessageRole.system &&
                message.text.contains('【历史压缩摘要】'),
          ),
          isTrue,
        );
      }
      // 场景：37. 小上下文模型按服务端 promptTokens 触发压缩
      {
        final env = await openAgentTestEnv();
        await env.seedConversation([
          for (var i = 0; i < 11; i++)
            (i.isEven
                    ? AgentChatMessage.user(
                        'a',
                        displayKind: AgentMessageDisplayKind.userPrompt,
                      )
                    : AgentChatMessage.assistant(
                        'b',
                        displayKind: AgentMessageDisplayKind.assistantText,
                      ))
                .toJson(),
        ]);
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            text: '收到',
            usage: const ChatTokenUsage(promptTokens: 5000),
          ),
          (_) async => agentTurn(text: '完成'),
        ]);
        final controller = env.controller(
          adapter,
          settings: testAiSettings(
            modelProfiles: const {
              agentTestModelId: AiModelProfile(
                modelId: agentTestModelId,
                contextWindowTokens: 4000,
              ),
            },
          ),
        );
        await controller.restoreFromStore();
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('第一条');
        expect(controller.contextSummary, isNull);
        expect(controller.compressedMessageCount, 0);

        await controller.sendUserMessage('第二条');
        expect(controller.contextSummary, isNotNull);
        expect(controller.compressedMessageCount, greaterThan(0));
        expect(
          adapter.requests[1].messages.any(
            (message) =>
                message.role == AgentMessageRole.system &&
                message.text.contains('【历史压缩摘要】'),
          ),
          isTrue,
        );
      }
    });

    test('压缩摘要跳过空白助手、过滤非用户提示、不输出空行并对齐工具调用组', () async {
      // 场景：17. compressHistory 跳过空白助手、过滤非用户提示并保留活跃轮次用户发言
      {
        final env = await openAgentTestEnv();
        await env.seedConversation([
          AgentChatMessage.user(
            '真实历史需求',
            displayKind: AgentMessageDisplayKind.userPrompt,
          ).toJson(),
          AgentChatMessage.user(
            '自动试播结果（reportId=old-preview，判定=passed）',
            displayKind: AgentMessageDisplayKind.previewFeedback,
          ).toJson(),
          AgentChatMessage.user(
            '交付前终检未通过，严禁宣称已完成。',
            displayKind: AgentMessageDisplayKind.systemNotice,
          ).toJson(),
          AgentChatMessage.user('旧版真实用户消息').toJson(),
          AgentChatMessage.user('自动试播结果（reportId=legacy-preview）').toJson(),
          AgentChatMessage.assistant(
            '   \n  ',
            displayKind: AgentMessageDisplayKind.assistantText,
          ).toJson(),
          AgentChatMessage.assistant(
            '历史结论',
            displayKind: AgentMessageDisplayKind.assistantText,
          ).toJson(),
          AgentChatMessage.tool(
            toolCallId: 'history-tool-1',
            toolName: 'story_read',
            content: '{}',
            displayKind: AgentMessageDisplayKind.toolInternal,
          ).toJson(),
          AgentChatMessage.tool(
            toolCallId: 'history-tool-2',
            toolName: 'story_read',
            content: '{}',
            displayKind: AgentMessageDisplayKind.toolInternal,
          ).toJson(),
        ]);

        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(text: '当前轮次完成'),
        ]);
        final controller = env.controller(adapter);
        await controller.restoreFromStore();
        controller.attachSession(env.readSession());
        await controller.sendUserMessage('当前活跃轮次需求');

        await controller.compressHistory(keepRecent: 1);

        final summaryText = controller.contextSummary!;
        final lines = summaryText.split('\n');
        expect(lines.first, startsWith('【历史压缩摘要】已压缩 '));
        expect(
          lines.firstWhere((line) => line.startsWith('用户发言：')),
          '用户发言：真实历史需求 | 旧版真实用户消息',
        );
        expect(
          lines.firstWhere((line) => line.startsWith('助手结论：')),
          '助手结论：历史结论',
        );
        expect(
          lines.firstWhere((line) => line.startsWith('涉及工具：')),
          '涉及工具：story_read',
        );
        expect(summaryText, isNot(contains('终检未通过')));
        expect(summaryText, isNot(contains('reportId=')));
        expect(summaryText, isNot(contains('当前活跃轮次需求')));
        expect(controller.messages.length, 11);
        expect(controller.messages.first.text, '真实历史需求');
        expect(controller.messages[9].text, '当前活跃轮次需求');
        expect(controller.messages.last.text, '当前轮次完成');
      }
      // 场景：27. compressHistory 无真实用户发言时不输出空“用户发言：”行
      {
        final env = await openAgentTestEnv();
        await env.seedConversation([
          AgentChatMessage.tool(
            toolCallId: 'compress-tool-1',
            toolName: 'story_read',
            content: '{}',
            displayKind: AgentMessageDisplayKind.toolInternal,
          ).toJson(),
          AgentChatMessage.tool(
            toolCallId: 'compress-tool-2',
            toolName: 'story_patch',
            content: '{}',
            displayKind: AgentMessageDisplayKind.toolInternal,
          ).toJson(),
          AgentChatMessage.assistant(
            '当前保留消息',
            displayKind: AgentMessageDisplayKind.assistantText,
          ).toJson(),
        ]);
        final controller = env.controller(FakeChatModelAdapter([]));
        await controller.restoreFromStore();
        await controller.compressHistory(keepRecent: 1);

        final summaryText = controller.contextSummary!;
        expect(summaryText, startsWith('【历史压缩摘要】已压缩 2 条早期消息。'));
        expect(summaryText, isNot(contains('用户发言：')));
        expect(summaryText, isNot(contains('助手结论：')));
        expect(summaryText, contains('涉及工具：story_read, story_patch'));
        expect(controller.messages.length, 3);
        expect(controller.messages.last.text, '当前保留消息');
      }
      // 场景：32. compressHistory 对齐完整工具调用组并安全处理越界
      {
        final env = await openAgentTestEnv();
        await env.seedConversation([
          AgentChatMessage.user(
            '旧需求',
            displayKind: AgentMessageDisplayKind.userPrompt,
          ).toJson(),
          AgentChatMessage.assistant(
            '',
            toolCalls: [
              AgentToolCall(
                id: 'hist-call-1',
                name: 'story_read',
                arguments: {},
              ),
              AgentToolCall(
                id: 'hist-call-2',
                name: 'story_read',
                arguments: {},
              ),
            ],
          ).toJson(),
          AgentChatMessage.tool(
            toolCallId: 'hist-call-1',
            toolName: 'story_read',
            content: '{}',
            displayKind: AgentMessageDisplayKind.toolInternal,
          ).toJson(),
          AgentChatMessage.tool(
            toolCallId: 'hist-call-2',
            toolName: 'story_read',
            content: '{}',
            displayKind: AgentMessageDisplayKind.toolInternal,
          ).toJson(),
          AgentChatMessage.assistant(
            '最新回复',
            displayKind: AgentMessageDisplayKind.assistantText,
          ).toJson(),
        ]);
        final controller = env.controller(FakeChatModelAdapter([]));
        await controller.restoreFromStore();
        await controller.compressHistory(keepRecent: 2);

        expect(controller.messages.first.role, AgentMessageRole.user);
        final summaryText = controller.contextSummary!;
        expect(summaryText, contains('已压缩 1 条早期消息'));
        expect(summaryText, contains('旧需求'));
        expect(controller.compressedMessageCount, 1);
        expect(controller.messages[1].role, AgentMessageRole.assistant);
        expect(controller.messages[1].toolCalls.length, 2);
        expect(controller.messages[2].toolCallId, 'hist-call-1');
        expect(controller.messages[3].toolCallId, 'hist-call-2');
        expect(controller.messages[4].text, '最新回复');

        final groupEnv = await openAgentTestEnv();
        await groupEnv.seedConversation([
          AgentChatMessage.assistant(
            '',
            toolCalls: [
              AgentToolCall(id: 'only-call', name: 'story_read', arguments: {}),
            ],
          ).toJson(),
          AgentChatMessage.tool(
            toolCallId: 'only-call',
            toolName: 'story_read',
            content: '{}',
            displayKind: AgentMessageDisplayKind.toolInternal,
          ).toJson(),
        ]);
        final groupController = groupEnv.controller(FakeChatModelAdapter([]));
        await groupController.restoreFromStore();
        await groupController.compressHistory(keepRecent: 1);

        expect(groupController.messages.first.role, AgentMessageRole.assistant);
        expect(groupController.messages[1].role, AgentMessageRole.tool);
        expect(groupController.contextSummary, isNull);
        expect(groupController.compressedMessageCount, 0);
      }
    });

    test('压缩保留原文日志与持久化恢复，发往模型不以孤立 tool 开头', () async {
      // 场景：38. 压缩保留完整原文日志并独立持久化摘要，可恢复
      {
        final env = await openAgentTestEnv();
        final seedId = await env.seedConversation([
          for (var i = 0; i < 15; i++)
            (i.isEven
                    ? AgentChatMessage.user(
                        '历史标记$i',
                        displayKind: AgentMessageDisplayKind.userPrompt,
                      )
                    : AgentChatMessage.assistant(
                        '历史回复标记$i',
                        displayKind: AgentMessageDisplayKind.assistantText,
                      ))
                .toJson(),
        ]);
        final controller = env.controller(FakeChatModelAdapter([]));
        await controller.restoreFromStore();
        final before = controller.messages
            .map((message) => jsonEncode(message.toJson()))
            .toList(growable: false);

        await controller.compressHistory(keepRecent: 2);
        final summary = controller.contextSummary!;
        final compressedCount = controller.compressedMessageCount;
        expect(summary, contains('【历史压缩摘要】已压缩 13 条早期消息。'));
        expect(summary, contains('历史标记0'));
        expect(compressedCount, 13);
        expect(controller.messages.length, 15);
        expect(
          controller.messages
              .map((message) => jsonEncode(message.toJson()))
              .toList(growable: false),
          before,
        );

        final persisted = await env.store.readConversation(
          env.workspace.projectId,
          seedId,
        );
        expect(persisted, isNotNull);
        expect(persisted!.messages.length, 15);
        expect(
          persisted.messages
              .map((message) => jsonEncode(message))
              .toList(growable: false),
          before,
        );
        expect(persisted.contextSummary, summary);
        expect(persisted.compressedMessageCount, compressedCount);

        final workspace2 = await EditorWorkspaceService.open(
          project: timingProject(delay: '0.1'),
          sessionStore: env.store,
        );
        final restored = BuiltinAgentController(
          workspace: workspace2,
          previewService: env.previewService,
          imageGenService: env.imageGenService,
          sessionStore: env.store,
          modelAdapter: FakeChatModelAdapter([]),
          settingsProvider: () => testAiSettings(),
          chatApiKeyProvider: () async => 'chat-key',
          imageApiKeyProvider: () async => 'image-key',
          previewChecksProvider: (_) => timingPreviewChecks(),
        );
        await restored.restoreFromStore();
        expect(restored.messages.length, 15);
        expect(
          restored.messages
              .map((message) => jsonEncode(message.toJson()))
              .toList(growable: false),
          before,
        );
        expect(restored.contextSummary, summary);
      }
      // 场景：39. 请求消息插入摘要、保留活跃用户发言且不以孤立 tool 开头
      {
        final env = await openAgentTestEnv();
        await env.seedConversation([
          for (var i = 0; i < 12; i++)
            (i.isEven
                    ? AgentChatMessage.user(
                        '置顶历史用户$i',
                        displayKind: AgentMessageDisplayKind.userPrompt,
                      )
                    : AgentChatMessage.assistant(
                        '置顶历史助手$i',
                        displayKind: AgentMessageDisplayKind.assistantText,
                      ))
                .toJson(),
        ]);
        late final BuiltinAgentController controller;
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('req-t1', 'story_read', {'view': 'outline'}),
            ],
          ),
          (_) async {
            await controller.compressHistory(keepRecent: 1);
            return agentTurn(
              toolCalls: [
                agentCall('req-t2', 'story_read', {'view': 'outline'}),
              ],
            );
          },
          (_) async => agentTurn(text: '完成'),
        ]);
        controller = env.controller(adapter);
        await controller.restoreFromStore();
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('活跃用户原文');

        final request = adapter.requests[2];
        expect(request.messages[0].role, AgentMessageRole.system);
        expect(request.messages[1].role, AgentMessageRole.system);
        expect(request.messages[1].text, contains('【历史压缩摘要】'));
        expect(request.messages[2].role, AgentMessageRole.user);
        expect(request.messages[2].text, contains('活跃用户原文'));
        expect(request.messages[3].role, isNot(AgentMessageRole.tool));
        expect(controller.contextSummary, isNot(contains('活跃用户原文')));
        expect(controller.messages.length, 18);
        expect(controller.messages[12].text, '活跃用户原文');
      }
      // 场景：压缩摘要保留原句索引与持久化摘要
      {
        final env = await openAgentTestEnv(delay: '0.9');
        env.workspace.addOriginalSentence(
          const OriginalSentenceEntry(
            id: 'orig-1',
            text: '凯尔希：先确认状态。',
            sceneRef: 's1',
            beatRef: 'b1',
          ),
        );
        final adapter = FakeChatModelAdapter([
          (_) async => patchDelayTurn(env.workspace.revision, 'r1', '0.1'),
          (_) async => agentTurn(text: '已修正并通过复测'),
        ]);
        final controller = env.controller(adapter);
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('修正并交付');
        expect(controller.lastDelivery?.passed, isTrue);
        final originalCount = controller.messages.length;
        await controller.compressHistory(keepRecent: 2);
        final summary = controller.contextSummary!;
        expect(summary, contains('[保留原句索引]'));
        expect(summary, contains('凯尔希：先确认状态'));
        expect(controller.compressedMessageCount, greaterThan(0));
        expect(controller.messages.length, originalCount);
        expect(controller.messages.first.role, AgentMessageRole.user);
        expect(
          controller.originalSentences.any((e) => e.id == 'orig-1'),
          isTrue,
        );
        final activeId = controller.activeConversationId!;
        final persisted = await env.store.readConversation(
          env.workspace.projectId,
          activeId,
        );
        expect(persisted, isNotNull);
        expect(persisted!.contextSummary, summary);
        expect(
          persisted.compressedMessageCount,
          controller.compressedMessageCount,
        );
      }
    });
  });

  group('多会话生命周期、持久化与竞态', () {
    test('发送后立刻新建、切换、恢复、删除或清空对话不抢跑', () async {
      // 场景：发送后立刻新建对话不会抢在首条消息写入前切走
      {
        final env = await openAgentTestEnv();
        final gate = Completer<ChatTurnResult>();
        final adapter = FakeChatModelAdapter([(_) => gate.future]);
        final controller = env.controller(adapter);
        final running = controller.sendUserMessage('保留本轮');
        final id = controller.activeConversationId;
        expect(id, isNotNull);
        // 不等待下一轮事件循环，模拟首次落盘还未结束时触发历史操作。
        await controller.startNewConversation();
        expect(await controller.switchConversation('other'), isFalse);
        await controller.restoreFromStore();
        await controller.deleteConversation(id!);
        await controller.clearAllConversations();
        gate.complete(agentTurn(text: '写入完成'));
        await running;
        expect(adapter.callCount, 1);
        expect(controller.activeConversationId, id);
        expect(controller.messages.first.text, contains('保留本轮'));
        final saved = await env.store.read(env.workspace.projectId);
        expect(saved.activeConversationId, id);
        await controller.startNewConversation();
        expect(controller.activeConversationId, isNull);
      }
    });

    test('stop 与外部接管阻断迟到写入，重启恢复零重放', () async {
      // 场景：8. stop 与外部接管阻断迟到写入；持久化恢复不重放
      {
        final env = await openAgentTestEnv(delay: '0.9');
        final gate = Completer<ChatTurnResult>();
        final stopAdapter = FakeChatModelAdapter([(_) => gate.future]);
        final stopController = env.controller(stopAdapter);
        stopController.attachSession(env.writeSession());
        final running = stopController.sendUserMessage('写入');
        await Future<void>.delayed(Duration.zero);
        expect(stopController.state, BuiltinAgentRunState.running);
        stopController.stop();
        expect(stopController.state, BuiltinAgentRunState.stopped);
        gate.complete(patchDelayTurn(env.workspace.revision, 'late', '0.1'));
        await running;
        expect(env.workspace.revision, 0);
        expect(
          env.workspace.project.scenes.first.beats.first.commands
              .firstWhere((c) => c.tag == 'delay')
              .args['time'],
          '0.9',
        );

        final envTakeover = await openAgentTestEnv(delay: '0.9');
        final takeoverGate = Completer<ChatTurnResult>();
        final takeoverAdapter = FakeChatModelAdapter([
          (_) => takeoverGate.future,
          (_) async => agentTurn(text: '已结束'),
        ]);
        final takeoverController = envTakeover.controller(takeoverAdapter);
        takeoverController.attachSession(envTakeover.writeSession());
        final takeoverRun = takeoverController.sendUserMessage('写入');
        await Future<void>.delayed(Duration.zero);
        final newWriter = envTakeover.workspace.takeover(
          ownerKind: EditorSessionOwnerKind.mcp,
          permission: const SessionPermission.readWrite(),
        );
        expect(newWriter.canWrite, isTrue);
        takeoverGate.complete(
          patchDelayTurn(envTakeover.workspace.revision, 'late-2', '0.1'),
        );
        await takeoverRun;
        expect(envTakeover.workspace.revision, 0);
        expect(
          envTakeover.workspace.project.scenes.first.beats.first.commands
              .firstWhere((c) => c.tag == 'delay')
              .args['time'],
          '0.9',
        );

        final envRestore = await openAgentTestEnv(delay: '0.9');
        final restoreAdapter = FakeChatModelAdapter([
          (_) async =>
              patchDelayTurn(envRestore.workspace.revision, 'r1', '0.1'),
          (_) async => agentTurn(text: '已修正并通过复测'),
        ]);
        final restoreController = envRestore.controller(restoreAdapter);
        restoreController.attachSession(envRestore.writeSession());
        await restoreController.sendUserMessage('修正并交付');
        expect(restoreController.lastDelivery?.passed, isTrue);
        final originalCount = restoreController.messages.length;
        final revisionBefore = envRestore.workspace.revision;
        final store = envRestore.store;
        final workspace2 = await EditorWorkspaceService.open(
          project: timingProject(delay: '0.1'),
          sessionStore: store,
        );
        final restoreAfter = StoryPreviewService(
          renderer: FakePreviewFrameRenderer(),
          catalog: testMediaCatalog(),
        );
        var restoreHttp = 0;
        final imageGen2 = ImageGenService(
          clientFactory: () => MockClient((request) async {
            restoreHttp++;
            return http.Response('{}', 500);
          }),
        );
        final noReplayAdapter = FakeChatModelAdapter([]);
        final restored = BuiltinAgentController(
          workspace: workspace2,
          previewService: restoreAfter,
          imageGenService: imageGen2,
          sessionStore: store,
          modelAdapter: noReplayAdapter,
          settingsProvider: () => testAiSettings(),
          chatApiKeyProvider: () async => 'chat-key',
          imageApiKeyProvider: () async => 'image-key',
          previewChecksProvider: (_) => timingPreviewChecks(),
        );
        final revisionAfterOpen = workspace2.revision;
        await restored.restoreFromStore();
        expect(noReplayAdapter.callCount, 0);
        expect(restoreHttp, 0);
        expect(restored.messages, isNotEmpty);
        expect(restored.messages.first.text, '修正并交付');
        expect(workspace2.revision, revisionAfterOpen);
        expect(workspace2.revision, revisionBefore);
        expect(revisionBefore, greaterThan(0));
        expect(restored.state, BuiltinAgentRunState.idle);
        expect(restored.messages.length, originalCount);
      }
    });

    test('惰性创建、前 24 字自动命名、空对话不落盘与重命名保序', () async {
      // 场景：55. 多会话：首次发消息惰性创建、前24字自动命名（含换行清洗与纯附件开场）
      {
        final env = await openAgentTestEnv();
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(text: '收到第一条'),
          (_) async => agentTurn(text: '收到附件'),
        ]);
        final controller = env.controller(adapter);
        await controller.restoreFromStore();
        expect(controller.activeConversationId, isNull);
        expect(controller.conversations, isEmpty);

        await controller.sendUserMessage(
          '  第一行\n\n   第二行😀一二三四五六七八九十一二三四五六七八九十  ',
        );
        final firstId = controller.activeConversationId!;
        expect(firstId, matches(RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$')));
        expect(
          controller.activeConversationSummary!.title,
          String.fromCharCodes('第一行 第二行😀一二三四五六七八九十一二三四五六七八九十'.runes.take(24)),
        );
        expect(controller.activeConversationSummary!.isCustomTitle, isFalse);
        expect(controller.activeConversationSummary!.turnCount, 1);

        await controller.startNewConversation();
        expect(controller.activeConversationId, isNull);
        expect(controller.conversations, hasLength(1));

        await controller.sendUserMessage(
          '   ',
          attachments: [
            UserMessageAttachmentInput(
              id: 'att-only-1',
              name: '背景参考图_超长文件名测试一二三四五六七八九十.png',
              bytes: base64Decode(agentTestTinyPngBase64),
              mimeType: 'image/png',
            ),
          ],
        );
        final secondSummary = controller.activeConversationSummary!;
        expect(secondSummary.id, isNot(firstId));
        expect(
          secondSummary.title,
          String.fromCharCodes('附件：背景参考图_超长文件名测试一二三四五六七八九十.png'.runes.take(24)),
        );
        expect(secondSummary.turnCount, 1);
        expect(controller.conversations, hasLength(2));
      }
      // 场景：56. 多会话：startNewConversation 无损保留旧对话且不生成空条目
      {
        final env = await openAgentTestEnv();
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(text: '旧对话回复'),
        ]);
        final controller = env.controller(adapter);
        await controller.startNewConversation();
        expect(controller.conversations, isEmpty);
        expect(controller.activeConversationId, isNull);

        await controller.sendUserMessage('第一段剧情修改');
        final firstId = controller.activeConversationId!;
        expect(controller.conversations, hasLength(1));

        await controller.startNewConversation();
        await controller.startNewConversation();
        expect(controller.activeConversationId, isNull);
        expect(controller.messages, isEmpty);
        expect(controller.conversations, hasLength(1));
        expect(controller.conversations.single.id, firstId);
        final saved = await env.store.readConversation(
          env.workspace.projectId,
          firstId,
        );
        expect(saved, isNotNull);
        expect(saved!.messages, isNotEmpty);
      }
      // 场景：59. 多会话：renameConversation 保持自定义标题且不打乱排序
      {
        final env = await openAgentTestEnv();
        final oldSummary = AgentConversationSummary(
          id: 'conv_old',
          title: '旧标题',
          createdAt: DateTime.utc(2026, 1, 1, 10),
          updatedAt: DateTime.utc(2026, 1, 1, 10),
          lastProjectRevision: 0,
        );
        final newSummary = AgentConversationSummary(
          id: 'conv_new',
          title: '新标题',
          createdAt: DateTime.utc(2026, 1, 2, 10),
          updatedAt: DateTime.utc(2026, 1, 2, 10),
          lastProjectRevision: 0,
        );
        await env.store.writeConversation(
          env.workspace.projectId,
          AgentConversationData(
            conversationId: oldSummary.id,
            summary: oldSummary,
            messages: [
              AgentChatMessage.user(
                '旧对话',
                displayKind: AgentMessageDisplayKind.userPrompt,
              ).toJson(),
            ],
          ),
        );
        await env.store.writeConversation(
          env.workspace.projectId,
          AgentConversationData(
            conversationId: newSummary.id,
            summary: newSummary,
            messages: [
              AgentChatMessage.user(
                '新对话',
                displayKind: AgentMessageDisplayKind.userPrompt,
              ).toJson(),
            ],
          ),
        );
        await env.workspace.upsertConversationSummary(oldSummary);
        await env.workspace.upsertConversationSummary(
          newSummary,
          setActive: true,
        );

        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(text: '收到'),
        ]);
        final controller = env.controller(adapter);
        await controller.restoreFromStore();

        final renamed = await controller.renameConversation(
          'conv_old',
          '自定义剧情线',
        );
        expect(renamed, isTrue);
        expect(controller.conversations.map((c) => c.id), [
          'conv_new',
          'conv_old',
        ]);
        final renamedSummary = controller.conversations.last;
        expect(renamedSummary.title, '自定义剧情线');
        expect(renamedSummary.isCustomTitle, isTrue);
        expect(renamedSummary.updatedAt, oldSummary.updatedAt);

        expect(await controller.switchConversation('conv_old'), isTrue);
        await controller.sendUserMessage('继续改稿，不应覆盖标题');
        expect(controller.activeConversationSummary!.title, '自定义剧情线');
        expect(controller.activeConversationSummary!.isCustomTitle, isTrue);
      }
    });

    test('切换对话锁与摘要、附件缩略图恢复', () async {
      // 场景：57. 多会话：switchConversation 恢复消息、压缩摘要、附件缩略图与续聊上下文
      {
        final env = await openAgentTestEnv();
        final pngBytes = base64Decode(agentTestTinyPngBase64);
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(text: '第一轮答复'),
          (_) async => agentTurn(text: '第二轮答复'),
          (_) async => agentTurn(text: '另一段对话答复'),
          (_) async => agentTurn(text: '回到第一段续聊'),
        ]);
        final controller = env.controller(adapter);
        await controller.sendUserMessage(
          '第一段开场',
          attachments: [
            UserMessageAttachmentInput(
              id: 'att-img-1',
              name: 'ref.png',
              bytes: pngBytes,
              mimeType: 'image/png',
            ),
          ],
        );
        final firstId = controller.activeConversationId!;
        final firstTurnId = controller.messages.first.turnId!;
        await controller.sendUserMessage('第一段追问');
        await controller.compressHistory(keepRecent: 2);
        final firstCompressed = controller.contextSummary;
        final firstCompressedCount = controller.compressedMessageCount;
        expect(firstCompressed, contains('第一段开场'));

        await controller.startNewConversation();
        await controller.sendUserMessage('第二段开场');
        final secondId = controller.activeConversationId!;

        final switching = controller.switchConversation(firstId);
        expect(controller.canManageConversations, isFalse);
        await controller.sendUserMessage('切换期间不能发送到另一条对话');
        final switched = await switching;
        expect(controller.canManageConversations, isTrue);
        expect(switched, isTrue);
        expect(controller.activeConversationId, firstId);
        expect(controller.contextSummary, firstCompressed);
        expect(controller.compressedMessageCount, firstCompressedCount);
        final restoredAttachments = controller.attachmentsForTurn(firstTurnId);
        expect(restoredAttachments, hasLength(1));
        expect(restoredAttachments.single.name, 'ref.png');
        expect(restoredAttachments.single.thumbnailBytes, pngBytes);
        final rawPersisted = await env.store.readConversation(
          env.workspace.projectId,
          firstId,
        );
        expect(rawPersisted!.turnAttachments[firstTurnId], hasLength(1));

        await controller.sendUserMessage('继续第一段');
        expect(
          adapter.requests[3].messages.any((m) => m.text.contains('【历史压缩摘要】')),
          isTrue,
        );
        expect(
          adapter.requests[3].messages.any((m) => m.text.contains('第一段开场')),
          isTrue,
        );
        expect(
          adapter.requests[3].messages.any((m) => m.text.contains('第一段追问')),
          isTrue,
        );
        expect(
          adapter.requests[3].messages.any((m) => m.text.contains('第二段开场')),
          isFalse,
        );
        expect(controller.activeConversationId, firstId);

        // 缺失文件时清理索引并提示，不影响当前对话。
        await env.store.deleteConversation(env.workspace.projectId, secondId);
        final badSwitch = await controller.switchConversation(secondId);
        expect(badSwitch, isFalse);
        expect(controller.lastNotice, contains('已从列表移除'));
        expect(controller.conversations.any((c) => c.id == secondId), isFalse);
      }
    });

    test('跨版本变更提示与只读切入不推进 lastProjectRevision', () async {
      // 场景：58. 多会话：恢复不重放未确认操作，跨版本变更标记并在续聊后清除
      {
        final env = await openAgentTestEnv();
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(text: '已记录'),
        ]);
        final controller = env.controller(adapter);
        await controller.sendUserMessage('初版需求');
        expect(controller.hasExternalProjectChange, isFalse);

        // 模拟外部修改作品使 revision 前进。
        env.workspace.syncExternalProject(
          env.workspace.project.copyWith(title: '外部新版本'),
          bumpRevision: true,
        );
        final noReplayAdapter = FakeChatModelAdapter([
          (_) async => agentTurn(text: '已按新版续聊'),
        ]);
        final restored = env.controller(noReplayAdapter);
        await restored.restoreFromStore();
        expect(noReplayAdapter.callCount, 0);
        expect(restored.state, BuiltinAgentRunState.idle);
        expect(restored.hasExternalProjectChange, isTrue);

        restored.dismissExternalProjectChangeNotice();
        expect(restored.hasExternalProjectChange, isFalse);

        await restored.restoreFromStore();
        expect(restored.hasExternalProjectChange, isTrue);
        await restored.sendUserMessage('基于新版继续');
        expect(restored.hasExternalProjectChange, isFalse);
      }
      // 场景：63. 多会话：仅切入查看旧对话后切走不推进 lastProjectRevision，再次切回仍提示作品已变更
      {
        final store = MemoryAgentSessionStore();
        final project = timingProject(delay: '0.1');
        final workspace = await EditorWorkspaceService.open(
          project: project,
          sessionStore: store,
        );
        final controller = BuiltinAgentController(
          workspace: workspace,
          previewService: StoryPreviewService(
            renderer: FakePreviewFrameRenderer(),
            catalog: testMediaCatalog(),
          ),
          imageGenService: ImageGenService(
            clientFactory: () =>
                MockClient((_) async => http.Response('{}', 500)),
          ),
          sessionStore: store,
          modelAdapter: FakeChatModelAdapter([
            (_) async => agentTurn(text: '对话一回复'),
            (_) async => agentTurn(text: '对话二回复'),
          ]),
          settingsProvider: () => testAiSettings(),
          chatApiKeyProvider: () async => 'k',
        );

        await controller.sendUserMessage('旧版本对话');
        final conv1Id = controller.activeConversationId!;
        final revAtConv1 = workspace.revision;

        await controller.startNewConversation();
        await controller.sendUserMessage('新对话');
        final conv2Id = controller.activeConversationId!;

        // 模拟外部手动编辑推进作品版本。
        workspace.syncExternalProject(
          project.copyWith(title: '已手改的作品'),
          bumpRevision: true,
        );
        expect(workspace.revision, greaterThan(revAtConv1));

        // 切入对话一仅浏览不发消息，再切回对话二，对话一的 lastProjectRevision 不应被推进。
        expect(await controller.switchConversation(conv1Id), isTrue);
        expect(controller.hasExternalProjectChange, isTrue);

        expect(await controller.switchConversation(conv2Id), isTrue);
        final persistedConv1 = await store.readConversation(
          project.id,
          conv1Id,
        );
        expect(persistedConv1?.summary.lastProjectRevision, revAtConv1);

        // 再次切回对话一时，依然提示作品已有外部变更。
        expect(await controller.switchConversation(conv1Id), isTrue);
        expect(controller.hasExternalProjectChange, isTrue);
      }
    });

    test('删除/清空保留作品级记录与 50 条淘汰策略', () async {
      // 场景：14. clearConversation 清空消息、轮次摘要与持久化，不撤销已保存修改
      {
        final env = await openAgentTestEnv(delay: '0.1');
        final adapter = FakeChatModelAdapter([
          (_) async => patchDelayTurn(env.workspace.revision, 'p1', '0.1'),
          (_) async => agentTurn(text: '已修正并通过复测'),
        ]);
        final controller = env.controller(adapter);
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('修正 delay 并交付');
        final revisionBefore = env.workspace.revision;
        expect(revisionBefore, greaterThan(0));
        expect(controller.messages, isNotEmpty);
        expect(controller.turnSummaries, isNotEmpty);
        await controller.compressHistory(keepRecent: 1);
        expect(controller.contextSummary, isNotNull);
        expect(controller.compressedMessageCount, greaterThan(0));
        final clearedId = controller.activeConversationId!;

        await controller.clearConversation();
        expect(controller.messages, isEmpty);
        expect(controller.lastTurnSummary, isNull);
        expect(controller.turnSummaries, isEmpty);
        expect(controller.currentTurnId, isNull);
        expect(controller.activeConversationId, isNull);
        expect(controller.state, BuiltinAgentRunState.idle);
        expect(env.workspace.revision, revisionBefore);
        final stored = await env.store.read(env.workspace.projectId);
        expect(stored.activeConversationId, isNull);
        expect(stored.conversations, isEmpty);
        expect(
          await env.store.readConversation(env.workspace.projectId, clearedId),
          isNull,
        );
        expect(controller.contextSummary, isNull);
        expect(controller.compressedMessageCount, 0);
      }
      // 场景：60. 多会话：deleteConversation 与 clearAllConversations 保留作品级记录
      {
        final env = await openAgentTestEnv();
        await env.workspace.recordUnknownBilling(
          UnknownBillingRecord(requestId: 'bill-1', tool: 'image_generate'),
        );
        final adapter = FakeChatModelAdapter([
          (_) async => patchDelayTurn(env.workspace.revision, 'd-1', '0.1'),
          (_) async => agentTurn(text: '完成'),
          (_) async => agentTurn(text: '第二条'),
          (_) async => agentTurn(text: '第三条'),
        ]);
        final controller = env.controller(adapter);
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('对话一');
        final id1 = controller.activeConversationId!;
        final revisionAfterPatch = env.workspace.revision;

        await controller.startNewConversation();
        await controller.sendUserMessage('对话二');
        final id2 = controller.activeConversationId!;

        await controller.startNewConversation();
        await controller.sendUserMessage('对话三');
        final id3 = controller.activeConversationId!;

        // 删除非当前对话不影响当前活跃对话。
        await controller.deleteConversation(id1);
        expect(controller.activeConversationId, id3);
        expect(
          await env.store.readConversation(env.workspace.projectId, id1),
          isNull,
        );

        // 删除当前对话自动切换到最新剩余对话。
        await controller.deleteConversation(id3);
        expect(controller.activeConversationId, id2);
        expect(controller.messages.any((m) => m.text == '对话二'), isTrue);

        // 清空全部保留作品级 unknownBilling 与已保存作品版本。
        await controller.clearAllConversations();
        expect(controller.activeConversationId, isNull);
        expect(controller.conversations, isEmpty);
        expect(controller.messages, isEmpty);
        expect(env.workspace.revision, revisionAfterPatch);
        expect(env.workspace.unknownBilling, hasLength(1));
        expect(
          (await env.store.read(env.workspace.projectId)).unknownBilling,
          hasLength(1),
        );
      }
      // 场景：61. 多会话：超过 50 条自动淘汰最旧非活跃对话并删除文件
      {
        final env = await openAgentTestEnv();
        for (var i = 0; i < 50; i++) {
          final id = 'conv_cap_$i';
          final t = DateTime.utc(2026, 1, 1).add(Duration(minutes: i));
          final summary = AgentConversationSummary(
            id: id,
            title: '对话$i',
            createdAt: t,
            updatedAt: t,
          );
          await env.store.writeConversation(
            env.workspace.projectId,
            AgentConversationData(
              conversationId: id,
              summary: summary,
              messages: [
                AgentChatMessage.user(
                  '消息$i',
                  displayKind: AgentMessageDisplayKind.userPrompt,
                ).toJson(),
              ],
            ),
          );
          await env.workspace.upsertConversationSummary(summary);
        }
        expect(
          env.workspace.conversations,
          hasLength(maxConversationsPerProject),
        );

        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(text: '第51条答复'),
        ]);
        final controller = env.controller(adapter);
        await controller.sendUserMessage('第51条对话');

        expect(controller.conversations, hasLength(maxConversationsPerProject));
        expect(
          controller.conversations.any((c) => c.id == 'conv_cap_0'),
          isFalse,
        );
        expect(
          await env.store.readConversation(
            env.workspace.projectId,
            'conv_cap_0',
          ),
          isNull,
        );
        expect(
          controller.conversations.any(
            (c) => c.id == controller.activeConversationId,
          ),
          isTrue,
        );
      }
    });

    test('跨作品隔离与试播帧封存瘦身', () async {
      // 场景：62. 多会话：跨作品隔离与 previewFeedback 试播帧落盘瘦身
      {
        final store = MemoryAgentSessionStore();
        final projectA = timingProject(delay: '0.1');
        final projectB = EditorProject(
          id: 'fedcba9876543210fedcba9876543210',
          title: '作品B',
          scenes: [
            EditorScene('幕', [
              StoryBeat('拍', [
                EditCommand('dialogue', {'name': '旁白', 'text': 'B'}),
              ]),
            ]),
          ],
          updatedAt: DateTime.utc(2026, 1, 1),
        );
        final wsA = await EditorWorkspaceService.open(
          project: projectA,
          sessionStore: store,
        );
        final wsB = await EditorWorkspaceService.open(
          project: projectB,
          sessionStore: store,
        );
        final pngBytes = base64Decode(agentTestTinyPngBase64);
        final preview = StoryPreviewService(
          renderer: FakePreviewFrameRenderer(),
          catalog: testMediaCatalog(),
        );
        final imageGen = ImageGenService(
          clientFactory: () =>
              MockClient((_) async => http.Response('{}', 500)),
        );
        final ctrlA = BuiltinAgentController(
          workspace: wsA,
          previewService: preview,
          imageGenService: imageGen,
          sessionStore: store,
          modelAdapter: FakeChatModelAdapter([
            (_) async => agentTurn(text: 'A的回复'),
          ]),
          settingsProvider: () => testAiSettings(),
          chatApiKeyProvider: () async => 'k',
        );
        final ctrlB = BuiltinAgentController(
          workspace: wsB,
          previewService: preview,
          imageGenService: imageGen,
          sessionStore: store,
          modelAdapter: FakeChatModelAdapter([
            (_) async => agentTurn(text: 'B的回复'),
          ]),
          settingsProvider: () => testAiSettings(),
          chatApiKeyProvider: () async => 'k',
        );

        await ctrlA.sendUserMessage(
          '作品A消息',
          attachments: [
            UserMessageAttachmentInput(
              id: 'att-a',
              name: 'user.png',
              bytes: pngBytes,
              mimeType: 'image/png',
            ),
          ],
        );
        await ctrlB.sendUserMessage('作品B消息');
        expect(ctrlA.conversations.map((c) => c.title), ['作品A消息']);
        expect(ctrlB.conversations.map((c) => c.title), ['作品B消息']);
        expect(
          await store.readConversation(
            projectB.id,
            ctrlA.activeConversationId!,
          ),
          isNull,
        );

        // 验证封存对话时对 previewFeedback 剥离图片，同时保留用户原始图片附件。
        final convAId = ctrlA.activeConversationId!;
        final seededPreview = AgentChatMessage.user(
          '自动试播结果（reportId=r-strip，帧=f1）',
          images: [
            AgentImageAttachment(
              bytes: Uint8List.fromList([1, 2, 3, 4]),
              mimeType: 'image/jpeg',
              frameId: 'f1',
            ),
          ],
          displayKind: AgentMessageDisplayKind.previewFeedback,
        );
        final existing = await store.readConversation(projectA.id, convAId);
        await store.writeConversation(
          projectA.id,
          AgentConversationData(
            conversationId: convAId,
            summary: existing!.summary,
            messages: [...existing.messages, seededPreview.toJson()],
          ),
        );
        await ctrlA.restoreFromStore();
        expect(
          ctrlA.messages
              .singleWhere(
                (m) => m.displayKind == AgentMessageDisplayKind.previewFeedback,
              )
              .images,
          hasLength(1),
        );
        await ctrlA.startNewConversation();
        final sealed = await store.readConversation(projectA.id, convAId);
        final strippedPreview = sealed!.messages
            .map(AgentChatMessage.fromJson)
            .singleWhere(
              (m) => m.displayKind == AgentMessageDisplayKind.previewFeedback,
            );
        expect(strippedPreview.images, isEmpty);
        expect(strippedPreview.text, contains('历史试播帧的图片已移除'));
        final userMsg = sealed.messages
            .map(AgentChatMessage.fromJson)
            .singleWhere(
              (m) => m.displayKind == AgentMessageDisplayKind.userPrompt,
            );
        expect(userMsg.images.single.bytes, pngBytes);
      }
    });
  });
}

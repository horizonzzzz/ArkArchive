import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/agent/builtin_agent_controller.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/agent/sprite_matting.dart';
import 'package:arknights_story_player/story_editor/agent/sprite_matting_dialog.dart';
import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;

import 'agent_core_test_helpers.dart';

void main() {
  group('生图提议门控、排队与计费保护', () {
    test('image_propose 硬暂停零网络，reject 后仍为零请求并继续文本编排', () async {
      // 场景：6. image_propose 硬暂停零网络，reject 后仍为零请求并继续文本编排
      {
        final env = await openAgentTestEnv();
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('img-1', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '雨夜中的罗德岛甲板',
                'usage': 'background',
              }),
            ],
          ),
          (_) async => agentTurn(text: '已跳过生图，继续完成文本编排'),
        ]);
        final controller = env.controller(
          adapter,
          settings: testAiSettings(imageEnabled: true),
        );
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('为开场生成一张背景图');

        expect(
          controller.state,
          BuiltinAgentRunState.awaitingImageConfirmation,
        );
        expect(controller.pendingImageProposal, isNotNull);
        expect(controller.pendingImageProposal!.prompt, contains('雨夜'));
        final proposalId = controller.pendingImageProposal!.proposalId;
        expect(env.httpCalls(), 0);

        await controller.rejectPendingProposal(reason: '不需要这张图');
        expect(env.httpCalls(), 0);
        expect(controller.rejectedProposalIds, contains(proposalId));
        expect(controller.state, BuiltinAgentRunState.completed);
        expect(controller.lastDelivery?.passed, isTrue);
        final rejectionMessage = adapter.requests[1].messages.lastWhere(
          (m) => m.role == AgentMessageRole.user,
        );
        expect(rejectionMessage.text, contains('请勿重复催问同一提议'));
      }
    });

    test('image_propose 门控、Schema、参数校验、别名与 story_patch Schema 对齐', () async {
      // 场景：18. image_propose 门控、Schema、参数校验、别名与 story_patch Schema 对齐
      {
        final noModelEnv = await openAgentTestEnv();
        final noModelAdapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('img-no-model', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '测试',
                'usage': 'background',
              }),
            ],
          ),
          (_) async => agentTurn(text: '无权限工具已结束'),
        ]);
        final noModelController = noModelEnv.controller(
          noModelAdapter,
          settings: testAiSettings(imageEnabled: true, imageModelId: ''),
        );
        noModelController.attachSession(noModelEnv.writeSession());
        await noModelController.sendUserMessage('尝试生图');
        expect(
          noModelAdapter.requests.first.tools.map((tool) => tool.name),
          isNot(contains('image_propose')),
        );
        expect(
          agentToolMessages(noModelController).single.text,
          contains('NOT_AUTHORIZED'),
        );

        final env = await openAgentTestEnv();
        final pngBytes = base64Decode(agentTestTinyPngBase64);
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('img-bad-beat', 'image_propose', {
                'targetBeatRef': 'b999',
                'prompt': '不存在分镜',
                'usage': 'background',
              }),
              agentCall('img-bad-count', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '张数越界',
                'usage': 'background',
                'count': 5,
              }),
            ],
          ),
          (_) async => agentTurn(
            toolCalls: [
              agentCall('img-portrait', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '角色立绘',
                'usage': 'portrait',
                'count': 2,
                'referenceAttachmentIds': ['att-ref'],
              }),
            ],
          ),
          (_) async => agentTurn(text: '已跳过生图，继续完成'),
        ]);
        final controller = env.controller(
          adapter,
          settings: testAiSettings(imageEnabled: true),
        );
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage(
          '生成一张立绘',
          attachments: [
            UserMessageAttachmentInput(
              id: 'att-ref',
              name: 'ref.png',
              bytes: pngBytes,
              mimeType: 'image/png',
              usages: {UserAttachmentUsage.imageReference},
            ),
          ],
        );

        final imageSpec = adapter.requests.first.tools.firstWhere(
          (tool) => tool.name == 'image_propose',
        );
        expect(
          imageSpec.inputSchema['required'],
          containsAll(['targetBeatRef', 'prompt', 'usage']),
        );
        final imageProps = imageSpec.inputSchema['properties'] as Map;
        expect(
          (imageProps['usage'] as Map)['enum'],
          containsAll(['background', 'character', 'cg', 'prop']),
        );
        expect(
          imageProps.keys,
          containsAll([
            'targetBeatRef',
            'size',
            'count',
            'quality',
            'references',
          ]),
        );

        final storySpec = adapter.requests.first.tools.firstWhere(
          (tool) => tool.name == 'story_patch',
        );
        final storyProps = storySpec.inputSchema['properties'] as Map;
        final operationItems =
            (storyProps['operations'] as Map)['items'] as Map;
        final operationProps = operationItems['properties'] as Map;
        expect(
          operationProps.keys,
          containsAll([
            'ref',
            'parent',
            'before',
            'after',
            'index',
            'raw',
            'name',
            'marker',
            'color',
            'note',
          ]),
        );

        final tools = agentToolMessages(controller);
        expect(tools, hasLength(3));
        final badBeat = tools.firstWhere((m) => m.toolCallId == 'img-bad-beat');
        expect(badBeat.text, contains('INVALID_OPERATION'));
        expect(badBeat.text, contains('b1'));
        final badCount = tools.firstWhere(
          (m) => m.toolCallId == 'img-bad-count',
        );
        expect(badCount.text, contains('INVALID_OPERATION'));
        expect(
          controller.state,
          BuiltinAgentRunState.awaitingImageConfirmation,
        );
        final pending = controller.pendingImageProposal!;
        expect(pending.usage, ImageUsageKind.character);
        expect(pending.count, 2);
        expect(pending.references.single.refId, 'att-ref');
        expect(controller.activeImageProposal?.proposalId, pending.proposalId);

        await controller.rejectPendingProposal(reason: '测试结束');
        expect(controller.state, BuiltinAgentRunState.completed);
      }
    });

    test('生图成功产出候选图不提前唤醒模型，采用入库后才续跑', () async {
      // 场景：19. 生图成功保留预览，采用后导入素材并清理 activeImageProposal
      {
        var generationCalls = 0;
        final service = ImageGenService(
          clientFactory: () => MockClient((request) async {
            generationCalls++;
            return http.Response(
              jsonEncode({
                'data': [
                  {'b64_json': agentTestTinyPngBase64},
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }),
        );
        final env = await openAgentTestEnv(imageGenService: service);
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('img-ok', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '雨夜街道',
                'usage': 'background',
              }),
            ],
          ),
          (_) async => agentTurn(text: '素材已导入，继续完成'),
        ]);
        final committed = <(PatchOutcome, String, String)>[];
        final controller = env.controller(
          adapter,
          settings: testAiSettings(imageEnabled: true),
          onPatchCommitted: (outcome, turnId, note) =>
              committed.add((outcome, turnId, note)),
        );
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('生成背景');
        final proposal = controller.pendingImageProposal!;
        final result = await controller.confirmPendingProposal(
          confirmationFingerprint: proposal.confirmationFingerprint,
          requestId: 'req-ok',
        );

        expect(result.success, isTrue);
        expect(generationCalls, 1);
        expect(controller.state, BuiltinAgentRunState.idle);
        expect(controller.pendingImageProposal, isNull);
        expect(controller.activeImageProposal?.proposalId, proposal.proposalId);
        expect(
          controller.activeImageProposal?.status,
          ImageProposalStatus.completed,
        );
        expect(controller.lastGeneratedImages, hasLength(1));
        expect(controller.lastImageGenResult, same(result));
        expect(
          controller.messages.any(
            (m) =>
                m.displayKind == AgentMessageDisplayKind.systemNotice &&
                m.text.contains('已生成 1 张图片'),
          ),
          isTrue,
        );

        final adopted = await controller.adoptGeneratedImage(
          proposalId: proposal.proposalId,
          imageIndex: 0,
          continueRun: true,
        );
        expect(adopted, isNotNull);
        final assetKey = adopted!.assetKey;
        expect(env.workspace.revision, 1);
        expect(env.workspace.project.assets.keys, contains(assetKey));
        expect(committed, hasLength(1));
        expect(committed.first.$1.applied, isTrue);
        expect(committed.first.$3, contains('采用生成图'));
        expect(controller.activeImageProposal, isNull);
        expect(controller.lastGeneratedImages, isEmpty);
        expect(adapter.callCount, 2);
        final adoptMessage = adapter.requests[1].messages.lastWhere(
          (m) => m.role == AgentMessageRole.user,
        );
        expect(adoptMessage.text, contains(assetKey));
        expect(adoptMessage.text, contains('story_patch'));
        expect(adoptMessage.text, contains('已写入作品素材库'));
        expect(
          adoptMessage.text,
          contains('无需再调用 asset_import 或 attach_asset'),
        );
        expect(controller.state, BuiltinAgentRunState.completed);
        expect(controller.messages.last.text, '素材已导入，继续完成');
      }
      // 场景：49.（成功分支）
      {
        var generationCalls = 0;
        final imageService = ImageGenService(
          clientFactory: () => MockClient((request) async {
            generationCalls++;
            if (generationCalls == 1) {
              return http.Response(
                jsonEncode({
                  'data': [
                    {'b64_json': agentTestTinyPngBase64},
                  ],
                }),
                200,
                headers: const {'content-type': 'application/json'},
              );
            }
            return http.Response(
              jsonEncode({
                'error': {'code': 'bad_request', 'message': 'rejected'},
              }),
              400,
              headers: const {'content-type': 'application/json'},
            );
          }),
        );
        final env = await openAgentTestEnv(imageGenService: imageService);
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('img-p0-1', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '雪夜街景',
                'usage': 'cg',
              }),
            ],
          ),
          (_) async => agentTurn(text: '已收到采用后的素材键并继续完成'),
        ]);
        final controller = env.controller(
          adapter,
          settings: testAiSettings(imageEnabled: true),
        );
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('生成一张雪夜 CG');

        final proposal = controller.pendingImageProposal!;
        final result = await controller.confirmPendingProposal(
          confirmationFingerprint: proposal.confirmationFingerprint,
          requestId: 'req-p0-1',
          continueRun: true,
        );
        expect(result.success, isTrue);
        expect(result.images, hasLength(1));
        expect(generationCalls, 1);
        // 关键回归断言：有候选图时不得提前唤醒模型空转。
        expect(adapter.callCount, 1);
        expect(controller.state, BuiltinAgentRunState.idle);
        expect(controller.activeImageProposal?.proposalId, proposal.proposalId);
        expect(
          controller.activeImageProposal?.status,
          ImageProposalStatus.completed,
        );
        expect(controller.lastGeneratedImages, hasLength(1));

        final adopted = await controller.adoptGeneratedImage(
          proposalId: proposal.proposalId,
          imageIndex: 0,
          continueRun: true,
        );
        expect(adopted, isNotNull);
        expect(adapter.callCount, 2);
        expect(controller.state, BuiltinAgentRunState.completed);
      }
    });

    test('HTTP 400 脱敏保留提议，改 prompt 重建后可重试成功', () async {
      // 场景：20. 生图 HTTP 400 失败保留 activeImageProposal，continueRun 回传脱敏错误且不重发
      {
        var generationCalls = 0;
        final service = ImageGenService(
          clientFactory: () => MockClient((request) async {
            generationCalls++;
            return http.Response(
              jsonEncode({
                'error': {
                  'code': 'content_policy_violation',
                  'message': 'secret-body image-key blocked',
                },
              }),
              400,
              headers: {'content-type': 'application/json'},
            );
          }),
        );
        final env = await openAgentTestEnv(imageGenService: service);
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('img-400', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '敏感提示词',
                'usage': 'background',
              }),
            ],
          ),
          (_) async => agentTurn(text: '模型已解释失败'),
        ]);
        final controller = env.controller(
          adapter,
          settings: testAiSettings(imageEnabled: true),
        );
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('生成一张背景');
        final proposal = controller.pendingImageProposal!;
        final result = await controller.confirmPendingProposal(
          confirmationFingerprint: proposal.confirmationFingerprint,
          requestId: 'req-400',
          continueRun: true,
        );

        expect(result.success, isFalse);
        expect(result.failure?.category, ImageGenFailureCategory.contentPolicy);
        expect(generationCalls, 1);
        expect(adapter.callCount, 2);
        expect(controller.pendingImageProposal, isNull);
        expect(controller.activeImageProposal?.proposalId, proposal.proposalId);
        expect(
          controller.activeImageProposal?.status,
          ImageProposalStatus.failed,
        );
        expect(controller.lastImageGenResult, same(result));
        final notice = controller.messages.firstWhere(
          (m) =>
              m.displayKind == AgentMessageDisplayKind.systemNotice &&
              m.text.contains('[生图失败]'),
        );
        expect(notice.text, contains('HTTP 400'));
        expect(notice.text, contains('content_policy_violation'));
        expect(notice.text, contains('contentPolicy'));
        expect(notice.text, contains('建议'));
        expect(notice.text, isNot(contains('image-key')));
        expect(notice.text, contains('[REDACTED]'));
        final requestUser = adapter.requests[1].messages.lastWhere(
          (m) => m.role == AgentMessageRole.user,
        );
        expect(requestUser.text, contains('[生图失败]'));
        expect(requestUser.text, contains('content_policy_violation'));
        expect(controller.messages.last.text, '模型已解释失败');
        expect(controller.state, BuiltinAgentRunState.completed);
      }
      // 场景：51. failed 态重新编辑 prompt 重建可确认提议并生效
      {
        final bodies = <String>[];
        var generationCalls = 0;
        final env = await openAgentTestEnv(
          imageGenService: ImageGenService(
            clientFactory: () => MockClient((request) async {
              generationCalls++;
              bodies.add(request.body);
              if (generationCalls == 1) {
                return http.Response(
                  jsonEncode({
                    'error': {'code': 'bad_request', 'message': 'rejected'},
                  }),
                  400,
                  headers: const {'content-type': 'application/json'},
                );
              }
              return http.Response(
                jsonEncode({
                  'data': [
                    {'b64_json': agentTestTinyPngBase64},
                  ],
                }),
                200,
                headers: const {'content-type': 'application/json'},
              );
            }),
          ),
        );
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('img-edit', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '原始提示词',
                'usage': 'background',
              }),
            ],
          ),
        ]);
        final controller = env.controller(
          adapter,
          settings: testAiSettings(imageEnabled: true),
        );
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('生成图');
        final proposal = controller.pendingImageProposal!;
        final failed = await controller.confirmPendingProposal(
          confirmationFingerprint: proposal.confirmationFingerprint,
          requestId: 'req-fail',
        );
        expect(failed.success, isFalse);
        expect(controller.pendingImageProposal, isNull);
        expect(
          controller.activeImageProposal?.status,
          ImageProposalStatus.failed,
        );

        final rebuilt = await controller.updateActiveImageProposal(
          prompt: '修改后的提示词',
        );
        expect(rebuilt, isNotNull);
        expect(rebuilt!.prompt, '修改后的提示词');
        expect(controller.pendingImageProposal?.proposalId, rebuilt.proposalId);
        expect(
          controller.state,
          BuiltinAgentRunState.awaitingImageConfirmation,
        );

        final confirmed = await controller.confirmPendingProposal(
          confirmationFingerprint: rebuilt.confirmationFingerprint,
          requestId: 'req-retry-edit',
        );
        expect(confirmed.success, isTrue);
        expect(generationCalls, 2);
        expect(bodies.last, contains('修改后的提示词'));
      }
    });

    test('下载失败重试仅重下不重发，并发重试触发 RETRY_IN_FLIGHT，放弃清空', () async {
      // 场景：21. 下载失败重试仅重下不重发，放弃后清空结果
      {
        var generationCalls = 0;
        var downloadCalls = 0;
        final pngBytes = base64Decode(agentTestTinyPngBase64);
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() async {
          await server.close(force: true);
        });
        server.listen((request) async {
          if (request.method == 'POST' &&
              request.uri.path.endsWith('/images/generations')) {
            generationCalls++;
            request.response.headers.contentType = ContentType.json;
            request.response.write(
              jsonEncode({
                'data': [
                  {
                    'b64_json': '',
                    'url': 'http://127.0.0.1:${server.port}/files/out.png',
                  },
                ],
              }),
            );
            await request.response.close();
            return;
          }
          if (request.method == 'GET' && request.uri.path == '/files/out.png') {
            downloadCalls++;
            if (downloadCalls == 1) {
              request.response.statusCode = 502;
              request.response.write('bad gateway');
            } else {
              request.response.headers.contentType = ContentType(
                'image',
                'png',
              );
              request.response.add(pngBytes);
            }
            await request.response.close();
            return;
          }
          request.response.statusCode = 404;
          await request.response.close();
        });
        final env = await openAgentTestEnv(imageGenService: ImageGenService());
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('img-dl', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '雨夜街道',
                'usage': 'background',
              }),
            ],
          ),
        ]);
        final controller = env.controller(
          adapter,
          settings: testAiSettings(
            imageEnabled: true,
            imageBaseUrl: 'http://127.0.0.1:${server.port}/v1',
            imageAllowLanHttp: true,
          ),
        );
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('生成可下载的背景');
        final proposal = controller.pendingImageProposal!;
        final failed = await controller.confirmPendingProposal(
          confirmationFingerprint: proposal.confirmationFingerprint,
          requestId: 'req-dl',
        );

        expect(failed.success, isFalse);
        expect(generationCalls, 1);
        expect(downloadCalls, 1);
        expect(
          controller.activeImageProposal?.status,
          ImageProposalStatus.downloadFailed,
        );
        expect(controller.lastGeneratedImages, isEmpty);

        final retried = await controller.retryActiveImageDownload();
        expect(retried.success, isTrue);
        expect(generationCalls, 1);
        expect(downloadCalls, 2);
        expect(
          controller.activeImageProposal?.status,
          ImageProposalStatus.completed,
        );
        expect(controller.lastGeneratedImages, hasLength(1));
        expect(controller.lastImageGenResult, same(retried));

        await controller.discardActiveImageProposal(continueRun: false);
        expect(controller.activeImageProposal, isNull);
        expect(controller.lastGeneratedImages, isEmpty);
        expect(controller.lastImageGenResult, isNull);
        expect(
          controller.messages.any(
            (m) =>
                m.displayKind == AgentMessageDisplayKind.systemNotice &&
                m.text.contains('放弃'),
          ),
          isTrue,
        );
      }
      // 场景：52. 下载失败重试并发调用被防重锁拦截
      {
        var generationCalls = 0;
        var downloadCalls = 0;
        final pngBytes = base64Decode(agentTestTinyPngBase64);
        final retryStarted = Completer<void>();
        final retryGate = Completer<void>();
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() async {
          if (!retryGate.isCompleted) retryGate.complete();
          await server.close(force: true);
        });
        server.listen((request) async {
          if (request.method == 'POST' &&
              request.uri.path.endsWith('/images/generations')) {
            generationCalls++;
            request.response.headers.contentType = ContentType.json;
            request.response.write(
              jsonEncode({
                'data': [
                  {
                    'b64_json': '',
                    'url': 'http://127.0.0.1:${server.port}/files/out.png',
                  },
                ],
              }),
            );
            await request.response.close();
            return;
          }
          if (request.method == 'GET' && request.uri.path == '/files/out.png') {
            downloadCalls++;
            if (downloadCalls == 1) {
              request.response.statusCode = 502;
              request.response.write('bad gateway');
              await request.response.close();
              return;
            }
            if (!retryStarted.isCompleted) retryStarted.complete();
            await retryGate.future;
            request.response.headers.contentType = ContentType('image', 'png');
            request.response.add(pngBytes);
            await request.response.close();
            return;
          }
          request.response.statusCode = 404;
          await request.response.close();
        });
        final env = await openAgentTestEnv(imageGenService: ImageGenService());
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('img-lock', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '重试防重',
                'usage': 'background',
              }),
            ],
          ),
        ]);
        final controller = env.controller(
          adapter,
          settings: testAiSettings(
            imageEnabled: true,
            imageBaseUrl: 'http://127.0.0.1:${server.port}/v1',
            imageAllowLanHttp: true,
          ),
        );
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('生成背景');
        final proposal = controller.pendingImageProposal!;
        final failed = await controller.confirmPendingProposal(
          confirmationFingerprint: proposal.confirmationFingerprint,
          requestId: 'req-dl-lock',
        );
        expect(failed.success, isFalse);
        expect(
          controller.activeImageProposal?.status,
          ImageProposalStatus.downloadFailed,
        );

        final firstRetry = controller.retryActiveImageDownload();
        await retryStarted.future;
        final secondRetry = await controller.retryActiveImageDownload();
        expect(secondRetry.success, isFalse);
        expect(secondRetry.failure?.errorCode, 'RETRY_IN_FLIGHT');
        expect(downloadCalls, 2);

        retryGate.complete();
        final firstResult = await firstRetry;
        expect(firstResult.success, isTrue);
        expect(generationCalls, 1);
        expect(
          controller.activeImageProposal?.status,
          ImageProposalStatus.completed,
        );
      }
    });

    test('unknownBilling 终止、在途放弃迟到不复活且取消生图不撤销写租约', () async {
      // 场景：22. unknownBilling、auth 与取消不续跑；取消不撤销写租约；discard 后迟到不复活
      {
        var billedCalls = 0;
        final billingEnv = await openAgentTestEnv(
          imageGenService: ImageGenService(
            clientFactory: () => MockClient((request) async {
              billedCalls++;
              throw const SocketException('connection reset');
            }),
          ),
        );
        final billingAdapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('img-bill', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '未知计费',
                'usage': 'background',
              }),
            ],
          ),
          (_) async => agentTurn(text: '不应续跑'),
        ]);
        final billingController = billingEnv.controller(
          billingAdapter,
          settings: testAiSettings(imageEnabled: true),
        );
        billingController.attachSession(billingEnv.writeSession());
        await billingController.sendUserMessage('生成未知计费图');
        final billingProposal = billingController.pendingImageProposal!;
        final billingResult = await billingController.confirmPendingProposal(
          confirmationFingerprint: billingProposal.confirmationFingerprint,
          requestId: 'req-billing',
          continueRun: true,
        );
        expect(billingResult.success, isFalse);
        expect(billedCalls, 1);
        expect(billingAdapter.callCount, 1);
        expect(
          billingController.activeImageProposal?.status,
          ImageProposalStatus.unknownBilling,
        );
        final billingStore = await billingEnv.store.read(
          billingEnv.workspace.projectId,
        );
        expect(billingStore.unknownBilling, hasLength(1));

        final authEnv = await openAgentTestEnv(
          imageGenService: ImageGenService(
            clientFactory: () => MockClient(
              (request) async => http.Response(
                jsonEncode({
                  'error': {
                    'code': 'invalid_api_key',
                    'message': 'unauthorized',
                  },
                }),
                401,
                headers: {'content-type': 'application/json'},
              ),
            ),
          ),
        );
        final authAdapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('img-auth', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '认证失败',
                'usage': 'background',
              }),
            ],
          ),
          (_) async => agentTurn(text: '不应续跑'),
        ]);
        final authController = authEnv.controller(
          authAdapter,
          settings: testAiSettings(imageEnabled: true),
        );
        authController.attachSession(authEnv.writeSession());
        await authController.sendUserMessage('生成认证图');
        final authProposal = authController.pendingImageProposal!;
        final authResult = await authController.confirmPendingProposal(
          confirmationFingerprint: authProposal.confirmationFingerprint,
          requestId: 'req-auth',
          continueRun: true,
        );
        expect(authResult.failure?.category, ImageGenFailureCategory.auth);
        expect(authAdapter.callCount, 1);
        expect(
          authController.activeImageProposal?.status,
          ImageProposalStatus.failed,
        );
        expect(authController.lastError, isNotNull);

        final started = Completer<void>();
        final gate = Completer<http.Response>();
        final cancelEnv = await openAgentTestEnv(
          imageGenService: ImageGenService(
            clientFactory: () => MockClient((request) async {
              started.complete();
              return gate.future;
            }),
          ),
        );
        final cancelAdapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('img-cancel', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '取消请求',
                'usage': 'background',
              }),
            ],
          ),
          (_) async => agentTurn(text: '不应续跑'),
        ]);
        final cancelController = cancelEnv.controller(
          cancelAdapter,
          settings: testAiSettings(imageEnabled: true),
        );
        final session = cancelEnv.writeSession();
        cancelController.attachSession(session);
        await cancelController.sendUserMessage('生成可取消图');
        final cancelProposal = cancelController.pendingImageProposal!;
        final pendingConfirm = cancelController.confirmPendingProposal(
          confirmationFingerprint: cancelProposal.confirmationFingerprint,
          requestId: 'req-cancel',
          continueRun: true,
        );
        await started.future;
        expect(
          cancelController.activeImageProposal?.status,
          ImageProposalStatus.inFlight,
        );
        cancelController.cancelActiveImageRequest();
        final cancelResult = await pendingConfirm;
        expect(
          cancelResult.failure?.category,
          ImageGenFailureCategory.cancelled,
        );
        expect(cancelAdapter.callCount, 1);
        expect(session.canWrite, isTrue);
        expect(
          cancelController.activeImageProposal?.status,
          ImageProposalStatus.cancelled,
        );

        final discardStarted = Completer<void>();
        final discardGate = Completer<http.Response>();
        final discardEnv = await openAgentTestEnv(
          imageGenService: ImageGenService(
            clientFactory: () => MockClient((request) async {
              discardStarted.complete();
              return discardGate.future;
            }),
          ),
        );
        final discardAdapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('img-discard', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '进行中放弃',
                'usage': 'background',
              }),
            ],
          ),
        ]);
        final discardController = discardEnv.controller(
          discardAdapter,
          settings: testAiSettings(imageEnabled: true),
        );
        discardController.attachSession(discardEnv.writeSession());
        await discardController.sendUserMessage('生成进行中放弃图');
        final discardProposal = discardController.pendingImageProposal!;
        final discardConfirm = discardController.confirmPendingProposal(
          confirmationFingerprint: discardProposal.confirmationFingerprint,
          requestId: 'req-discard-inflight',
          continueRun: true,
        );
        await discardStarted.future;
        expect(
          discardController.discardActiveImageProposal(continueRun: false),
          completes,
        );
        await Future<void>.delayed(Duration.zero);
        expect(discardController.activeImageProposal, isNull);
        final discardedResult = await discardConfirm;
        expect(discardController.activeImageProposal, isNull);
        expect(discardAdapter.callCount, 1);
        expect(
          discardedResult.proposal?.proposalId,
          discardProposal.proposalId,
        );
      }
    });

    test('去底结果替换当前候选项，采用后作品素材为透明图', () async {
      // 场景：53. 去底结果替换当前候选项，采用后作品素材为透明图
      {
        final env = await openAgentTestEnv(
          imageGenService: ImageGenService(
            clientFactory: () => MockClient(
              (request) async => http.Response(
                jsonEncode({
                  'data': [
                    {'b64_json': agentTestTinyPngBase64},
                  ],
                }),
                200,
                headers: const {'content-type': 'application/json'},
              ),
            ),
          ),
        );
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('img-matting', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '去底测试',
                'usage': 'background',
              }),
            ],
          ),
          (_) async => agentTurn(text: '已完成'),
        ]);
        final controller = env.controller(
          adapter,
          settings: testAiSettings(imageEnabled: true),
        );
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('生成图');
        final proposal = controller.pendingImageProposal!;
        final confirmed = await controller.confirmPendingProposal(
          confirmationFingerprint: proposal.confirmationFingerprint,
          requestId: 'req-matting',
        );
        expect(confirmed.success, isTrue);
        final original = controller.lastGeneratedImages.single;
        final transparent = Uint8List(4 * 4 * 4);
        final updated = await controller.applyMattingToActiveImage(
          original,
          SpriteMattingResult.matting(
            MattingResult(
              rgba: transparent,
              width: 4,
              height: 4,
              removedPixels: 16,
              featheredPixels: 0,
              bgR: 0,
              bgG: 0,
              bgB: 0,
            ),
          ),
        );
        expect(updated, isNotNull);
        expect(updated!.bytes, isNot(equals(original.bytes)));
        expect(controller.lastGeneratedImages.single.sha256, updated.sha256);

        final adopted = await controller.adoptGeneratedImage(
          proposalId: proposal.proposalId,
          imageIndex: 0,
          continueRun: true,
        );
        expect(adopted, isNotNull);
        final asset = env.workspace.project.assets[adopted!.assetKey]!;
        final decoded = img.decodePng(asset.bytes);
        expect(decoded, isNotNull);
        expect(decoded!.width, 4);
        expect(decoded.getPixel(0, 0).a, 0);
        expect(decoded.getPixel(3, 3).a, 0);
      }
    });

    test('同轮多提议排队、失败不抢跑与 401 认证失败推进队列', () async {
      // 场景：26. 同轮多个 image_propose 排队，后续工具暂停且逐个确认不生图
      {
        var generationCalls = 0;
        final service = ImageGenService(
          clientFactory: () => MockClient((request) async {
            generationCalls++;
            return http.Response(
              jsonEncode({
                'data': [
                  {'b64_json': agentTestTinyPngBase64},
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }),
        );
        final env = await openAgentTestEnv(imageGenService: service);
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('queue-1', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '雨夜街道',
                'usage': 'background',
              }),
              agentCall('queue-2', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '室内灯光',
                'usage': 'background',
              }),
              agentCall('queue-3', 'story_patch', {'operations': <Object?>[]}),
            ],
          ),
          (_) async => agentTurn(text: '已跳过排队提议，继续完成'),
        ]);
        final controller = env.controller(
          adapter,
          settings: testAiSettings(imageEnabled: true),
        );
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('生成两张背景');

        final tools = agentToolMessages(controller);
        expect(tools, hasLength(3));
        final first = jsonDecode(tools[0].text) as Map<String, Object?>;
        final second = jsonDecode(tools[1].text) as Map<String, Object?>;
        expect(first['status'], 'awaiting_user_confirmation');
        expect(second['status'], 'queued_for_user_confirmation');
        expect(second['queuePosition'], 1);
        expect(tools[2].text, contains('PAUSED_FOR_IMAGE_CONFIRMATION'));
        expect(generationCalls, 0);
        expect(env.workspace.revision, 0);
        final firstProposal = controller.pendingImageProposal!;
        final secondId = second['proposalId'] as String;
        expect(secondId, isNot(firstProposal.proposalId));
        expect(
          controller.state,
          BuiltinAgentRunState.awaitingImageConfirmation,
        );

        final result = await controller.confirmPendingProposal(
          confirmationFingerprint: firstProposal.confirmationFingerprint,
          requestId: 'req-queue-1',
          continueRun: false,
        );
        expect(result.success, isTrue);
        expect(generationCalls, 1);
        expect(adapter.callCount, 1);
        // 生成完成后应保留第一张结果供用户决定是否采用，不能立即被下一条提议覆盖。
        expect(controller.state, BuiltinAgentRunState.idle);
        expect(
          controller.activeImageProposal?.proposalId,
          firstProposal.proposalId,
        );
        expect(
          controller.activeImageProposal?.status,
          ImageProposalStatus.completed,
        );
        expect(controller.pendingImageProposal, isNull);
        expect(
          controller.pendingCandidates.any(
            (c) => c.id == firstProposal.proposalId,
          ),
          isFalse,
        );

        final adopted = await controller.adoptGeneratedImage(
          proposalId: firstProposal.proposalId,
          imageIndex: 0,
          continueRun: false,
        );
        expect(adopted, isNotNull);
        expect(
          controller.state,
          BuiltinAgentRunState.awaitingImageConfirmation,
        );
        expect(controller.pendingImageProposal?.proposalId, secondId);
        expect(controller.activeImageProposal?.proposalId, secondId);
        expect(
          controller.pendingImageProposal?.status,
          ImageProposalStatus.pending,
        );
        expect(generationCalls, 1);

        await controller.rejectPendingProposal(reason: '测试结束');
        expect(
          controller.pendingCandidates.any((c) => c.id == secondId),
          isFalse,
        );
        expect(generationCalls, 1);
        expect(adapter.callCount, 2);
        expect(controller.state, BuiltinAgentRunState.completed);
      }
      // 场景：49.（排队失败分支）
      {
        // 失败分支：同轮仍有排队提议时，confirmPendingProposal(continueRun: true) 不抢先唤醒模型。
        final queuedEnv = await openAgentTestEnv(
          imageGenService: ImageGenService(
            clientFactory: () => MockClient((request) async {
              return http.Response(
                jsonEncode({
                  'error': {'code': 'bad_request', 'message': 'rejected'},
                }),
                400,
                headers: const {'content-type': 'application/json'},
              );
            }),
          ),
        );
        final queuedAdapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('q-1', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '图一',
                'usage': 'background',
              }),
              agentCall('q-2', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '图二',
                'usage': 'background',
              }),
            ],
          ),
        ]);
        final queuedController = queuedEnv.controller(
          queuedAdapter,
          settings: testAiSettings(imageEnabled: true),
        );
        queuedController.attachSession(queuedEnv.writeSession());
        await queuedController.sendUserMessage('生成两张图');

        final firstQueued = queuedController.pendingImageProposal!;
        final failedQueued = await queuedController.confirmPendingProposal(
          confirmationFingerprint: firstQueued.confirmationFingerprint,
          requestId: 'req-q-fail',
          continueRun: true,
        );
        expect(failedQueued.success, isFalse);
        expect(queuedAdapter.callCount, 1);
        expect(queuedController.state, BuiltinAgentRunState.idle);
      }
      // 场景：54. 认证失败终止分支推进排队生图提议
      {
        final env = await openAgentTestEnv(
          imageGenService: ImageGenService(
            clientFactory: () => MockClient(
              (request) async => http.Response(
                jsonEncode({
                  'error': {
                    'code': 'invalid_api_key',
                    'message': 'unauthorized',
                  },
                }),
                401,
                headers: const {'content-type': 'application/json'},
              ),
            ),
          ),
        );
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('img-q-auth-1', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '图一',
                'usage': 'background',
              }),
              agentCall('img-q-auth-2', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '图二',
                'usage': 'background',
              }),
            ],
          ),
        ]);
        final controller = env.controller(
          adapter,
          settings: testAiSettings(imageEnabled: true),
        );
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('生成两张图');
        final first = controller.pendingImageProposal!;
        final failed = await controller.confirmPendingProposal(
          confirmationFingerprint: first.confirmationFingerprint,
          requestId: 'req-auth-queue',
        );
        expect(failed.success, isFalse);
        expect(controller.pendingImageProposal?.prompt, '图二');
        expect(
          controller.state,
          BuiltinAgentRunState.awaitingImageConfirmation,
        );
      }
    });

    test('待确认态门控：缺 Key 保留可重试、等待态禁止清空、停止后可清空', () async {
      // 场景：23. 等待确认时禁止清空对话，停止后可清空
      {
        final stopEnv = await openAgentTestEnv();
        final stopAdapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('img-stop', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '待确认',
                'usage': 'background',
              }),
            ],
          ),
        ]);
        final stopController = stopEnv.controller(
          stopAdapter,
          settings: testAiSettings(imageEnabled: true),
        );
        stopController.attachSession(stopEnv.writeSession());
        await stopController.sendUserMessage('生成待确认图');
        expect(stopController.activeImageProposal, isNotNull);
        stopController.stop();
        expect(stopController.pendingImageProposal, isNull);
        expect(stopController.activeImageProposal, isNull);
        expect(stopController.state, BuiltinAgentRunState.stopped);

        final clearController = stopEnv.controller(
          FakeChatModelAdapter([
            (_) async => agentTurn(
              toolCalls: [
                agentCall('img-clear', 'image_propose', {
                  'targetBeatRef': 'b1',
                  'prompt': '待确认清空',
                  'usage': 'background',
                }),
              ],
            ),
          ]),
          settings: testAiSettings(imageEnabled: true),
        );
        clearController.attachSession(stopEnv.writeSession());
        await clearController.sendUserMessage('生成待确认清空图');
        expect(clearController.activeImageProposal, isNotNull);
        await clearController.clearConversation();
        expect(clearController.activeImageProposal, isNotNull);
        expect(clearController.canManageConversations, isFalse);
        clearController.stop();
        await clearController.clearConversation();
        expect(clearController.activeImageProposal, isNull);
        expect(clearController.messages, isEmpty);
        expect(clearController.state, BuiltinAgentRunState.idle);
      }
      // 场景：50. 缺 Key 保留待确认并记录失败结果，配置后可重试确认
      {
        final env = await openAgentTestEnv(
          imageGenService: ImageGenService(
            clientFactory: () => MockClient(
              (request) async => http.Response(
                jsonEncode({
                  'data': [
                    {'b64_json': agentTestTinyPngBase64},
                  ],
                }),
                200,
                headers: const {'content-type': 'application/json'},
              ),
            ),
          ),
        );
        final adapter = FakeChatModelAdapter([
          (_) async => agentTurn(
            toolCalls: [
              agentCall('img-key', 'image_propose', {
                'targetBeatRef': 'b1',
                'prompt': '缺 Key 测试',
                'usage': 'background',
              }),
            ],
          ),
        ]);
        var hasKey = false;
        final controller = env.controller(
          adapter,
          settings: testAiSettings(imageEnabled: true),
          imageApiKeyProvider: () async => hasKey ? 'image-key' : null,
        );
        controller.attachSession(env.writeSession());
        await controller.sendUserMessage('生成一张图');
        final proposal = controller.pendingImageProposal!;
        final failed = await controller.confirmPendingProposal(
          confirmationFingerprint: proposal.confirmationFingerprint,
          requestId: 'req-no-key',
        );
        expect(failed.success, isFalse);
        expect(failed.failure?.errorCode, 'MISSING_API_KEY');
        expect(controller.lastImageGenResult, same(failed));
        expect(
          controller.pendingImageProposal?.proposalId,
          proposal.proposalId,
        );
        expect(
          controller.state,
          BuiltinAgentRunState.awaitingImageConfirmation,
        );

        hasKey = true;
        final confirmed = await controller.confirmPendingProposal(
          confirmationFingerprint: proposal.confirmationFingerprint,
          requestId: 'req-with-key',
        );
        expect(confirmed.success, isTrue);
        expect(controller.lastGeneratedImages, hasLength(1));
      }
    });
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const String _apiKey = 'sk-test-secret-key';

/// 合法的最小 4×4 纯红 PNG，与适配层内置探测图一致。
const String _tinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEElEQVR4nGP4z8'
    'AARwzEcQCukw/x0F8jngAAAABJRU5ErkJggg==';

Future<HttpServer> _startServer(
  Future<void> Function(HttpRequest request) onRequest,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() async {
    await server.close(force: true);
  });
  server.listen((request) async {
    try {
      await onRequest(request);
    } catch (_) {
      // 测试处理器异常时兜底返回 500，避免连接悬挂。
      try {
        request.response.statusCode = 500;
        await request.response.close();
      } catch (_) {
        // 连接已关闭时忽略清理失败。
      }
    }
  });
  return server;
}

AiChatConfig _config(
  HttpServer server, {
  String modelId = '',
  bool allowLanHttp = true,
}) => AiChatConfig(
  activeProviderId: 'default',
  providers: [
    AiChatProviderProfile(
      id: 'default',
      name: 'Default',
      baseUrl: 'http://127.0.0.1:${server.port}/v1',
      activeModelId: modelId,
      allowLanHttp: allowLanHttp,
    ),
  ],
);

Future<Map<String, Object?>> _readJsonBody(HttpRequest request) async {
  final raw = await utf8.decoder.bind(request).join();
  return (jsonDecode(raw) as Map).cast<String, Object?>();
}

Future<void> _writeJson(
  HttpResponse response,
  Object body, {
  int statusCode = 200,
}) async {
  response.statusCode = statusCode;
  response.headers.set(
    HttpHeaders.contentTypeHeader,
    'application/json; charset=utf-8',
  );
  response.write(jsonEncode(body));
  await response.close();
}

Future<void> _writeSse(
  HttpResponse response,
  List<Map<String, Object?>> chunks,
) async {
  response.statusCode = 200;
  response.headers.set(
    HttpHeaders.contentTypeHeader,
    'text/event-stream; charset=utf-8',
  );
  response.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
  for (final chunk in chunks) {
    response.write('data: ${jsonEncode(chunk)}\n\n');
  }
  response.write('data: [DONE]\n\n');
  await response.close();
}

Map<String, Object?> _chunk({
  String? content,
  List<Map<String, Object?>>? toolCalls,
  String? finishReason,
  Map<String, Object?>? usage,
  bool includeRole = false,
}) {
  final delta = <String, Object?>{};
  if (includeRole) delta['role'] = 'assistant';
  if (content != null) delta['content'] = content;
  if (toolCalls != null) delta['tool_calls'] = toolCalls;
  return <String, Object?>{
    'id': 'chatcmpl-test',
    'object': 'chat.completion.chunk',
    'created': 1700000000,
    'model': 'test-model',
    'choices': <Map<String, Object?>>[
      <String, Object?>{
        'index': 0,
        'delta': delta,
        'finish_reason': finishReason,
      },
    ],
    'usage': ?usage,
  };
}

List<Map<String, Object?>> _textStream(
  List<String> fragments, {
  String? finishReason = 'stop',
  Map<String, Object?>? usage,
}) {
  final chunks = <Map<String, Object?>>[];
  for (var index = 0; index < fragments.length; index++) {
    chunks.add(_chunk(includeRole: index == 0, content: fragments[index]));
  }
  chunks.add(_chunk(finishReason: finishReason, usage: usage));
  return chunks;
}

List<Map<String, Object?>> _toolCallStream({
  required String callId,
  required String toolName,
  required List<String> argumentFragments,
  Map<String, Object?>? usage,
}) {
  final chunks = <Map<String, Object?>>[];
  for (var index = 0; index < argumentFragments.length; index++) {
    chunks.add(
      _chunk(
        includeRole: index == 0,
        toolCalls: <Map<String, Object?>>[
          <String, Object?>{
            'index': 0,
            if (index == 0) 'id': callId,
            if (index == 0) 'type': 'function',
            'function': <String, Object?>{
              if (index == 0) 'name': toolName,
              'arguments': argumentFragments[index],
            },
          },
        ],
      ),
    );
  }
  chunks.add(_chunk(finishReason: 'tool_calls', usage: usage));
  return chunks;
}

List<Map<String, Object?>> _messageList(Map<String, Object?> body) =>
    (body['messages'] as List)
        .map((item) => (item as Map).cast<String, Object?>())
        .toList(growable: false);

void main() {
  const adapter = DartanticChatModelAdapter();

  group('discoverModels', () {
    test('单候选模型自动选中并携带 Bearer Key', () async {
      String? authHeader;
      final server = await _startServer((request) async {
        expect(request.method, 'GET');
        expect(request.uri.path, '/v1/models');
        authHeader = request.headers.value(HttpHeaders.authorizationHeader);
        await _writeJson(request.response, <String, Object?>{
          'object': 'list',
          'data': <Object?>[
            <String, Object?>{'id': 'solo-model', 'object': 'model'},
          ],
        });
      });

      final result = await adapter.discoverModels(
        config: _config(server),
        apiKey: _apiKey,
      );

      expect(authHeader, 'Bearer $_apiKey');
      expect(result.candidates, <String>['solo-model']);
      expect(result.selectedModel, 'solo-model');
      expect(result.needsSelection, isFalse);
      expect(result.listUnavailable, isFalse);
      expect(result.diagnosticMessage, isNull);
      expect(result.requestCount, 1);
    });

    test('优先采用网关声明的默认模型', () async {
      final server = await _startServer((request) async {
        await _writeJson(request.response, <String, Object?>{
          'data': <Object?>[
            <String, Object?>{'id': 'alpha-one'},
            <String, Object?>{'id': 'alpha-two'},
            <String, Object?>{'id': 'alpha-three'},
          ],
          'default_model': 'alpha-two',
        });
      });

      final result = await adapter.discoverModels(
        config: _config(server),
        apiKey: _apiKey,
      );

      expect(result.candidates, <String>[
        'alpha-one',
        'alpha-two',
        'alpha-three',
      ]);
      expect(result.selectedModel, 'alpha-two');
      expect(result.needsSelection, isFalse);
      expect(result.requestCount, 1);
    });

    test('尊重用户已选模型', () async {
      final server = await _startServer((request) async {
        await _writeJson(request.response, <String, Object?>{
          'data': <Object?>[
            <String, Object?>{'id': 'alpha-one'},
            <String, Object?>{'id': 'alpha-two'},
          ],
          'default_model': 'alpha-two',
        });
      });

      final result = await adapter.discoverModels(
        config: _config(server, modelId: 'alpha-one'),
        apiKey: _apiKey,
      );

      expect(result.selectedModel, 'alpha-one');
      expect(result.needsSelection, isFalse);
    });

    test('多个未知候选返回 needsSelection 且不擅自调用', () async {
      var requests = 0;
      final server = await _startServer((request) async {
        requests++;
        await _writeJson(request.response, <String, Object?>{
          'data': <Object?>[
            <String, Object?>{'id': 'alpha-model-a'},
            <String, Object?>{'id': 'beta-model-b'},
          ],
        });
      });

      final result = await adapter.discoverModels(
        config: _config(server),
        apiKey: _apiKey,
      );

      expect(requests, 1);
      expect(result.candidates, <String>['alpha-model-a', 'beta-model-b']);
      expect(result.selectedModel, isNull);
      expect(result.needsSelection, isTrue);
      expect(result.listUnavailable, isFalse);
      expect(result.requestCount, 1);
    });

    test('模型列表 404 时降级并保留手动模型 ID', () async {
      final server = await _startServer((request) async {
        request.response.statusCode = 404;
        request.response.write('not found');
        await request.response.close();
      });

      final result = await adapter.discoverModels(
        config: _config(server, modelId: 'manual-model'),
        apiKey: _apiKey,
      );

      expect(result.listUnavailable, isTrue);
      expect(result.selectedModel, 'manual-model');
      expect(result.needsSelection, isFalse);
      expect(result.candidates, isEmpty);
      expect(result.diagnosticMessage, contains('手动填写模型 ID'));
      expect(result.requestCount, 1);
    });

    test('401 映射为 authFailed', () async {
      final server = await _startServer((request) async {
        await _writeJson(request.response, <String, Object?>{
          'error': <String, Object?>{
            'message': 'Incorrect API key provided: $_apiKey',
          },
        }, statusCode: 401);
      });

      try {
        await adapter.discoverModels(config: _config(server), apiKey: _apiKey);
        fail('应当抛出 ChatModelException');
      } on ChatModelException catch (error) {
        expect(error.category, ChatModelErrorCategory.authFailed);
        expect(error.statusCode, 401);
        expect(error.message, isNot(contains(_apiKey)));
        expect(error.toString(), isNot(contains(_apiKey)));
      }
    });

    test('429 映射为 rateLimited 且标记可重试', () async {
      final server = await _startServer((request) async {
        await _writeJson(request.response, <String, Object?>{
          'error': <String, Object?>{'message': 'rate limited'},
        }, statusCode: 429);
      });

      try {
        await adapter.discoverModels(config: _config(server), apiKey: _apiKey);
        fail('应当抛出 ChatModelException');
      } on ChatModelException catch (error) {
        expect(error.category, ChatModelErrorCategory.rateLimited);
        expect(error.statusCode, 429);
        expect(error.retryable, isTrue);
      }
    });
  });

  group('probeCapabilities', () {
    test('鉴权、工具往返与识图全通过并生成能力缓存', () async {
      final requestBodies = <Map<String, Object?>>[];
      final server = await _startServer((request) async {
        expect(request.method, 'POST');
        expect(request.uri.path, '/v1/chat/completions');
        final body = await _readJsonBody(request);
        requestBodies.add(body);
        final messages = _messageList(body);
        final lastRole = messages.isEmpty ? null : messages.last['role'];
        if (lastRole == 'tool') {
          await _writeSse(request.response, _textStream(<String>['工具结果已收到']));
          return;
        }
        final tools = body['tools'];
        final hasTools = tools is List && tools.isNotEmpty;
        if (hasTools) {
          await _writeSse(
            request.response,
            _toolCallStream(
              callId: 'call_probe_1',
              toolName: 'echo_probe',
              argumentFragments: <String>['{"token":"ping"}'],
            ),
          );
          return;
        }
        await _writeSse(request.response, _textStream(<String>['图片主要颜色为红色']));
      });

      final result = await adapter.probeCapabilities(
        config: _config(server, modelId: 'probe-model'),
        apiKey: _apiKey,
      );

      expect(result.baseUrl, 'http://127.0.0.1:${server.port}/v1');
      expect(result.resolvedModel, 'probe-model');
      expect(result.authOk, isTrue);
      expect(result.toolsOk, isTrue);
      expect(result.visionOk, isTrue);
      expect(result.errorCategory, isNull);
      expect(result.errorSummary, isNull);
      expect(result.requestCount, 3);
      expect(result.testedAt.isUtc, isTrue);

      expect(requestBodies, hasLength(3));
      expect(requestBodies[0]['tools'], isA<List<Object?>>());
      expect((requestBodies[0]['tools']! as List<Object?>), isNotEmpty);

      final secondMessages = _messageList(requestBodies[1]);
      expect(secondMessages.last['role'], 'tool');
      expect(secondMessages.last['tool_call_id'], 'call_probe_1');

      final visionMessages = _messageList(requestBodies[2]);
      final visionContent = visionMessages.last['content'];
      expect(visionContent, isA<List<Object?>>());
      final parts = (visionContent! as List<Object?>)
          .map((item) => (item as Map).cast<String, Object?>())
          .toList(growable: false);
      final imagePart = parts.firstWhere((part) => part['type'] == 'image_url');
      final imageUrl = (imagePart['image_url']! as Map).cast<String, Object?>();
      expect(imageUrl['url'], 'data:image/png;base64,$_tinyPngBase64');

      final cache = result.toCapabilityCache();
      expect(cache.baseUrl, result.baseUrl);
      expect(cache.modelId, 'probe-model');
      expect(cache.authOk, isTrue);
      expect(cache.toolsOk, isTrue);
      expect(cache.visionOk, isTrue);
      expect(cache.testedAt, result.testedAt);
      expect(cache.errorSummary, isNull);
    });

    test('不支持工具时降级为 authOk=true, toolsOk=false 并继续识图探测', () async {
      var requests = 0;
      final server = await _startServer((request) async {
        requests++;
        final body = await _readJsonBody(request);
        final tools = body['tools'];
        if (tools is List && tools.isNotEmpty) {
          await _writeJson(request.response, <String, Object?>{
            'error': <String, Object?>{
              'message': 'tools are not supported by this model',
              'type': 'invalid_request_error',
              'code': 'unsupported_parameter',
            },
          }, statusCode: 400);
          return;
        }
        await _writeSse(request.response, _textStream(<String>['red']));
      });

      final result = await adapter.probeCapabilities(
        config: _config(server, modelId: 'text-only-model'),
        apiKey: _apiKey,
      );

      expect(requests, 2);
      expect(result.authOk, isTrue);
      expect(result.toolsOk, isFalse);
      expect(result.visionOk, isTrue);
      expect(result.errorCategory, isNull);
      expect(result.errorSummary, isNull);
      expect(result.requestCount, 2);
    });

    test('不支持视觉时降级为 authOk=true, visionOk=false', () async {
      var requests = 0;
      final server = await _startServer((request) async {
        requests++;
        final body = await _readJsonBody(request);
        final messages = _messageList(body);
        final lastRole = messages.last['role'];
        if (lastRole == 'tool') {
          await _writeSse(request.response, _textStream(<String>['echo done']));
          return;
        }
        final tools = body['tools'];
        if (tools is List && tools.isNotEmpty) {
          await _writeSse(
            request.response,
            _toolCallStream(
              callId: 'call_probe_2',
              toolName: 'echo_probe',
              argumentFragments: <String>['{"token":"ping"}'],
            ),
          );
          return;
        }
        await _writeJson(request.response, <String, Object?>{
          'error': <String, Object?>{
            'message': 'image input is not supported by this model',
            'type': 'invalid_request_error',
            'code': 'unsupported_content',
          },
        }, statusCode: 400);
      });

      final result = await adapter.probeCapabilities(
        config: _config(server, modelId: 'text-only-model'),
        apiKey: _apiKey,
      );

      expect(requests, 3);
      expect(result.authOk, isTrue);
      expect(result.toolsOk, isTrue);
      expect(result.visionOk, isFalse);
      expect(result.errorCategory, isNull);
      expect(result.errorSummary, isNull);
      expect(result.requestCount, 3);
    });

    test('401 立即停止后续探测且错误文本不包含明文 API Key', () async {
      var requests = 0;
      final server = await _startServer((request) async {
        requests++;
        await _writeJson(request.response, <String, Object?>{
          'error': <String, Object?>{
            'message': 'Incorrect API key provided: $_apiKey',
            'type': 'invalid_request_error',
            'code': 'invalid_api_key',
          },
        }, statusCode: 401);
      });

      final result = await adapter.probeCapabilities(
        config: _config(server, modelId: 'probe-model'),
        apiKey: _apiKey,
      );

      expect(requests, 1);
      expect(result.authOk, isFalse);
      expect(result.toolsOk, isFalse);
      expect(result.visionOk, isFalse);
      expect(result.errorCategory, ChatModelErrorCategory.authFailed);
      expect(result.errorSummary, isNotNull);
      expect(result.errorSummary, isNot(contains(_apiKey)));
      expect(result.errorSummary, isNot(contains('Bearer')));
      expect(result.requestCount, 1);
    });
  });

  group('sendTurn', () {
    test('聚合流式文本与用量并记录请求数', () async {
      Map<String, Object?>? capturedBody;
      String? authHeader;
      final server = await _startServer((request) async {
        authHeader = request.headers.value(HttpHeaders.authorizationHeader);
        capturedBody = await _readJsonBody(request);
        await _writeSse(
          request.response,
          _textStream(
            <String>['你好', '，世界'],
            usage: <String, Object?>{
              'prompt_tokens': 12,
              'completion_tokens': 7,
              'total_tokens': 19,
            },
          ),
        );
      });

      final result = await adapter.sendTurn(
        ChatTurnRequest(
          config: _config(server, modelId: 'demo-model'),
          apiKey: _apiKey,
          messages: <AgentChatMessage>[
            AgentChatMessage.system('你是助手'),
            AgentChatMessage.user('你好'),
          ],
          temperature: 0.2,
          maxTokens: 128,
        ),
      );

      expect(authHeader, 'Bearer $_apiKey');
      expect(capturedBody?['model'], 'demo-model');
      expect(capturedBody?['temperature'], 0.2);
      expect(capturedBody?['max_completion_tokens'], 128);
      expect(result.text, '你好，世界');
      expect(result.toolCalls, isEmpty);
      expect(result.usage.isKnown, isTrue);
      expect(result.usage.promptTokens, 12);
      expect(result.usage.completionTokens, 7);
      expect(result.usage.totalTokens, 19);
      expect(result.requestCount, 1);
      expect(result.modelId, 'demo-model');
      expect(result.finishReason, 'stop');
    });

    test('无 usage 返回时 isKnown 为 false 且 requestCount 为 1', () async {
      final server = await _startServer((request) async {
        await _writeSse(request.response, _textStream(<String>['plain reply']));
      });

      final result = await adapter.sendTurn(
        ChatTurnRequest(
          config: _config(server, modelId: 'plain-model'),
          apiKey: _apiKey,
          messages: <AgentChatMessage>[AgentChatMessage.user('hi')],
        ),
      );

      expect(result.text, 'plain reply');
      expect(result.usage.isKnown, isFalse);
      expect(result.usage.promptTokens, isNull);
      expect(result.requestCount, 1);
    });

    test('聚合流式工具调用且不丢失不重复', () async {
      final requestBodies = <Map<String, Object?>>[];
      final server = await _startServer((request) async {
        requestBodies.add(await _readJsonBody(request));
        await _writeSse(
          request.response,
          _toolCallStream(
            callId: 'call_aggregate',
            toolName: 'echo_probe',
            argumentFragments: <String>['{"token":', '"ping"}'],
            usage: <String, Object?>{
              'prompt_tokens': 5,
              'completion_tokens': 3,
              'total_tokens': 8,
            },
          ),
        );
      });

      final result = await adapter.sendTurn(
        ChatTurnRequest(
          config: _config(server, modelId: 'tool-model'),
          apiKey: _apiKey,
          messages: <AgentChatMessage>[AgentChatMessage.user('调用工具')],
          tools: const <AgentToolSpec>[
            AgentToolSpec(
              name: 'echo_probe',
              description: '回传 token',
              inputSchema: <String, Object?>{
                'type': 'object',
                'properties': <String, Object?>{
                  'token': <String, Object?>{'type': 'string'},
                },
                'required': <Object?>['token'],
              },
            ),
          ],
        ),
      );

      expect(requestBodies, hasLength(1));
      expect(requestBodies.single['tools'], isA<List<Object?>>());
      expect(result.text, '');
      expect(result.toolCalls, hasLength(1));
      expect(result.toolCalls.single.id, 'call_aggregate');
      expect(result.toolCalls.single.name, 'echo_probe');
      expect(result.toolCalls.single.arguments, <String, Object?>{
        'token': 'ping',
      });
      expect(result.finishReason, 'tool_calls');
      expect(result.usage.isKnown, isTrue);
      expect(result.usage.totalTokens, 8);
      expect(result.requestCount, 1);
    });

    test('图片编码为 image_url data URI 并保留工具历史消息', () async {
      Map<String, Object?>? capturedBody;
      final server = await _startServer((request) async {
        capturedBody = await _readJsonBody(request);
        await _writeSse(request.response, _textStream(<String>['ok']));
      });

      final result = await adapter.sendTurn(
        ChatTurnRequest(
          config: _config(server, modelId: 'vision-model'),
          apiKey: _apiKey,
          messages: <AgentChatMessage>[
            AgentChatMessage.user(
              '看这张图',
              images: <AgentImageAttachment>[
                AgentImageAttachment(
                  bytes: base64Decode(_tinyPngBase64),
                  mimeType: 'image/png',
                  label: 'probe.png',
                  frameId: 'frame-1',
                ),
              ],
            ),
            AgentChatMessage.assistant(
              '',
              toolCalls: <AgentToolCall>[
                AgentToolCall(
                  id: 'call_history',
                  name: 'echo_probe',
                  arguments: <String, Object?>{'token': 'abc'},
                ),
              ],
            ),
            AgentChatMessage.tool(
              toolCallId: 'call_history',
              toolName: 'echo_probe',
              content: '{"echo":"abc"}',
            ),
          ],
        ),
      );

      expect(result.text, 'ok');
      final messages = _messageList(capturedBody!);
      expect(messages, hasLength(3));

      final userContent = messages[0]['content'];
      expect(userContent, isA<List<Object?>>());
      final parts = (userContent! as List<Object?>)
          .map((item) => (item as Map).cast<String, Object?>())
          .toList(growable: false);
      final imagePart = parts.firstWhere((part) => part['type'] == 'image_url');
      final imageUrl = (imagePart['image_url']! as Map).cast<String, Object?>();
      expect(imageUrl['url'], 'data:image/png;base64,$_tinyPngBase64');
      expect(
        parts.any((part) => part['type'] == 'text' && part['text'] == '看这张图'),
        isTrue,
      );

      final assistant = messages[1];
      expect(assistant['role'], 'assistant');
      final toolCalls = (assistant['tool_calls']! as List<Object?>)
          .map((item) => (item as Map).cast<String, Object?>())
          .toList(growable: false);
      expect(toolCalls, hasLength(1));
      expect(toolCalls.single['id'], 'call_history');
      final function = (toolCalls.single['function']! as Map)
          .cast<String, Object?>();
      expect(function['name'], 'echo_probe');
      expect(jsonDecode(function['arguments']! as String), <String, Object?>{
        'token': 'abc',
      });

      final toolMessage = messages[2];
      expect(toolMessage['role'], 'tool');
      expect(toolMessage['tool_call_id'], 'call_history');
      expect(toolMessage['content'], '{"echo":"abc"}');
    });

    test('取消令牌中断在途请求并返回 cancelled', () async {
      final received = Completer<void>();
      final release = Completer<void>();
      final server = await _startServer((request) async {
        await request.drain<void>();
        request.response.statusCode = 200;
        request.response.headers.set(
          HttpHeaders.contentTypeHeader,
          'text/event-stream; charset=utf-8',
        );
        request.response.write(
          'data: ${jsonEncode(_chunk(includeRole: true, content: '部分'))}\n\n',
        );
        await request.response.flush();
        if (!received.isCompleted) received.complete();
        await release.future;
        try {
          await request.response.close();
        } catch (_) {
          // 客户端中断后连接可能已关闭。
        }
      });

      final token = AiCancelToken();
      try {
        final future = adapter.sendTurn(
          ChatTurnRequest(
            config: _config(server, modelId: 'cancel-model'),
            apiKey: _apiKey,
            messages: <AgentChatMessage>[AgentChatMessage.user('你好')],
            cancelToken: token,
          ),
        );
        await received.future.timeout(const Duration(seconds: 5));
        token.cancel();
        await expectLater(
          future.timeout(const Duration(seconds: 5)),
          throwsA(
            isA<ChatModelException>().having(
              (error) => error.category,
              'category',
              ChatModelErrorCategory.cancelled,
            ),
          ),
        );
      } finally {
        if (!release.isCompleted) release.complete();
      }
    });

    test('已取消的令牌在发送前直接失败', () async {
      final token = AiCancelToken()..cancel();
      await expectLater(
        adapter.sendTurn(
          ChatTurnRequest(
            config: const AiChatConfig(
              activeProviderId: 'default',
              providers: [
                AiChatProviderProfile(
                  id: 'default',
                  name: 'Default',
                  baseUrl: 'http://127.0.0.1:1/v1',
                  activeModelId: 'never-called',
                  allowLanHttp: true,
                ),
              ],
            ),
            apiKey: _apiKey,
            cancelToken: token,
          ),
        ),
        throwsA(
          isA<ChatModelException>().having(
            (error) => error.category,
            'category',
            ChatModelErrorCategory.cancelled,
          ),
        ),
      );
    });
  });

  group('安全边界', () {
    test('公网明文 HTTP 被拒绝，即使 allowLanHttp 为 true', () async {
      for (final allowLanHttp in <bool>[false, true]) {
        await expectLater(
          adapter.discoverModels(
            config: AiChatConfig(
              activeProviderId: 'default',
              providers: [
                AiChatProviderProfile(
                  id: 'default',
                  name: 'Default',
                  baseUrl: 'http://example.com/v1',
                  allowLanHttp: allowLanHttp,
                ),
              ],
            ),
            apiKey: _apiKey,
          ),
          throwsA(
            isA<ChatModelException>().having(
              (error) => error.category,
              'category',
              ChatModelErrorCategory.invalidUrl,
            ),
          ),
        );
      }
    });

    test('显式 allowLanHttp 为 true 时放行局域网明文地址', () async {
      var calls = 0;
      final adapterWithMock = DartanticChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          calls++;
          expect(request.url.toString(), 'http://192.168.1.20:8080/v1/models');
          expect(request.headers['Authorization'], 'Bearer $_apiKey');
          return http.Response(
            jsonEncode(<String, Object?>{
              'data': <Object?>[
                <String, Object?>{'id': 'lan-model'},
              ],
            }),
            200,
            headers: <String, String>{
              HttpHeaders.contentTypeHeader: 'application/json',
            },
          );
        }),
      );

      final result = await adapterWithMock.discoverModels(
        config: const AiChatConfig(
          activeProviderId: 'default',
          providers: [
            AiChatProviderProfile(
              id: 'default',
              name: 'Default',
              baseUrl: 'http://192.168.1.20:8080/v1',
              allowLanHttp: true,
            ),
          ],
        ),
        apiKey: _apiKey,
      );

      expect(calls, 1);
      expect(result.selectedModel, 'lan-model');
    });

    test('局域网明文地址未开启 allowLanHttp 时在请求前被拒绝', () async {
      var calls = 0;
      final adapterWithMock = DartanticChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          calls++;
          return http.Response('{}', 200);
        }),
      );

      await expectLater(
        adapterWithMock.discoverModels(
          config: const AiChatConfig(
            activeProviderId: 'default',
            providers: [
              AiChatProviderProfile(
                id: 'default',
                name: 'Default',
                baseUrl: 'http://192.168.1.20:8080/v1',
                allowLanHttp: false,
              ),
            ],
          ),
          apiKey: _apiKey,
        ),
        throwsA(
          isA<ChatModelException>().having(
            (error) => error.category,
            'category',
            ChatModelErrorCategory.invalidUrl,
          ),
        ),
      );
      expect(calls, 0);
    });

    test('GuardedAiHttpClient 拒绝向非配置源发送请求', () async {
      var innerCalls = 0;
      final guard = GuardedAiHttpClient(
        allowedBaseUri: Uri.parse('https://allowed.example/v1'),
        inner: MockClient((request) async {
          innerCalls++;
          return http.Response('{}', 200);
        }),
      );
      addTearDown(guard.close);

      await expectLater(
        guard.get(
          Uri.parse('https://evil.example/collect'),
          headers: <String, String>{'Authorization': 'Bearer $_apiKey'},
        ),
        throwsA(
          isA<ChatModelException>().having(
            (error) => error.category,
            'category',
            ChatModelErrorCategory.invalidUrl,
          ),
        ),
      );
      expect(innerCalls, 0);
    });

    test('遇到 302 跨源重定向拒绝跟随且不向第三方发送 Bearer Key', () async {
      var thirdPartyRequests = 0;
      String? thirdPartyAuth;
      final thirdParty = await _startServer((request) async {
        thirdPartyRequests++;
        thirdPartyAuth = request.headers.value(HttpHeaders.authorizationHeader);
        await _writeJson(request.response, <String, Object?>{'ok': true});
      });
      final allowed = await _startServer((request) async {
        request.response.statusCode = 302;
        request.response.headers.set(
          HttpHeaders.locationHeader,
          'http://127.0.0.1:${thirdParty.port}/steal',
        );
        await request.response.close();
      });

      try {
        await adapter.discoverModels(config: _config(allowed), apiKey: _apiKey);
        fail('应当拒绝跨源重定向');
      } on ChatModelException catch (error) {
        expect(error.category, ChatModelErrorCategory.invalidUrl);
        expect(error.statusCode, 302);
        expect(error.rawCode, 'redirect_blocked');
        expect(error.message, isNot(contains(_apiKey)));
      }

      expect(thirdPartyRequests, 0);
      expect(thirdPartyAuth, isNull);
    });

    test('兼容 SSE 续传分片重复携带相同 tool_call id 与空 finish_reason', () async {
      final server = await _startServer((request) async {
        request.response.statusCode = 200;
        request.response.headers.set(
          HttpHeaders.contentTypeHeader,
          'text/event-stream; charset=utf-8',
        );
        final chunks = <String>[
          jsonEncode(<String, Object?>{
            'id': 'chatcmpl-dup-id',
            'object': 'chat.completion.chunk',
            'created': 1700000000,
            'model': 'deepseek-compat',
            'choices': <Object?>[
              <String, Object?>{
                'index': 0,
                'delta': <String, Object?>{
                  'role': 'assistant',
                  'tool_calls': <Object?>[
                    <String, Object?>{
                      'index': 0,
                      'id': 'call_repeat_1',
                      'type': 'function',
                      'function': <String, Object?>{'name': 'echo_probe'},
                    },
                  ],
                },
                'finish_reason': '',
              },
            ],
          }),
          jsonEncode(<String, Object?>{
            'id': 'chatcmpl-dup-id',
            'object': 'chat.completion.chunk',
            'created': 1700000000,
            'model': 'deepseek-compat',
            'choices': <Object?>[
              <String, Object?>{
                'index': 0,
                'delta': <String, Object?>{
                  'role': 'assistant',
                  'tool_calls': <Object?>[
                    <String, Object?>{
                      'index': 0,
                      'id': 'call_repeat_1',
                      'type': 'function',
                      'function': <String, Object?>{
                        'arguments': '{"token":"ping',
                      },
                    },
                  ],
                },
                'finish_reason': '',
              },
            ],
          }),
          jsonEncode(<String, Object?>{
            'id': 'chatcmpl-dup-id',
            'object': 'chat.completion.chunk',
            'created': 1700000000,
            'model': 'deepseek-compat',
            'choices': <Object?>[
              <String, Object?>{
                'index': 0,
                'delta': <String, Object?>{
                  'role': 'assistant',
                  'tool_calls': <Object?>[
                    <String, Object?>{
                      'index': 0,
                      'id': 'call_repeat_1',
                      'type': 'function',
                      'function': <String, Object?>{'arguments': '"}'},
                    },
                  ],
                },
                'finish_reason': '',
              },
            ],
          }),
          jsonEncode(<String, Object?>{
            'id': 'chatcmpl-dup-id',
            'object': 'chat.completion.chunk',
            'created': 1700000000,
            'model': 'deepseek-compat',
            'choices': <Object?>[
              <String, Object?>{
                'index': 0,
                'delta': <String, Object?>{'role': 'assistant'},
                'finish_reason': 'tool_calls',
              },
            ],
          }),
        ];
        for (final chunk in chunks) {
          request.response.write('data: $chunk\n\n');
        }
        request.response.write('data: [DONE]\n\n');
        await request.response.close();
      });

      final turn = await adapter.sendTurn(
        ChatTurnRequest(
          config: _config(server, modelId: 'deepseek-compat'),
          apiKey: _apiKey,
          messages: <AgentChatMessage>[AgentChatMessage.user('探测工具')],
          tools: const <AgentToolSpec>[
            AgentToolSpec(
              name: 'echo_probe',
              description: 'echo',
              inputSchema: <String, Object?>{
                'type': 'object',
                'properties': <String, Object?>{
                  'token': <String, Object?>{'type': 'string'},
                },
                'required': <Object?>['token'],
              },
            ),
          ],
        ),
      );

      expect(turn.toolCalls, hasLength(1));
      expect(turn.toolCalls.first.id, 'call_repeat_1');
      expect(turn.toolCalls.first.name, 'echo_probe');
      expect(turn.toolCalls.first.arguments, <String, Object?>{
        'token': 'ping',
      });
    });
  });

  group('AgentChatMessage 展示元数据', () {
    test('displayKind 与 turnId 经 JSON 往返保留', () {
      final messages = <AgentChatMessage>[
        AgentChatMessage.user(
          '请调整节奏',
          displayKind: AgentMessageDisplayKind.userPrompt,
          turnId: 'turn-1',
        ),
        AgentChatMessage.assistant(
          '已修改',
          displayKind: AgentMessageDisplayKind.assistantText,
          turnId: 'turn-1',
        ),
        AgentChatMessage.user(
          '试播回传',
          displayKind: AgentMessageDisplayKind.previewFeedback,
          turnId: 'turn-1',
        ),
        AgentChatMessage.tool(
          toolCallId: 'call_1',
          toolName: 'story_patch',
          content: '{}',
          displayKind: AgentMessageDisplayKind.toolInternal,
          turnId: 'turn-1',
        ),
        AgentChatMessage.system(
          '内部提示',
          displayKind: AgentMessageDisplayKind.systemNotice,
          turnId: 'turn-2',
        ),
      ];
      for (final message in messages) {
        final json = jsonDecode(jsonEncode(message.toJson())) as Map;
        final restored = AgentChatMessage.fromJson(
          json.map((key, value) => MapEntry(key.toString(), value)),
        );
        expect(restored.role, message.role);
        expect(restored.text, message.text);
        expect(restored.displayKind, message.displayKind);
        expect(restored.turnId, message.turnId);
      }
    });

    test('旧 JSON 缺少展示字段时保持 null 且正常解析', () {
      final restored = AgentChatMessage.fromJson(<String, Object?>{
        'role': 'user',
        'text': '旧消息',
      });
      expect(restored.role, AgentMessageRole.user);
      expect(restored.text, '旧消息');
      expect(restored.displayKind, isNull);
      expect(restored.turnId, isNull);

      final unknownKind = AgentChatMessage.fromJson(<String, Object?>{
        'role': 'assistant',
        'text': '未知枚举',
        'displayKind': 'legacyUnknown',
        'turnId': 'turn-old',
      });
      expect(unknownKind.displayKind, isNull);
      expect(unknownKind.turnId, 'turn-old');
    });
  });

  group('模型元数据解析与思考参数注入', () {
    test('discoverModels 解析显式声明的显示名、图片与思考能力', () async {
      final server = await _startServer((request) async {
        await _writeJson(request.response, <String, Object?>{
          'data': <Object?>[
            <String, Object?>{
              'id': 'vision-reasoner',
              'name': 'Vision Reasoner',
              'architecture': <String, Object?>{
                'input_modalities': <String>['text', 'image'],
              },
              'supported_parameters': <String>['tools', 'reasoning_effort'],
            },
            <String, Object?>{
              'id': 'text-only',
              'capabilities': <String, Object?>{
                'vision': false,
                'thinking': false,
              },
            },
            <String, Object?>{'id': 'plain-model'},
          ],
        });
      });

      final result = await adapter.discoverModels(
        config: _config(server),
        apiKey: _apiKey,
      );
      expect(result.modelInfos, hasLength(3));
      expect(result.modelInfos[0].displayName, 'Vision Reasoner');
      expect(result.modelInfos[0].supportsVision, isTrue);
      expect(result.modelInfos[0].supportsThinking, isTrue);
      expect(result.modelInfos[1].supportsVision, isFalse);
      expect(result.modelInfos[1].supportsThinking, isFalse);
      expect(result.modelInfos[2].supportsVision, isNull);
      expect(result.modelInfos[2].supportsThinking, isNull);
    });

    test('sendTurn 统一注入 reasoning_effort，空值与不支持思考时不注入', () async {
      final capturedBodies = <Map<String, Object?>>[];
      final server = await _startServer((request) async {
        capturedBodies.add(await _readJsonBody(request));
        await _writeSse(request.response, _textStream(<String>['ok']));
      });

      Future<void> runWithProfile(AiModelProfile profile) async {
        await adapter.sendTurn(
          ChatTurnRequest(
            config: AiChatConfig(
              activeProviderId: 'default',
              providers: [
                AiChatProviderProfile(
                  id: 'default',
                  name: 'Default',
                  baseUrl: 'http://127.0.0.1:${server.port}/v1',
                  activeModelId: profile.modelId,
                  allowLanHttp: true,
                  modelProfiles: {profile.modelId: profile},
                ),
              ],
            ),
            apiKey: _apiKey,
            messages: [AgentChatMessage.user('hi')],
          ),
        );
      }

      await runWithProfile(
        const AiModelProfile(
          modelId: 'm-effort',
          supportsThinking: true,
          reasoningEfforts: ['low', 'high'],
          reasoningEffort: 'high',
        ),
      );
      await runWithProfile(
        const AiModelProfile(modelId: 'm-auto', supportsThinking: true),
      );
      await runWithProfile(
        const AiModelProfile(
          modelId: 'm-disabled',
          supportsThinking: false,
          reasoningEffort: 'high',
        ),
      );

      expect(capturedBodies[0]['reasoning_effort'], 'high');
      expect(capturedBodies[1].containsKey('reasoning_effort'), isFalse);
      expect(capturedBodies[2].containsKey('reasoning_effort'), isFalse);
    });

    test('sendTurn 通过 onPartialText 逐段回调累计正文且回调异常不中断聚合', () async {
      final server = await _startServer((request) async {
        await _writeSse(
          request.response,
          _textStream(<String>['你好', '，方舟', '世界']),
        );
      });
      final partials = <String>[];
      final result = await adapter.sendTurn(
        ChatTurnRequest(
          config: _config(server, modelId: 'stream-model'),
          apiKey: _apiKey,
          messages: [AgentChatMessage.user('hi')],
          onPartialText: (text) {
            partials.add(text);
            if (partials.length == 2) {
              throw StateError('ui listener boom');
            }
          },
        ),
      );

      expect(result.text, '你好，方舟世界');
      expect(partials, <String>['你好', '你好，方舟', '你好，方舟世界']);
    });
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';

import 'agent_ui_test_helpers.dart';

const String _secret = 'sk-secret-1234567890';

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

Future<void> _writeRawSse(
  HttpResponse response,
  List<Map<String, Object?>> chunks,
) async {
  response.statusCode = 200;
  response.headers.set(
    HttpHeaders.contentTypeHeader,
    'text/event-stream; charset=utf-8',
  );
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
  final delta = <String, Object?>{
    if (includeRole) 'role': 'assistant',
    'content': ?content,
    'tool_calls': ?toolCalls,
  };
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

List<Map<String, Object?>> _anthropicTextEvents(String text) =>
    <Map<String, Object?>>[
      <String, Object?>{
        'type': 'message_start',
        'message': <String, Object?>{
          'id': 'msg_1',
          'type': 'message',
          'role': 'assistant',
          'content': <Object?>[],
          'model': 'claude-sonnet-4-5',
          'usage': <String, Object?>{'input_tokens': 5, 'output_tokens': 1},
        },
      },
      <String, Object?>{
        'type': 'content_block_start',
        'index': 0,
        'content_block': <String, Object?>{'type': 'text', 'text': ''},
      },
      <String, Object?>{
        'type': 'content_block_delta',
        'index': 0,
        'delta': <String, Object?>{'type': 'text_delta', 'text': text},
      },
      <String, Object?>{'type': 'content_block_stop', 'index': 0},
      <String, Object?>{
        'type': 'message_delta',
        'delta': <String, Object?>{'stop_reason': 'end_turn'},
        'usage': <String, Object?>{'output_tokens': 3},
      },
      <String, Object?>{'type': 'message_stop'},
    ];

Map<String, Object?> _googleResponse({
  List<Map<String, Object?>> parts = const <Map<String, Object?>>[],
  String finishReason = 'STOP',
}) => <String, Object?>{
  'candidates': <Map<String, Object?>>[
    <String, Object?>{
      'content': <String, Object?>{'role': 'model', 'parts': parts},
      'finishReason': finishReason,
      'index': 0,
    },
  ],
  'usageMetadata': <String, Object?>{
    'promptTokenCount': 3,
    'candidatesTokenCount': 2,
    'totalTokenCount': 5,
  },
};

Map<String, Object?> _responseObject() => <String, Object?>{
  'id': 'resp_1',
  'object': 'response',
  'created_at': 1,
  'status': 'completed',
  'output': <Object?>[],
  'model': 'demo-model',
  'usage': <String, Object?>{
    'input_tokens': 3,
    'output_tokens': 2,
    'total_tokens': 5,
  },
};

void main() {
  const adapter = DartanticChatModelAdapter();

  group('请求地址与模型发现', () {
    test('discoverModels 候选选择、元数据解析与四协议鉴权', () async {
      var requests = 0;
      var mode = 'single';
      String? authHeader;
      http.Request? lastRequest;
      final adaptive = DartanticChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          requests++;
          lastRequest = request;
          authHeader = request.headers['Authorization'];
          switch (mode) {
            case 'single':
              return jsonResponse(<String, Object?>{
                'data': <Object?>[
                  <String, Object?>{'id': 'solo-model', 'object': 'model'},
                ],
              });
            case 'default':
              return jsonResponse(<String, Object?>{
                'data': <Object?>[
                  <String, Object?>{'id': 'alpha-one'},
                  <String, Object?>{'id': 'alpha-two'},
                  <String, Object?>{'id': 'alpha-three'},
                ],
                'default_model': 'alpha-two',
              });
            case 'active':
              return jsonResponse(<String, Object?>{
                'data': <Object?>[
                  <String, Object?>{'id': 'alpha-one'},
                  <String, Object?>{'id': 'alpha-two'},
                ],
                'default_model': 'alpha-two',
              });
            case 'unknown':
              return jsonResponse(<String, Object?>{
                'data': <Object?>[
                  <String, Object?>{'id': 'alpha-model-a'},
                  <String, Object?>{'id': 'beta-model-b'},
                ],
              });
            default:
              return jsonResponse(<String, Object?>{
                'data': <Object?>[
                  <String, Object?>{
                    'id': 'vision-reasoner',
                    'name': 'Vision Reasoner',
                    'architecture': <String, Object?>{
                      'input_modalities': <String>['text', 'image'],
                    },
                    'supported_parameters': <String>[
                      'tools',
                      'reasoning_effort',
                    ],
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
          }
        }),
      );

      Future<ModelDiscoveryResult> discover({String modelId = ''}) =>
          adaptive.discoverModels(
            config: testChatConfig(
              testProvider(
                baseUrl: 'https://api.example.com/v1',
                modelId: modelId,
              ),
            ),
            apiKey: _secret,
          );

      final single = await discover();
      expect(lastRequest?.method, 'GET');
      expect(lastRequest?.url.path, '/v1/models');
      expect(authHeader, 'Bearer $_secret');
      expect(single.candidates, <String>['solo-model']);
      expect(single.selectedModel, 'solo-model');
      expect(single.needsSelection, isFalse);
      expect(single.listUnavailable, isFalse);
      expect(single.diagnosticMessage, isNull);
      expect(single.requestCount, 1);

      mode = 'default';
      final defaultPicked = await discover();
      expect(defaultPicked.candidates, <String>[
        'alpha-one',
        'alpha-two',
        'alpha-three',
      ]);
      expect(defaultPicked.selectedModel, 'alpha-two');
      expect(defaultPicked.needsSelection, isFalse);
      expect(defaultPicked.requestCount, 1);

      final activeKept = await discover(modelId: 'alpha-one');
      expect(activeKept.selectedModel, 'alpha-one');
      expect(activeKept.needsSelection, isFalse);

      mode = 'unknown';
      final beforeUnknown = requests;
      final unknown = await discover();
      expect(requests - beforeUnknown, 1);
      expect(unknown.candidates, <String>['alpha-model-a', 'beta-model-b']);
      expect(unknown.selectedModel, isNull);
      expect(unknown.needsSelection, isTrue);
      expect(unknown.listUnavailable, isFalse);
      expect(unknown.requestCount, 1);

      mode = 'metadata';
      final metadata = await discover();
      expect(metadata.modelInfos, hasLength(3));
      expect(metadata.modelInfos[0].displayName, 'Vision Reasoner');
      expect(metadata.modelInfos[0].supportsVision, isTrue);
      expect(metadata.modelInfos[0].supportsThinking, isTrue);
      expect(metadata.modelInfos[1].supportsVision, isFalse);
      expect(metadata.modelInfos[1].supportsThinking, isFalse);
      expect(metadata.modelInfos[2].supportsVision, isNull);
      expect(metadata.modelInfos[2].supportsThinking, isNull);

      late http.Request openAiRequest;
      final openAi = MultiProtocolChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          openAiRequest = request;
          return jsonResponse(<String, Object?>{
            'data': <Map<String, Object?>>[
              <String, Object?>{'id': 'demo-model', 'name': 'Demo'},
              <String, Object?>{'id': 'demo-2'},
            ],
          });
        }),
      );
      final openAiResult = await openAi.discoverModels(
        config: testChatConfig(testProvider()),
        apiKey: _secret,
      );
      expect(openAiRequest.url.toString(), 'https://api.example.com/v1/models');
      expect(openAiRequest.headers['Authorization'], 'Bearer $_secret');
      expect(openAiResult.candidates, <String>['demo-model', 'demo-2']);

      late http.Request anthropicRequest;
      final anthropic = MultiProtocolChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          anthropicRequest = request;
          return jsonResponse(<String, Object?>{
            'data': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'claude-sonnet-4-5',
                'display_name': 'Claude Sonnet 4.5',
              },
            ],
            'has_more': false,
          });
        }),
      );
      final anthropicResult = await anthropic.discoverModels(
        config: testChatConfig(
          testProvider(
            protocol: ChatApiProtocol.anthropicMessages,
            baseUrl: 'https://api.anthropic.com',
            modelId: 'claude-sonnet-4-5',
            compat: const ChatApiCompat(anthropicVersion: '2024-01-01'),
          ),
        ),
        apiKey: _secret,
      );
      expect(
        anthropicRequest.url.toString(),
        'https://api.anthropic.com/v1/models',
      );
      expect(anthropicRequest.headers['x-api-key'], _secret);
      expect(anthropicRequest.headers['anthropic-version'], '2024-01-01');
      expect(anthropicResult.candidates, <String>['claude-sonnet-4-5']);

      late http.Request googleRequest;
      final google = MultiProtocolChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          googleRequest = request;
          return jsonResponse(<String, Object?>{
            'models': <Map<String, Object?>>[
              <String, Object?>{
                'name': 'models/gemini-2.5-flash',
                'displayName': 'Gemini 2.5 Flash',
                'inputTokenLimit': 1048576,
                'supportedGenerationMethods': <String>['generateContent'],
              },
              <String, Object?>{
                'name': 'models/gemini-invalid-limit',
                'inputTokenLimit': 0,
                'supportedGenerationMethods': <String>['generateContent'],
              },
              <String, Object?>{
                'name': 'models/embedding-001',
                'supportedGenerationMethods': <String>['embedContent'],
              },
            ],
          });
        }),
      );
      final googleResult = await google.discoverModels(
        config: testChatConfig(
          testProvider(
            protocol: ChatApiProtocol.googleGenerativeAi,
            baseUrl: 'https://generativelanguage.googleapis.com/v1beta',
            modelId: 'gemini-2.5-flash',
          ),
        ),
        apiKey: _secret,
      );
      expect(
        googleRequest.url.toString(),
        'https://generativelanguage.googleapis.com/v1beta/models',
      );
      expect(googleRequest.headers['x-goog-api-key'], _secret);
      expect(googleResult.candidates, <String>[
        'gemini-2.5-flash',
        'gemini-invalid-limit',
      ]);
      expect(googleResult.modelInfos.first.contextWindowTokens, 1048576);
      expect(googleResult.modelInfos.first.supportsVision, isNull);
      expect(googleResult.modelInfos.first.supportsThinking, isNull);
      expect(googleResult.modelInfos.last.contextWindowTokens, isNull);
    });

    test('discoverModels 404 降级与 401/429 归类脱敏', () async {
      var status = 404;
      final errorAdapter = DartanticChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          if (status == 404) {
            return http.Response('not found', 404);
          }
          if (status == 401) {
            return jsonResponse(<String, Object?>{
              'error': <String, Object?>{
                'message': 'Incorrect API key provided: $_secret',
              },
            }, status: 401);
          }
          return jsonResponse(<String, Object?>{
            'error': <String, Object?>{'message': 'rate limited'},
          }, status: 429);
        }),
      );

      final degraded = await errorAdapter.discoverModels(
        config: testChatConfig(
          testProvider(
            baseUrl: 'https://api.example.com/v1',
            modelId: 'manual-model',
          ),
        ),
        apiKey: _secret,
      );
      expect(degraded.listUnavailable, isTrue);
      expect(degraded.selectedModel, 'manual-model');
      expect(degraded.needsSelection, isFalse);
      expect(degraded.candidates, isEmpty);
      expect(degraded.diagnosticMessage, contains('手动填写模型 ID'));
      expect(degraded.requestCount, 1);

      status = 401;
      try {
        await errorAdapter.discoverModels(
          config: testChatConfig(testProvider()),
          apiKey: _secret,
        );
        fail('应当抛出 ChatModelException');
      } on ChatModelException catch (error) {
        expect(error.category, ChatModelErrorCategory.authFailed);
        expect(error.statusCode, 401);
        expect(error.message, isNot(contains(_secret)));
        expect(error.toString(), isNot(contains(_secret)));
      }

      status = 429;
      try {
        await errorAdapter.discoverModels(
          config: testChatConfig(testProvider()),
          apiKey: _secret,
        );
        fail('应当抛出 ChatModelException');
      } on ChatModelException catch (error) {
        expect(error.category, ChatModelErrorCategory.rateLimited);
        expect(error.statusCode, 429);
        expect(error.retryable, isTrue);
      }
    });

    test('probeCapabilities 鉴权、工具往返与识图全通过并生成能力缓存', () async {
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
        config: testChatConfig(
          testProvider(
            baseUrl: 'http://127.0.0.1:${server.port}/v1',
            modelId: 'probe-model',
            allowLanHttp: true,
          ),
        ),
        apiKey: _secret,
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

    test('probeCapabilities 工具/视觉降级与 401 熔断', () async {
      final counters = <String, int>{};
      final server = await _startServer((request) async {
        final body = await _readJsonBody(request);
        final model = body['model'] as String? ?? '';
        counters[model] = (counters[model] ?? 0) + 1;
        if (model == 'fuse-401') {
          await _writeJson(request.response, <String, Object?>{
            'error': <String, Object?>{
              'message': 'Incorrect API key provided: $_secret',
              'type': 'invalid_request_error',
              'code': 'invalid_api_key',
            },
          }, statusCode: 401);
          return;
        }
        final messages = _messageList(body);
        final lastRole = messages.isEmpty ? null : messages.last['role'];
        final tools = body['tools'];
        final hasTools = tools is List && tools.isNotEmpty;
        if (model == 'tools-down' && hasTools) {
          await _writeJson(request.response, <String, Object?>{
            'error': <String, Object?>{
              'message': 'tools are not supported by this model',
              'type': 'invalid_request_error',
              'code': 'unsupported_parameter',
            },
          }, statusCode: 400);
          return;
        }
        if (lastRole == 'tool') {
          await _writeSse(request.response, _textStream(<String>['工具结果已收到']));
          return;
        }
        if (hasTools) {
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
        if (model == 'vision-down') {
          await _writeJson(request.response, <String, Object?>{
            'error': <String, Object?>{
              'message': 'image input is not supported by this model',
              'type': 'invalid_request_error',
              'code': 'unsupported_content',
            },
          }, statusCode: 400);
          return;
        }
        await _writeSse(request.response, _textStream(<String>['red']));
      });

      Future<CapabilityProbeResult> probe(String model) =>
          adapter.probeCapabilities(
            config: testChatConfig(
              testProvider(
                baseUrl: 'http://127.0.0.1:${server.port}/v1',
                modelId: model,
                allowLanHttp: true,
              ),
            ),
            apiKey: _secret,
          );

      final toolsDown = await probe('tools-down');
      expect(counters['tools-down'], 2);
      expect(toolsDown.authOk, isTrue);
      expect(toolsDown.toolsOk, isFalse);
      expect(toolsDown.visionOk, isTrue);
      expect(toolsDown.errorCategory, isNull);
      expect(toolsDown.errorSummary, isNull);
      expect(toolsDown.requestCount, 2);

      final visionDown = await probe('vision-down');
      expect(counters['vision-down'], 3);
      expect(visionDown.authOk, isTrue);
      expect(visionDown.toolsOk, isTrue);
      expect(visionDown.visionOk, isFalse);
      expect(visionDown.errorCategory, isNull);
      expect(visionDown.errorSummary, isNull);
      expect(visionDown.requestCount, 3);

      final fused = await probe('fuse-401');
      expect(counters['fuse-401'], 1);
      expect(fused.authOk, isFalse);
      expect(fused.toolsOk, isFalse);
      expect(fused.visionOk, isFalse);
      expect(fused.errorCategory, ChatModelErrorCategory.authFailed);
      expect(fused.errorSummary, isNotNull);
      expect(fused.errorSummary, isNot(contains(_secret)));
      expect(fused.errorSummary, isNot(contains('Bearer')));
      expect(fused.requestCount, 1);
    });
  });

  group('sendTurn 与协议流式', () {
    test('sendTurn 聚合文本、用量、参数与 onPartialText 异常隔离', () async {
      Map<String, Object?>? capturedBody;
      String? authHeader;
      final server = await _startServer((request) async {
        authHeader = request.headers.value(HttpHeaders.authorizationHeader);
        final body = await _readJsonBody(request);
        capturedBody = body;
        final model = body['model'];
        if (model == 'demo-model') {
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
          return;
        }
        await _writeSse(request.response, _textStream(<String>['plain reply']));
      });

      final partials = <String>[];
      final result = await adapter.sendTurn(
        ChatTurnRequest(
          config: testChatConfig(
            testProvider(
              baseUrl: 'http://127.0.0.1:${server.port}/v1',
              modelId: 'demo-model',
              allowLanHttp: true,
            ),
          ),
          apiKey: _secret,
          messages: <AgentChatMessage>[
            AgentChatMessage.system('你是助手'),
            AgentChatMessage.user('你好'),
          ],
          temperature: 0.2,
          maxTokens: 128,
          onPartialText: (text) {
            partials.add(text);
            if (partials.length == 2) {
              throw StateError('ui listener boom');
            }
          },
        ),
      );

      expect(authHeader, 'Bearer $_secret');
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
      expect(partials, <String>['你好', '你好，世界']);

      capturedBody = null;
      final noUsage = await adapter.sendTurn(
        ChatTurnRequest(
          config: testChatConfig(
            testProvider(
              baseUrl: 'http://127.0.0.1:${server.port}/v1',
              modelId: 'plain-model',
              allowLanHttp: true,
            ),
          ),
          apiKey: _secret,
          messages: <AgentChatMessage>[AgentChatMessage.user('hi')],
        ),
      );
      expect(noUsage.text, 'plain reply');
      expect(noUsage.usage.isKnown, isFalse);
      expect(noUsage.usage.promptTokens, isNull);
      expect(noUsage.requestCount, 1);
    });

    test('sendTurn 聚合流式工具调用并兼容重复 tool_call id 续传', () async {
      final requestBodies = <Map<String, Object?>>[];
      final server = await _startServer((request) async {
        final body = await _readJsonBody(request);
        requestBodies.add(body);
        if (body['model'] == 'deepseek-compat') {
          final chunks = <Map<String, Object?>>[
            _chunk(
              includeRole: true,
              finishReason: '',
              toolCalls: <Map<String, Object?>>[
                <String, Object?>{
                  'index': 0,
                  'id': 'call_repeat_1',
                  'type': 'function',
                  'function': <String, Object?>{'name': 'echo_probe'},
                },
              ],
            ),
            _chunk(
              finishReason: '',
              toolCalls: <Map<String, Object?>>[
                <String, Object?>{
                  'index': 0,
                  'id': 'call_repeat_1',
                  'type': 'function',
                  'function': <String, Object?>{'arguments': '{"token":"ping'},
                },
              ],
            ),
            _chunk(
              finishReason: '',
              toolCalls: <Map<String, Object?>>[
                <String, Object?>{
                  'index': 0,
                  'id': 'call_repeat_1',
                  'type': 'function',
                  'function': <String, Object?>{'arguments': '"}'},
                },
              ],
            ),
            _chunk(includeRole: true, finishReason: 'tool_calls'),
          ];
          await _writeRawSse(request.response, chunks);
          return;
        }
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

      const echoTool = AgentToolSpec(
        name: 'echo_probe',
        description: '回传 token',
        inputSchema: <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'token': <String, Object?>{'type': 'string'},
          },
          'required': <Object?>['token'],
        },
      );

      final result = await adapter.sendTurn(
        ChatTurnRequest(
          config: testChatConfig(
            testProvider(
              baseUrl: 'http://127.0.0.1:${server.port}/v1',
              modelId: 'tool-model',
              allowLanHttp: true,
            ),
          ),
          apiKey: _secret,
          messages: <AgentChatMessage>[AgentChatMessage.user('调用工具')],
          tools: const <AgentToolSpec>[echoTool],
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

      final resumed = await adapter.sendTurn(
        ChatTurnRequest(
          config: testChatConfig(
            testProvider(
              baseUrl: 'http://127.0.0.1:${server.port}/v1',
              modelId: 'deepseek-compat',
              allowLanHttp: true,
            ),
          ),
          apiKey: _secret,
          messages: <AgentChatMessage>[AgentChatMessage.user('探测工具')],
          tools: const <AgentToolSpec>[echoTool],
        ),
      );
      expect(resumed.toolCalls, hasLength(1));
      expect(resumed.toolCalls.first.id, 'call_repeat_1');
      expect(resumed.toolCalls.first.name, 'echo_probe');
      expect(resumed.toolCalls.first.arguments, <String, Object?>{
        'token': 'ping',
      });
    });

    test('OpenAI Completions 与 Responses 还原非 strict 工具 Schema，不把可选字段塞入 required', () async {
      const sampleTools = <AgentToolSpec>[
        AgentToolSpec(
          name: 'lore_read',
          description: '只读查询原作资料',
          inputSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'target': <String, Object?>{'type': 'string'},
              'comicCid': <String, Object?>{'type': 'string'},
              'storyPath': <String, Object?>{'type': 'string'},
            },
            'required': <Object?>['target'],
            'additionalProperties': true,
          },
        ),
        AgentToolSpec(
          name: 'story_validate',
          description: '无参校验',
          inputSchema: <String, Object?>{
            'type': 'object',
            'additionalProperties': true,
          },
        ),
        AgentToolSpec(
          name: 'story_patch',
          description: '提交编辑批次',
          inputSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'baseRevision': <String, Object?>{'type': 'integer'},
              'dryRun': <String, Object?>{'type': 'boolean'},
              'operations': <String, Object?>{
                'type': 'array',
                'items': <String, Object?>{
                  'type': 'object',
                  'properties': <String, Object?>{
                    'op': <String, Object?>{'type': 'string'},
                    'ref': <String, Object?>{'type': 'string'},
                    'title': <String, Object?>{'type': 'string'},
                  },
                  'required': <Object?>['op'],
                  'additionalProperties': false,
                },
              },
            },
            'required': <Object?>['operations', 'baseRevision'],
          },
        ),
      ];

      final completionsBodies = <Map<String, Object?>>[];
      final completionsAdapter = MultiProtocolChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          completionsBodies.add(
            (jsonDecode(request.body) as Map).cast<String, Object?>(),
          );
          return sseResponse(<Map<String, Object?>>[
            openAiChunk(content: 'ok'),
            openAiChunk(finishReason: 'stop'),
          ]);
        }),
      );
      await completionsAdapter.sendTurn(
        ChatTurnRequest(
          config: testChatConfig(testProvider()),
          apiKey: _secret,
          messages: <AgentChatMessage>[AgentChatMessage.user('测试')],
          tools: sampleTools,
        ),
      );
      final compTools = (completionsBodies.single['tools']! as List)
          .cast<Map<String, Object?>>();
      final compLoreRead = (compTools[0]['function']! as Map)['parameters']! as Map;
      expect(compLoreRead['required'], <Object?>['target']);
      expect(compLoreRead['additionalProperties'], isTrue);
      final compValidate = (compTools[1]['function']! as Map)['parameters']! as Map;
      expect(compValidate['properties'], isA<Map>());
      expect(compValidate.containsKey('required'), isFalse);
      final compPatch = (compTools[2]['function']! as Map)['parameters']! as Map;
      expect(compPatch['required'], <Object?>['operations', 'baseRevision']);
      final compOpItem =
          ((compPatch['properties']! as Map)['operations']! as Map)['items']! as Map;
      expect(compOpItem['required'], <Object?>['op']);

      final responsesBodies = <Map<String, Object?>>[];
      final responsesAdapter = MultiProtocolChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          responsesBodies.add(
            (jsonDecode(request.body) as Map).cast<String, Object?>(),
          );
          return sseResponse(<Map<String, Object?>>[
            <String, Object?>{
              'type': 'response.output_text.delta',
              'item_id': 'item_1',
              'output_index': 0,
              'content_index': 0,
              'delta': 'ok',
            },
            <String, Object?>{
              'type': 'response.completed',
              'response': _responseObject(),
            },
          ]);
        }),
      );
      await responsesAdapter.sendTurn(
        ChatTurnRequest(
          config: testChatConfig(
            testProvider(
              protocol: ChatApiProtocol.openaiResponses,
              baseUrl: 'https://api.openai.com/v1',
              modelId: 'gpt-5',
            ),
          ),
          apiKey: _secret,
          messages: <AgentChatMessage>[AgentChatMessage.user('测试')],
          tools: sampleTools,
        ),
      );
      final respTools = (responsesBodies.single['tools']! as List)
          .cast<Map<String, Object?>>();
      expect(respTools[0]['strict'], isFalse);
      expect(
        (respTools[0]['parameters']! as Map)['required'],
        <Object?>['target'],
      );
      expect(respTools[1]['strict'], isFalse);
      expect((respTools[1]['parameters']! as Map)['properties'], isA<Map>());
      expect(
        (respTools[1]['parameters']! as Map).containsKey('required'),
        isFalse,
      );
      expect(respTools[2]['strict'], isFalse);
      final respPatch = respTools[2]['parameters']! as Map;
      expect(respPatch['required'], <Object?>['operations', 'baseRevision']);
      final respOpItem =
          ((respPatch['properties']! as Map)['operations']! as Map)['items']! as Map;
      expect(respOpItem['required'], <Object?>['op']);
    });

    test('sendTurn 图片编码为 image_url data URI 并保留工具历史消息', () async {
      Map<String, Object?>? capturedBody;
      final server = await _startServer((request) async {
        capturedBody = await _readJsonBody(request);
        await _writeSse(request.response, _textStream(<String>['ok']));
      });

      final result = await adapter.sendTurn(
        ChatTurnRequest(
          config: testChatConfig(
            testProvider(
              baseUrl: 'http://127.0.0.1:${server.port}/v1',
              modelId: 'vision-model',
              allowLanHttp: true,
            ),
          ),
          apiKey: _secret,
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

    test('sendTurn 取消：在途中断返回 cancelled 与预取消 0 请求', () async {
      var calls = 0;
      final mockAdapter = DartanticChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          calls++;
          return jsonResponse(<String, Object?>{});
        }),
      );
      final preCancelled = AiCancelToken()..cancel();
      await expectLater(
        mockAdapter.sendTurn(
          ChatTurnRequest(
            config: testChatConfig(testProvider(modelId: 'never-called')),
            apiKey: _secret,
            cancelToken: preCancelled,
            messages: <AgentChatMessage>[AgentChatMessage.user('hi')],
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
      expect(calls, 0);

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
            config: testChatConfig(
              testProvider(
                baseUrl: 'http://127.0.0.1:${server.port}/v1',
                modelId: 'cancel-model',
                allowLanHttp: true,
              ),
            ),
            apiKey: _secret,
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

    test('OpenAI Completions/Responses 流式与思考参数', () async {
      final completionsBodies = <Map<String, Object?>>[];
      final completions = MultiProtocolChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          completionsBodies.add(
            (jsonDecode(request.body) as Map).cast<String, Object?>(),
          );
          return sseResponse(<Map<String, Object?>>[
            openAiChunk(content: '收到'),
            openAiChunk(
              toolCalls: <Map<String, Object?>>[
                <String, Object?>{
                  'index': 0,
                  'id': 'call_1',
                  'type': 'function',
                  'function': <String, Object?>{
                    'name': 'read_file',
                    'arguments': '{"path":"a"}',
                  },
                },
              ],
            ),
            openAiChunk(finishReason: 'tool_calls'),
          ]);
        }),
      );
      final completionsResult = await completions.sendTurn(
        ChatTurnRequest(
          config: testChatConfig(
            testProvider(
              supportsThinking: true,
              reasoningEffort: 'high',
              maxOutputTokens: 2048,
              compat: const ChatApiCompat(
                maxOutputTokensField: 'max_completion_tokens',
                thinkingWireMode: ThinkingWireMode.openaiReasoningEffort,
              ),
            ),
          ),
          apiKey: _secret,
          messages: <AgentChatMessage>[AgentChatMessage.user('你好')],
          tools: const <AgentToolSpec>[
            AgentToolSpec(
              name: 'read_file',
              description: 'read',
              inputSchema: <String, Object?>{},
            ),
          ],
        ),
      );
      expect(completionsResult.text, '收到');
      expect(completionsResult.toolCalls.single.name, 'read_file');
      expect(completionsResult.toolCalls.single.id, 'call_1');
      final completionsBody = completionsBodies.single;
      expect(completionsBody['reasoning_effort'], 'high');
      expect(completionsBody['max_completion_tokens'], 2048);
      expect(completionsBody.containsKey('max_tokens'), isFalse);

      final enableBodies = <Map<String, Object?>>[];
      final enableAdapter = MultiProtocolChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          enableBodies.add(
            (jsonDecode(request.body) as Map).cast<String, Object?>(),
          );
          return sseResponse(<Map<String, Object?>>[
            openAiChunk(content: 'ok'),
            openAiChunk(finishReason: 'stop'),
          ]);
        }),
      );
      final enableResult = await enableAdapter.sendTurn(
        ChatTurnRequest(
          config: testChatConfig(
            testProvider(
              modelId: 'qwen3',
              supportsThinking: true,
              reasoningEffort: 'high',
              compat: const ChatApiCompat(
                thinkingWireMode: ThinkingWireMode.openaiEnableThinking,
              ),
            ),
          ),
          apiKey: _secret,
          messages: <AgentChatMessage>[AgentChatMessage.user('你好')],
        ),
      );
      expect(enableResult.text, 'ok');
      expect(enableBodies.single['enable_thinking'], isTrue);
      expect(enableBodies.single.containsKey('reasoning_effort'), isFalse);

      final responsesBodies = <Map<String, Object?>>[];
      final responses = MultiProtocolChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          responsesBodies.add(
            (jsonDecode(request.body) as Map).cast<String, Object?>(),
          );
          return sseResponse(<Map<String, Object?>>[
            <String, Object?>{
              'type': 'response.output_text.delta',
              'item_id': 'item_1',
              'output_index': 0,
              'content_index': 0,
              'delta': '响应文本',
            },
            <String, Object?>{
              'type': 'response.completed',
              'response': _responseObject(),
            },
          ]);
        }),
      );
      final responsesResult = await responses.sendTurn(
        ChatTurnRequest(
          config: testChatConfig(
            testProvider(
              protocol: ChatApiProtocol.openaiResponses,
              baseUrl: 'https://api.openai.com/v1',
              modelId: 'gpt-5',
              supportsThinking: true,
              reasoningEffort: 'xhigh',
            ),
          ),
          apiKey: _secret,
          messages: <AgentChatMessage>[AgentChatMessage.user('你好')],
        ),
      );
      expect(responsesResult.text, '响应文本');
      expect(responsesBodies.single['store'], false);
      expect((responsesBodies.single['reasoning'] as Map)['effort'], 'xhigh');
    });

    test('Anthropic 流式思考签名、tool_use 回放、budget 与鉴权头', () async {
      final capturedRequests = <http.Request>[];
      final capturedBodies = <Map<String, Object?>>[];
      final anthropicAdapter = MultiProtocolChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          capturedRequests.add(request);
          capturedBodies.add(
            (jsonDecode(request.body) as Map).cast<String, Object?>(),
          );
          // dartantic_ai 3.4.2 仅在含 tool_use 时写入 _anthropic_thinking_signature。
          return sseResponse(<Map<String, Object?>>[
            ..._anthropicTextEvents('答案').take(4),
            <String, Object?>{
              'type': 'content_block_start',
              'index': 1,
              'content_block': <String, Object?>{
                'type': 'thinking',
                'thinking': '',
              },
            },
            <String, Object?>{
              'type': 'content_block_delta',
              'index': 1,
              'delta': <String, Object?>{
                'type': 'thinking_delta',
                'thinking': '推理',
              },
            },
            <String, Object?>{
              'type': 'content_block_delta',
              'index': 1,
              'delta': <String, Object?>{
                'type': 'signature_delta',
                'signature': 'sig-abc',
              },
            },
            <String, Object?>{'type': 'content_block_stop', 'index': 1},
            <String, Object?>{
              'type': 'content_block_start',
              'index': 2,
              'content_block': <String, Object?>{
                'type': 'tool_use',
                'id': 'toolu_1',
                'name': 'echo_tool',
                'input': <String, Object?>{},
              },
            },
            <String, Object?>{
              'type': 'content_block_delta',
              'index': 2,
              'delta': <String, Object?>{
                'type': 'input_json_delta',
                'partial_json': '{"x":1}',
              },
            },
            <String, Object?>{'type': 'content_block_stop', 'index': 2},
            <String, Object?>{
              'type': 'message_delta',
              'delta': <String, Object?>{'stop_reason': 'tool_use'},
              'usage': <String, Object?>{'output_tokens': 3},
            },
            <String, Object?>{'type': 'message_stop'},
          ]);
        }),
      );
      final provider = testProvider(
        protocol: ChatApiProtocol.anthropicMessages,
        baseUrl: 'https://api.anthropic.com',
        modelId: 'claude-sonnet-4-5',
        supportsThinking: true,
        thinkingBudgetTokens: 1024,
        compat: const ChatApiCompat(
          stripAnthropicDefaultBeta: true,
          authHeaderMode: ChatAuthHeaderMode.bearer,
          anthropicVersion: '2024-01-01',
          thinkingWireMode: ThinkingWireMode.anthropicBudget,
        ),
      );
      final result = await anthropicAdapter.sendTurn(
        ChatTurnRequest(
          config: testChatConfig(provider),
          apiKey: _secret,
          temperature: 0.7,
          messages: <AgentChatMessage>[AgentChatMessage.user('你好')],
        ),
      );
      final captured = capturedRequests.first;
      final body = capturedBodies.first;
      expect(captured.url.toString(), 'https://api.anthropic.com/v1/messages');
      expect(captured.headers['Authorization'], 'Bearer $_secret');
      expect(captured.headers['anthropic-version'], '2024-01-01');
      expect(captured.headers.containsKey('anthropic-beta'), isFalse);
      expect(body['max_tokens'], greaterThan(1024));
      expect(body.containsKey('temperature'), isFalse);
      expect((body['thinking'] as Map)['budget_tokens'], 1024);
      expect(result.text, '答案');
      expect(result.thinkingBlocks.single.text, '推理');
      expect(result.thinkingBlocks.single.signature, 'sig-abc');
      expect(result.toolCalls.single.id, 'toolu_1');
      expect(result.providerMetadata[anthropicThinkingSignatureKey], 'sig-abc');

      // 第二轮回放：验证拦截器把签名思考块插回对应 assistant tool_use 消息开头。
      await anthropicAdapter.sendTurn(
        ChatTurnRequest(
          config: testChatConfig(provider),
          apiKey: _secret,
          messages: <AgentChatMessage>[
            AgentChatMessage.user('你好'),
            AgentChatMessage.assistant(
              result.text,
              toolCalls: result.toolCalls,
              originProtocol: ChatApiProtocol.anthropicMessages.name,
              originModelId: 'claude-sonnet-4-5',
              thinkingBlocks: result.thinkingBlocks,
              providerMetadata: result.providerMetadata,
            ),
            AgentChatMessage.tool(
              toolCallId: 'toolu_1',
              toolName: 'echo_tool',
              content: '{"ok":true}',
            ),
          ],
        ),
      );
      final replayMessages = capturedBodies.last['messages'] as List;
      final assistantMsg = replayMessages.firstWhere(
        (item) => item is Map && item['role'] == 'assistant',
      ) as Map;
      final blocks = assistantMsg['content'] as List;
      expect((blocks.first as Map)['type'], 'thinking');
      expect((blocks.first as Map)['thinking'], '推理');
      expect((blocks.first as Map)['signature'], 'sig-abc');
      expect((blocks[1] as Map)['type'], 'tool_use');
    });

    test(
      '协议思考参数矩阵：Anthropic adaptive、Gemini、modelIdOverride 与 effort 注入',
      () async {
        late Map<String, Object?> adaptiveBody;
        final adaptive = MultiProtocolChatModelAdapter(
          innerClientFactory: () => MockClient((request) async {
            adaptiveBody = (jsonDecode(request.body) as Map)
                .cast<String, Object?>();
            return sseResponse(_anthropicTextEvents('ok'));
          }),
        );
        final adaptiveResult = await adaptive.sendTurn(
          ChatTurnRequest(
            config: testChatConfig(
              testProvider(
                protocol: ChatApiProtocol.anthropicMessages,
                baseUrl: 'https://api.anthropic.com',
                modelId: 'claude-sonnet-4-5',
                supportsThinking: true,
                reasoningEffort: 'high',
                compat: const ChatApiCompat(
                  thinkingWireMode: ThinkingWireMode.anthropicAdaptiveEffort,
                ),
              ),
            ),
            apiKey: _secret,
            messages: <AgentChatMessage>[AgentChatMessage.user('你好')],
          ),
        );
        expect(adaptiveResult.text, 'ok');
        expect((adaptiveBody['thinking'] as Map)['type'], 'adaptive');
        expect((adaptiveBody['output_config'] as Map)['effort'], 'high');

        late Map<String, Object?> gemini3Body;
        late http.Request gemini3Request;
        final gemini3 = MultiProtocolChatModelAdapter(
          innerClientFactory: () => MockClient((request) async {
            gemini3Request = request;
            gemini3Body = (jsonDecode(request.body) as Map)
                .cast<String, Object?>();
            return sseResponse(<Map<String, Object?>>[
              _googleResponse(
                parts: <Map<String, Object?>>[
                  <String, Object?>{'text': '双子'},
                ],
              ),
            ]);
          }),
        );
        final gemini3Result = await gemini3.sendTurn(
          ChatTurnRequest(
            config: testChatConfig(
              testProvider(
                protocol: ChatApiProtocol.googleGenerativeAi,
                baseUrl: 'https://generativelanguage.googleapis.com/v1beta',
                modelId: 'gemini-3-pro-preview',
                supportsThinking: true,
                reasoningEffort: 'high',
                compat: const ChatApiCompat(
                  thinkingWireMode: ThinkingWireMode.googleThinkingLevel,
                ),
              ),
            ),
            apiKey: _secret,
            messages: <AgentChatMessage>[AgentChatMessage.user('你好')],
          ),
        );
        expect(gemini3Result.text, '双子');
        expect(
          gemini3Request.url.path,
          '/v1beta/models/gemini-3-pro-preview:streamGenerateContent',
        );
        final generationConfig =
            gemini3Body['generationConfig'] as Map<String, Object?>?;
        final thinkingConfig =
            generationConfig?['thinkingConfig'] as Map<String, Object?>?;
        expect(thinkingConfig?['thinkingLevel'], isNotNull);
        expect(thinkingConfig?.containsKey('thinkingBudget'), isFalse);

        late Map<String, Object?> gemini25Body;
        final gemini25 = MultiProtocolChatModelAdapter(
          innerClientFactory: () => MockClient((request) async {
            gemini25Body = (jsonDecode(request.body) as Map)
                .cast<String, Object?>();
            return sseResponse(<Map<String, Object?>>[
              _googleResponse(
                parts: <Map<String, Object?>>[
                  <String, Object?>{'text': 'ok'},
                ],
              ),
            ]);
          }),
        );
        final gemini25Result = await gemini25.sendTurn(
          ChatTurnRequest(
            config: testChatConfig(
              testProvider(
                protocol: ChatApiProtocol.googleGenerativeAi,
                baseUrl: 'https://generativelanguage.googleapis.com/v1beta',
                modelId: 'gemini-2.5-flash',
                supportsThinking: true,
                thinkingBudgetTokens: 512,
              ),
            ),
            apiKey: _secret,
            messages: <AgentChatMessage>[AgentChatMessage.user('你好')],
          ),
        );
        expect(gemini25Result.text, 'ok');
        final gemini25Config =
            gemini25Body['generationConfig'] as Map<String, Object?>?;
        final gemini25Thinking =
            gemini25Config?['thinkingConfig'] as Map<String, Object?>;
        expect(gemini25Thinking['thinkingBudget'], 512);
        expect(gemini25Thinking.containsKey('thinkingLevel'), isFalse);

        late Map<String, Object?> overrideBody;
        final overrideAdapter = MultiProtocolChatModelAdapter(
          innerClientFactory: () => MockClient((request) async {
            overrideBody = (jsonDecode(request.body) as Map)
                .cast<String, Object?>();
            return sseResponse(<Map<String, Object?>>[
              openAiChunk(content: 'ok', finishReason: 'stop'),
            ]);
          }),
        );
        await overrideAdapter.sendTurn(
          ChatTurnRequest(
            config: testChatConfig(
              testProvider(
                modelId: 'reasoning-model',
                supportsThinking: true,
                reasoningEffort: 'high',
              ),
            ),
            apiKey: _secret,
            modelIdOverride: 'unlisted-plain-model',
            messages: <AgentChatMessage>[AgentChatMessage.user('hi')],
          ),
        );
        expect(overrideBody.containsKey('reasoning_effort'), isFalse);

        final effortBodies = <Map<String, Object?>>[];
        final effortAdapter = DartanticChatModelAdapter(
          innerClientFactory: () => MockClient((request) async {
            effortBodies.add(
              (jsonDecode(request.body) as Map).cast<String, Object?>(),
            );
            return sseResponse(<Map<String, Object?>>[
              openAiChunk(content: 'ok', finishReason: 'stop'),
            ]);
          }),
        );
        Future<void> runWithProfile(AiModelProfile profile) async {
          await effortAdapter.sendTurn(
            ChatTurnRequest(
              config: testChatConfig(
                testProvider(
                  modelId: profile.modelId,
                  models: <String, AiModelProfile>{profile.modelId: profile},
                ),
              ),
              apiKey: _secret,
              messages: <AgentChatMessage>[AgentChatMessage.user('hi')],
            ),
          );
        }

        await runWithProfile(
          const AiModelProfile(
            modelId: 'm-effort',
            supportsThinking: true,
            reasoningEfforts: <String>['low', 'high'],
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
        expect(effortBodies[0]['reasoning_effort'], 'high');
        expect(effortBodies[1].containsKey('reasoning_effort'), isFalse);
        expect(effortBodies[2].containsKey('reasoning_effort'), isFalse);
      },
    );
  });

  group('跨协议交接、SSE 与安全边界', () {
    test('MessageTransformer 跨协议交接：签名、工具 ID、system 合并与视觉剥离', () {
      final assistant = AgentChatMessage.assistant(
        '回答',
        originProtocol: ChatApiProtocol.anthropicMessages.name,
        originModelId: 'claude-sonnet-4-5',
        thinkingBlocks: const <AgentThinkingBlock>[
          AgentThinkingBlock(text: '思考', signature: 'sig-1'),
        ],
        providerMetadata: const <String, Object?>{
          anthropicThinkingSignatureKey: 'sig-1',
          'other': 'keep',
        },
      );
      final messages = <AgentChatMessage>[
        AgentChatMessage.system('规则'),
        assistant,
      ];
      final same = MessageTransformer.transform(
        messages: messages,
        targetProtocol: ChatApiProtocol.anthropicMessages,
        targetModelId: 'claude-sonnet-4-5',
      );
      expect(same.last.thinkingBlocks.single.signature, 'sig-1');
      expect(
        same.last.providerMetadata[anthropicThinkingSignatureKey],
        'sig-1',
      );

      final crossProtocol = MessageTransformer.transform(
        messages: messages,
        targetProtocol: ChatApiProtocol.googleGenerativeAi,
        targetModelId: 'claude-sonnet-4-5',
      );
      expect(crossProtocol.last.thinkingBlocks, isEmpty);
      expect(
        crossProtocol.last.providerMetadata.containsKey(
          anthropicThinkingSignatureKey,
        ),
        isFalse,
      );
      expect(crossProtocol.last.providerMetadata['other'], 'keep');

      final crossModel = MessageTransformer.transform(
        messages: messages,
        targetProtocol: ChatApiProtocol.anthropicMessages,
        targetModelId: 'claude-opus-4-1',
      );
      expect(crossModel.last.thinkingBlocks, isEmpty);
      expect(
        crossModel.last.providerMetadata.containsKey(
          anthropicThinkingSignatureKey,
        ),
        isFalse,
      );

      final missingOriginModel = MessageTransformer.transform(
        messages: <AgentChatMessage>[
          AgentChatMessage.assistant(
            '答复',
            originProtocol: ChatApiProtocol.anthropicMessages.name,
            thinkingBlocks: const <AgentThinkingBlock>[
              AgentThinkingBlock(text: '思考', signature: 'sig-orphan'),
            ],
            providerMetadata: const <String, Object?>{
              anthropicThinkingSignatureKey: 'sig-orphan',
            },
          ),
        ],
        targetProtocol: ChatApiProtocol.anthropicMessages,
        targetModelId: 'claude-sonnet-4-5',
      );
      expect(missingOriginModel.single.thinkingBlocks, isEmpty);
      expect(
        missingOriginModel.single.providerMetadata.containsKey(
          anthropicThinkingSignatureKey,
        ),
        isFalse,
      );

      final normalized = MessageTransformer.transform(
        messages: <AgentChatMessage>[
          AgentChatMessage.assistant(
            '',
            toolCalls: <AgentToolCall>[
              AgentToolCall(
                id: 'a' * 60,
                name: 'read_file',
                arguments: <String, Object?>{},
              ),
            ],
          ),
          AgentChatMessage.tool(
            toolCallId: 'a' * 60,
            toolName: 'read_file',
            content: 'ok',
          ),
        ],
        targetProtocol: ChatApiProtocol.anthropicMessages,
      );
      final callId = normalized.first.toolCalls.single.id;
      expect(callId.length, lessThanOrEqualTo(64));
      expect(RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(callId), isTrue);
      expect(normalized.last.toolCallId, callId);

      final openAiCollision = MessageTransformer.transform(
        messages: <AgentChatMessage>[
          AgentChatMessage.assistant(
            '',
            toolCalls: <AgentToolCall>[
              AgentToolCall(id: '${'x' * 40}_1', name: 'tool_a'),
              AgentToolCall(id: '${'x' * 40}_2', name: 'tool_b'),
            ],
          ),
          AgentChatMessage.tool(
            toolCallId: '${'x' * 40}_1',
            toolName: 'tool_a',
            content: 'ok1',
          ),
          AgentChatMessage.tool(
            toolCallId: '${'x' * 40}_2',
            toolName: 'tool_b',
            content: 'ok2',
          ),
        ],
        targetProtocol: ChatApiProtocol.openaiCompletions,
      );
      final ids = openAiCollision.first.toolCalls
          .map((call) => call.id)
          .toList();
      expect(ids[0], isNot(ids[1]));
      expect(ids[0].length, lessThanOrEqualTo(40));
      expect(ids[1].length, lessThanOrEqualTo(40));

      final merged = MessageTransformer.transform(
        messages: <AgentChatMessage>[
          AgentChatMessage.system('主规则'),
          AgentChatMessage.system('压缩摘要'),
          AgentChatMessage.user('继续'),
          AgentChatMessage.assistant(
            '',
            toolCalls: <AgentToolCall>[
              AgentToolCall(id: 'call_x', name: 'read_file'),
            ],
          ),
          AgentChatMessage.user('打断'),
          AgentChatMessage.tool(
            toolCallId: 'call_x',
            toolName: 'read_file',
            content: 'late',
          ),
        ],
        targetProtocol: ChatApiProtocol.openaiCompletions,
      );
      expect(merged.first.role, AgentMessageRole.system);
      expect(merged.first.text, contains('主规则'));
      expect(merged.first.text, contains('压缩摘要'));
      expect(
        merged
            .where((message) => message.role == AgentMessageRole.system)
            .length,
        1,
      );
      final assistantIdx = merged.indexWhere(
        (message) => message.role == AgentMessageRole.assistant,
      );
      final patchedTool = merged[assistantIdx + 1];
      expect(patchedTool.role, AgentMessageRole.tool);
      expect(patchedTool.toolCallId, 'call_x');
      expect(patchedTool.text, '{"error":"CANCELLED_BY_USER"}');

      final textOnly = MessageTransformer.transform(
        messages: <AgentChatMessage>[
          AgentChatMessage.user(
            '看看图',
            images: <AgentImageAttachment>[
              AgentImageAttachment(
                bytes: Uint8List.fromList(<int>[1, 2, 3]),
                mimeType: 'image/png',
                label: '截图',
              ),
            ],
          ),
        ],
        targetProtocol: ChatApiProtocol.openaiCompletions,
        supportsVision: false,
      );
      expect(textOnly.single.images, isEmpty);
      expect(textOnly.single.text, contains('看看图'));
      expect(textOnly.single.text, contains('截图'));
    });

    test('OpenAI SSE 按 choiceIndex 与 toolCallIndex 隔离重复 id', () async {
      final chunks = <Map<String, Object?>>[
        <String, Object?>{
          'id': 'c1',
          'object': 'chat.completion.chunk',
          'created': 1,
          'model': 'm',
          'choices': <Map<String, Object?>>[
            <String, Object?>{
              'index': 0,
              'delta': <String, Object?>{
                'tool_calls': <Map<String, Object?>>[
                  <String, Object?>{
                    'index': 0,
                    'id': 'dup',
                    'function': <String, Object?>{
                      'name': 'fa',
                      'arguments': '{"a":1}',
                    },
                  },
                ],
              },
              'finish_reason': 'tool_calls',
            },
            <String, Object?>{
              'index': 1,
              'delta': <String, Object?>{
                'tool_calls': <Map<String, Object?>>[
                  <String, Object?>{
                    'index': 0,
                    'id': 'dup',
                    'function': <String, Object?>{
                      'name': 'fb',
                      'arguments': '{"b":2}',
                    },
                  },
                ],
              },
              'finish_reason': 'tool_calls',
            },
          ],
        },
      ];
      final raw = Stream<List<int>>.fromIterable(<List<int>>[
        utf8.encode(chunks.map((c) => 'data: ${jsonEncode(c)}\n\n').join()),
      ]);
      final normalized = await normalizeOpenAiSseStream(raw)
          .transform(utf8.decoder)
          .join();
      final lines = normalized
          .split('\n')
          .where((line) => line.startsWith('data: '))
          .map((line) => jsonDecode(line.substring(6)) as Map<String, Object?>)
          .toList();
      final choices = lines.single['choices'] as List;
      final c0 = (choices[0] as Map)['delta']['tool_calls'][0] as Map;
      final c1 = (choices[1] as Map)['delta']['tool_calls'][0] as Map;
      expect(c0['id'], 'dup');
      expect(c1['id'], 'dup');
      expect((choices[0] as Map)['finish_reason'], 'tool_calls');
      expect((choices[1] as Map)['finish_reason'], 'tool_calls');
    });

    test('sanitizeAiText 覆盖 apiKey、Bearer、x-api-key、x-goog-api-key 与 ?key=', () {
      const raw =
          'apiKey=$_secret Authorization: Bearer tok_abc x-api-key: anth_123 '
          'x-goog-api-key=goog_456 '
          'https://generativelanguage.googleapis.com/v1beta/models?key=urlkey_789';
      final sanitized = sanitizeAiText(
        raw,
        _secret,
        protocol: ChatApiProtocol.googleGenerativeAi,
      );
      expect(sanitized, isNot(contains(_secret)));
      expect(sanitized, isNot(contains('tok_abc')));
      expect(sanitized, isNot(contains('anth_123')));
      expect(sanitized, isNot(contains('goog_456')));
      expect(sanitized, isNot(contains('urlkey_789')));
    });

    test('AgentChatMessage 展示元数据 JSON 往返与旧数据兼容', () {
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

      final legacy = AgentChatMessage.fromJson(<String, Object?>{
        'role': 'user',
        'text': '旧消息',
      });
      expect(legacy.role, AgentMessageRole.user);
      expect(legacy.text, '旧消息');
      expect(legacy.displayKind, isNull);
      expect(legacy.turnId, isNull);

      final unknownKind = AgentChatMessage.fromJson(<String, Object?>{
        'role': 'assistant',
        'text': '未知枚举',
        'displayKind': 'legacyUnknown',
        'turnId': 'turn-old',
      });
      expect(unknownKind.displayKind, isNull);
      expect(unknownKind.turnId, 'turn-old');
    });

    test('安全边界：公网明文拒绝、局域网开关、Guarded 同源与 302 跨源', () async {
      for (final allowLanHttp in <bool>[false, true]) {
        await expectLater(
          adapter.discoverModels(
            config: testChatConfig(
              testProvider(
                baseUrl: 'http://example.com/v1',
                allowLanHttp: allowLanHttp,
              ),
            ),
            apiKey: _secret,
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

      var lanCalls = 0;
      final lanAdapter = DartanticChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          lanCalls++;
          expect(request.url.toString(), 'http://192.168.1.20:8080/v1/models');
          expect(request.headers['Authorization'], 'Bearer $_secret');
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
      final lanResult = await lanAdapter.discoverModels(
        config: testChatConfig(
          testProvider(
            baseUrl: 'http://192.168.1.20:8080/v1',
            allowLanHttp: true,
          ),
        ),
        apiKey: _secret,
      );
      expect(lanCalls, 1);
      expect(lanResult.selectedModel, 'lan-model');

      var blockedCalls = 0;
      final blockedAdapter = DartanticChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          blockedCalls++;
          return http.Response('{}', 200);
        }),
      );
      await expectLater(
        blockedAdapter.discoverModels(
          config: testChatConfig(
            testProvider(
              baseUrl: 'http://192.168.1.20:8080/v1',
              allowLanHttp: false,
            ),
          ),
          apiKey: _secret,
        ),
        throwsA(
          isA<ChatModelException>().having(
            (error) => error.category,
            'category',
            ChatModelErrorCategory.invalidUrl,
          ),
        ),
      );
      expect(blockedCalls, 0);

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
          headers: <String, String>{'Authorization': 'Bearer $_secret'},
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
        await adapter.discoverModels(
          config: testChatConfig(
            testProvider(
              baseUrl: 'http://127.0.0.1:${allowed.port}/v1',
              allowLanHttp: true,
            ),
          ),
          apiKey: _secret,
        );
        fail('应当拒绝跨源重定向');
      } on ChatModelException catch (error) {
        expect(error.category, ChatModelErrorCategory.invalidUrl);
        expect(error.statusCode, 302);
        expect(error.rawCode, 'redirect_blocked');
        expect(error.message, isNot(contains(_secret)));
      }
      expect(thirdPartyRequests, 0);
      expect(thirdPartyAuth, isNull);
    });
  });
}

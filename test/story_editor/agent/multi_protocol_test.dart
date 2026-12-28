import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/agent/provider_presets.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';

import '../../helpers/memory_cache.dart';

const String _secret = 'sk-secret-1234567890';

AiChatProviderProfile _provider({
  String id = 'p1',
  String? name,
  ChatApiProtocol protocol = ChatApiProtocol.openaiCompletions,
  String baseUrl = 'https://api.example.com/v1',
  String modelId = 'demo-model',
  AiChatCompatExtra? extra,
  ChatApiCompat compat = const ChatApiCompat(),
  Map<String, AiModelProfile>? models,
  bool allowLanHttp = false,
}) => AiChatProviderProfile(
  id: id,
  name: name ?? id,
  protocol: protocol,
  baseUrl: baseUrl,
  allowLanHttp: allowLanHttp,
  activeModelId: modelId,
  modelProfiles:
      models ??
      <String, AiModelProfile>{
        modelId: AiModelProfile(
          modelId: modelId,
          supportsVision: true,
          supportsThinking: extra?.supportsThinking ?? false,
          reasoningEffort: extra?.reasoningEffort ?? '',
          thinkingBudgetTokens: extra?.thinkingBudgetTokens,
          maxOutputTokens: extra?.maxOutputTokens,
        ),
      },
  compat: compat,
);

class AiChatCompatExtra {
  const AiChatCompatExtra({
    this.supportsThinking = false,
    this.reasoningEffort = '',
    this.thinkingBudgetTokens,
    this.maxOutputTokens,
  });
  final bool supportsThinking;
  final String reasoningEffort;
  final int? thinkingBudgetTokens;
  final int? maxOutputTokens;
}

AiChatConfig _config(AiChatProviderProfile provider) => AiChatConfig(
  enabled: true,
  activeProviderId: provider.id,
  providers: <AiChatProviderProfile>[provider],
  baseUrl: provider.baseUrl,
  modelId: provider.activeModelId,
  allowLanHttp: provider.allowLanHttp,
);

http.Response _sse(List<Map<String, Object?>> events) {
  final buffer = StringBuffer();
  for (final event in events) {
    buffer.writeln('data: ${jsonEncode(event)}');
    buffer.writeln();
  }
  return http.Response(buffer.toString(), 200, headers: <String, String>{
    'content-type': 'text/event-stream; charset=utf-8',
  });
}

http.Response _json(Object body, {int status = 200}) => http.Response(
  jsonEncode(body),
  status,
  headers: <String, String>{'content-type': 'application/json; charset=utf-8'},
);

Map<String, Object?> _openAiChunk({
  String? content,
  List<Map<String, Object?>>? toolCalls,
  String? finishReason,
  int choiceIndex = 0,
}) => <String, Object?>{
  'id': 'chatcmpl-1',
  'object': 'chat.completion.chunk',
  'created': 1,
  'model': 'demo-model',
  'choices': <Map<String, Object?>>[
    <String, Object?>{
      'index': choiceIndex,
      'delta': <String, Object?>{
        'content': ?content,
        'tool_calls': ?toolCalls,
      },
      'finish_reason': finishReason,
    },
  ],
};

List<Map<String, Object?>> _anthropicTextEvents(String text) => <Map<String, Object?>>[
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
  group('4 协议 URL 规范化', () {
    test('OpenAI Completions 剥离 chat/completions 并生成请求与模型地址', () {
      final result = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
        'https://gateway.example.com/proxy/v1/chat/completions/',
        protocol: ChatApiProtocol.openaiCompletions,
      );
      expect(result.isValid, isTrue);
      expect(result.baseUrl, 'https://gateway.example.com/proxy/v1');
      expect(
        result.actualRequestUrl,
        'https://gateway.example.com/proxy/v1/chat/completions',
      );
      expect(result.modelsUrl, 'https://gateway.example.com/proxy/v1/models');
    });

    test('OpenAI Responses 剥离 responses', () {
      final result = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
        'https://api.openai.com/v1/responses',
        protocol: ChatApiProtocol.openaiResponses,
      );
      expect(result.baseUrl, 'https://api.openai.com/v1');
      expect(result.actualRequestUrl, 'https://api.openai.com/v1/responses');
      expect(result.modelsUrl, 'https://api.openai.com/v1/models');
    });

    test('Anthropic 防止 /v1/v1 并剥离 messages 与末尾 /v1', () {
      for (final raw in <String>[
        'https://api.anthropic.com/v1/messages',
        'https://api.anthropic.com/v1/messages/',
        'https://api.anthropic.com/v1',
        'https://api.anthropic.com/v1/',
        'https://api.anthropic.com',
      ]) {
        final result = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
          raw,
          protocol: ChatApiProtocol.anthropicMessages,
        );
        expect(result.isValid, isTrue, reason: raw);
        expect(result.baseUrl, 'https://api.anthropic.com', reason: raw);
        expect(
          result.actualRequestUrl,
          'https://api.anthropic.com/v1/messages',
          reason: raw,
        );
        expect(
          result.modelsUrl,
          'https://api.anthropic.com/v1/models',
          reason: raw,
        );
        expect(result.actualRequestUrl, isNot(contains('/v1/v1')), reason: raw);
      }
    });

    test('Google Gemini 剥离生成后缀并保留或补齐版本段', () {
      final withQuery = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse',
        protocol: ChatApiProtocol.googleGenerativeAi,
      );
      expect(withQuery.isValid, isFalse);

      final v1beta = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent',
        protocol: ChatApiProtocol.googleGenerativeAi,
      );
      expect(v1beta.isValid, isTrue);
      expect(v1beta.baseUrl, 'https://generativelanguage.googleapis.com/v1beta');
      expect(
        v1beta.actualRequestUrl,
        'https://generativelanguage.googleapis.com/v1beta/models/{model}:streamGenerateContent',
      );
      expect(
        v1beta.modelsUrl,
        'https://generativelanguage.googleapis.com/v1beta/models',
      );

      final proxyPrefix = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
        'https://relay.example.com/models-proxy/v1beta/models/gemini-2.5-pro:generateContent',
        protocol: ChatApiProtocol.googleGenerativeAi,
      );
      expect(proxyPrefix.isValid, isTrue);
      expect(proxyPrefix.baseUrl, 'https://relay.example.com/models-proxy/v1beta');

      final v1 = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
        'https://generativelanguage.googleapis.com/v1:generateContent',
        protocol: ChatApiProtocol.googleGenerativeAi,
      );
      expect(v1.baseUrl, 'https://generativelanguage.googleapis.com/v1');

      final bare = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
        'https://generativelanguage.googleapis.com',
        protocol: ChatApiProtocol.googleGenerativeAi,
      );
      expect(bare.baseUrl, 'https://generativelanguage.googleapis.com/v1beta');

      final compatV1 = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
        'https://generativelanguage.googleapis.com',
        protocol: ChatApiProtocol.googleGenerativeAi,
        compat: const ChatApiCompat(googleApiVersion: 'v1'),
      );
      expect(
        compatV1.baseUrl,
        'https://generativelanguage.googleapis.com/v1',
      );
    });
  });

  group('4 协议 discoverModels', () {
    test('OpenAI Completions 模型列表与 Bearer 鉴权', () async {
      late http.Request captured;
      final adapter = MultiProtocolChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          captured = request;
          return _json(<String, Object?>{
            'data': <Map<String, Object?>>[
              <String, Object?>{'id': 'demo-model', 'name': 'Demo'},
              <String, Object?>{'id': 'demo-2'},
            ],
          });
        }),
      );
      final provider = _provider();
      final result = await adapter.discoverModels(
        config: _config(provider),
        apiKey: _secret,
      );
      expect(captured.url.toString(), 'https://api.example.com/v1/models');
      expect(captured.headers['Authorization'], 'Bearer $_secret');
      expect(result.candidates, <String>['demo-model', 'demo-2']);
    });

    test('Anthropic 模型列表使用 x-api-key 与 anthropic-version', () async {
      late http.Request captured;
      final adapter = MultiProtocolChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          captured = request;
          return _json(<String, Object?>{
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
      final provider = _provider(
        protocol: ChatApiProtocol.anthropicMessages,
        baseUrl: 'https://api.anthropic.com',
        modelId: 'claude-sonnet-4-5',
        compat: const ChatApiCompat(anthropicVersion: '2024-01-01'),
      );
      final result = await adapter.discoverModels(
        config: _config(provider),
        apiKey: _secret,
      );
      expect(captured.url.toString(), 'https://api.anthropic.com/v1/models');
      expect(captured.headers['x-api-key'], _secret);
      expect(captured.headers['anthropic-version'], '2024-01-01');
      expect(result.candidates, <String>['claude-sonnet-4-5']);
    });

    test('Google 模型列表剥离 models/、过滤不支持 generateContent 并提取上下文长度', () async {
      late http.Request captured;
      final adapter = MultiProtocolChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          captured = request;
          return _json(<String, Object?>{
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
      final provider = _provider(
        protocol: ChatApiProtocol.googleGenerativeAi,
        baseUrl: 'https://generativelanguage.googleapis.com/v1beta',
        modelId: 'gemini-2.5-flash',
      );
      final result = await adapter.discoverModels(
        config: _config(provider),
        apiKey: _secret,
      );
      expect(
        captured.url.toString(),
        'https://generativelanguage.googleapis.com/v1beta/models',
      );
      expect(captured.headers['x-goog-api-key'], _secret);
      expect(
        result.candidates,
        <String>['gemini-2.5-flash', 'gemini-invalid-limit'],
      );
      expect(result.modelInfos.first.contextWindowTokens, 1048576);
      expect(result.modelInfos.first.supportsVision, isNull);
      expect(result.modelInfos.first.supportsThinking, isNull);
      expect(result.modelInfos.last.contextWindowTokens, isNull);
    });
  });

  group('4 协议流式响应与参数注入', () {
    test('OpenAI Completions 文本、工具调用、思考参数与 maxOutputTokensField', () async {
      final bodies = <Map<String, Object?>>[];
      final adapter = MultiProtocolChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          bodies.add(
            (jsonDecode(request.body) as Map).cast<String, Object?>(),
          );
          return _sse(<Map<String, Object?>>[
            _openAiChunk(content: '收到'),
            _openAiChunk(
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
            _openAiChunk(finishReason: 'tool_calls'),
          ]);
        }),
      );
      final provider = _provider(
        extra: const AiChatCompatExtra(
          supportsThinking: true,
          reasoningEffort: 'high',
          maxOutputTokens: 2048,
        ),
        compat: const ChatApiCompat(
          maxOutputTokensField: 'max_completion_tokens',
          thinkingWireMode: ThinkingWireMode.openaiReasoningEffort,
        ),
      );
      final result = await adapter.sendTurn(
        ChatTurnRequest(
          config: _config(provider),
          apiKey: _secret,
          messages: <AgentChatMessage>[AgentChatMessage.user('你好')],
          tools: const <AgentToolSpec>[
            AgentToolSpec(name: 'read_file', description: 'read', inputSchema: <String, Object?>{}),
          ],
        ),
      );
      expect(result.text, '收到');
      expect(result.toolCalls.single.name, 'read_file');
      expect(result.toolCalls.single.id, 'call_1');
      final body = bodies.single;
      expect(body['reasoning_effort'], 'high');
      expect(body['max_completion_tokens'], 2048);
      expect(body.containsKey('max_tokens'), isFalse);
    });

    test('OpenAI Completions openaiEnableThinking 注入 enable_thinking', () async {
      final bodies = <Map<String, Object?>>[];
      final adapter = MultiProtocolChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          bodies.add(
            (jsonDecode(request.body) as Map).cast<String, Object?>(),
          );
          return _sse(<Map<String, Object?>>[
            _openAiChunk(content: 'ok'),
            _openAiChunk(finishReason: 'stop'),
          ]);
        }),
      );
      final provider = _provider(
        modelId: 'qwen3',
        extra: const AiChatCompatExtra(
          supportsThinking: true,
          reasoningEffort: 'high',
        ),
        compat: const ChatApiCompat(
          thinkingWireMode: ThinkingWireMode.openaiEnableThinking,
        ),
      );
      final result = await adapter.sendTurn(
        ChatTurnRequest(
          config: _config(provider),
          apiKey: _secret,
          messages: <AgentChatMessage>[AgentChatMessage.user('你好')],
        ),
      );
      expect(result.text, 'ok');
      expect(bodies.single['enable_thinking'], true);
      expect(bodies.single.containsKey('reasoning_effort'), isFalse);
    });

    test('OpenAI Responses 使用 store=false 并透传自定义 reasoning.effort', () async {
      final bodies = <Map<String, Object?>>[];
      final adapter = MultiProtocolChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          bodies.add(
            (jsonDecode(request.body) as Map).cast<String, Object?>(),
          );
          return _sse(<Map<String, Object?>>[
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
      final provider = _provider(
        protocol: ChatApiProtocol.openaiResponses,
        baseUrl: 'https://api.openai.com/v1',
        modelId: 'gpt-5',
        extra: const AiChatCompatExtra(
          supportsThinking: true,
          reasoningEffort: 'xhigh',
        ),
      );
      final result = await adapter.sendTurn(
        ChatTurnRequest(
          config: _config(provider),
          apiKey: _secret,
          messages: <AgentChatMessage>[AgentChatMessage.user('你好')],
        ),
      );
      expect(result.text, '响应文本');
      expect(bodies.single['store'], false);
      expect(
        (bodies.single['reasoning'] as Map)['effort'],
        'xhigh',
      );
    });

    test('Anthropic 文本、思考签名、tool_use 回放注入、budget 参数、剥离默认 beta 与 bearer 鉴权', () async {
      final capturedRequests = <http.Request>[];
      final capturedBodies = <Map<String, Object?>>[];
      final adapter = MultiProtocolChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          capturedRequests.add(request);
          capturedBodies.add(
            (jsonDecode(request.body) as Map).cast<String, Object?>(),
          );
          // dartantic_ai 3.4.2 仅在含 tool_use 时写入 _anthropic_thinking_signature。
          return _sse(<Map<String, Object?>>[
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
      final provider = _provider(
        protocol: ChatApiProtocol.anthropicMessages,
        baseUrl: 'https://api.anthropic.com',
        modelId: 'claude-sonnet-4-5',
        extra: const AiChatCompatExtra(
          supportsThinking: true,
          thinkingBudgetTokens: 1024,
        ),
        compat: const ChatApiCompat(
          stripAnthropicDefaultBeta: true,
          authHeaderMode: ChatAuthHeaderMode.bearer,
          anthropicVersion: '2024-01-01',
          thinkingWireMode: ThinkingWireMode.anthropicBudget,
        ),
      );
      final result = await adapter.sendTurn(
        ChatTurnRequest(
          config: _config(provider),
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
      expect(
        result.providerMetadata[anthropicThinkingSignatureKey],
        'sig-abc',
      );

      // 第二轮回放：验证拦截器把签名思考块插回对应 assistant tool_use 消息开头。
      await adapter.sendTurn(
        ChatTurnRequest(
          config: _config(provider),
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

    test('modelIdOverride 不泄漏当前激活模型的思考配置', () async {
      late Map<String, Object?> body;
      final adapter = MultiProtocolChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          body = (jsonDecode(request.body) as Map).cast<String, Object?>();
          return _sse(<Map<String, Object?>>[
            _openAiChunk(content: 'ok', finishReason: 'stop'),
          ]);
        }),
      );
      final provider = _provider(
        modelId: 'reasoning-model',
        extra: const AiChatCompatExtra(
          supportsThinking: true,
          reasoningEffort: 'high',
        ),
      );
      await adapter.sendTurn(
        ChatTurnRequest(
          config: _config(provider),
          apiKey: _secret,
          modelIdOverride: 'unlisted-plain-model',
          messages: <AgentChatMessage>[AgentChatMessage.user('hi')],
        ),
      );
      expect(body.containsKey('reasoning_effort'), isFalse);
    });

    test('Anthropic adaptive effort 写入 thinking 与 output_config', () async {
      late Map<String, Object?> body;
      final adapter = MultiProtocolChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          body = (jsonDecode(request.body) as Map).cast<String, Object?>();
          return _sse(_anthropicTextEvents('ok'));
        }),
      );
      final provider = _provider(
        protocol: ChatApiProtocol.anthropicMessages,
        baseUrl: 'https://api.anthropic.com',
        modelId: 'claude-sonnet-4-5',
        extra: const AiChatCompatExtra(
          supportsThinking: true,
          reasoningEffort: 'high',
        ),
        compat: const ChatApiCompat(
          thinkingWireMode: ThinkingWireMode.anthropicAdaptiveEffort,
        ),
      );
      final result = await adapter.sendTurn(
        ChatTurnRequest(
          config: _config(provider),
          apiKey: _secret,
          messages: <AgentChatMessage>[AgentChatMessage.user('你好')],
        ),
      );
      expect(result.text, 'ok');
      expect((body['thinking'] as Map)['type'], 'adaptive');
      expect((body['output_config'] as Map)['effort'], 'high');
    });

    test('Google Gemini 流式文本与 thinkingLevel 档位注入', () async {
      late Map<String, Object?> body;
      late http.Request captured;
      final adapter = MultiProtocolChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          captured = request;
          body = (jsonDecode(request.body) as Map).cast<String, Object?>();
          return _sse(<Map<String, Object?>>[
            _googleResponse(
              parts: <Map<String, Object?>>[
                <String, Object?>{'text': '双子'},
              ],
            ),
          ]);
        }),
      );
      final provider = _provider(
        protocol: ChatApiProtocol.googleGenerativeAi,
        baseUrl: 'https://generativelanguage.googleapis.com/v1beta',
        modelId: 'gemini-3-pro-preview',
        extra: const AiChatCompatExtra(
          supportsThinking: true,
          reasoningEffort: 'high',
        ),
        compat: const ChatApiCompat(
          thinkingWireMode: ThinkingWireMode.googleThinkingLevel,
        ),
      );
      final result = await adapter.sendTurn(
        ChatTurnRequest(
          config: _config(provider),
          apiKey: _secret,
          messages: <AgentChatMessage>[AgentChatMessage.user('你好')],
        ),
      );
      expect(result.text, '双子');
      expect(
        captured.url.path,
        '/v1beta/models/gemini-3-pro-preview:streamGenerateContent',
      );
      final generationConfig =
          body['generationConfig'] as Map<String, Object?>?;
      final thinkingConfig =
          generationConfig?['thinkingConfig'] as Map<String, Object?>?;
      expect(thinkingConfig?['thinkingLevel'], isNotNull);
      expect(thinkingConfig?.containsKey('thinkingBudget'), isFalse);
    });

    test('Google Gemini Gemini 2.5 使用 thinkingBudget 且不传 thinkingLevel', () async {
      late Map<String, Object?> body;
      final adapter = MultiProtocolChatModelAdapter(
        innerClientFactory: () => MockClient((request) async {
          body = (jsonDecode(request.body) as Map).cast<String, Object?>();
          return _sse(<Map<String, Object?>>[
            _googleResponse(
              parts: <Map<String, Object?>>[
                <String, Object?>{'text': 'ok'},
              ],
            ),
          ]);
        }),
      );
      final provider = _provider(
        protocol: ChatApiProtocol.googleGenerativeAi,
        baseUrl: 'https://generativelanguage.googleapis.com/v1beta',
        modelId: 'gemini-2.5-flash',
        extra: const AiChatCompatExtra(
          supportsThinking: true,
          thinkingBudgetTokens: 512,
        ),
      );
      final result = await adapter.sendTurn(
        ChatTurnRequest(
          config: _config(provider),
          apiKey: _secret,
          messages: <AgentChatMessage>[AgentChatMessage.user('你好')],
        ),
      );
      expect(result.text, 'ok');
      final generationConfig =
          body['generationConfig'] as Map<String, Object?>?;
      final thinkingConfig =
          generationConfig?['thinkingConfig'] as Map<String, Object?>;
      expect(thinkingConfig['thinkingBudget'], 512);
      expect(thinkingConfig.containsKey('thinkingLevel'), isFalse);
    });
  });

  group('MessageTransformer 跨协议交接', () {
    test('同协议同模型保留签名，跨协议或跨模型剥离签名但保留文本', () {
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
      expect(same.last.providerMetadata[anthropicThinkingSignatureKey], 'sig-1');

      final crossProtocol = MessageTransformer.transform(
        messages: messages,
        targetProtocol: ChatApiProtocol.googleGenerativeAi,
        targetModelId: 'claude-sonnet-4-5',
      );
      expect(crossProtocol.last.thinkingBlocks, isEmpty);
      expect(
        crossProtocol.last.providerMetadata
            .containsKey(anthropicThinkingSignatureKey),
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
        crossModel.last.providerMetadata
            .containsKey(anthropicThinkingSignatureKey),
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
        missingOriginModel.single.providerMetadata
            .containsKey(anthropicThinkingSignatureKey),
        isFalse,
      );
    });

    test('tool_call.id 规范化并同步改写 tool 响应', () {
      final result = MessageTransformer.transform(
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
      final callId = result.first.toolCalls.single.id;
      expect(callId.length, lessThanOrEqualTo(64));
      expect(RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(callId), isTrue);
      expect(result.last.toolCallId, callId);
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
      final ids = openAiCollision.first.toolCalls.map((c) => c.id).toList();
      expect(ids[0], isNot(ids[1]));
      expect(ids[0].length, lessThanOrEqualTo(40));
      expect(ids[1].length, lessThanOrEqualTo(40));
    });

    test('多 system 合并到首条并补齐孤立工具响应（含非连续响应）', () {
      final result = MessageTransformer.transform(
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
      expect(result.first.role, AgentMessageRole.system);
      expect(result.first.text, contains('主规则'));
      expect(result.first.text, contains('压缩摘要'));
      expect(
        result.where((message) => message.role == AgentMessageRole.system).length,
        1,
      );
      final assistantIdx = result.indexWhere(
        (message) => message.role == AgentMessageRole.assistant,
      );
      final patchedTool = result[assistantIdx + 1];
      expect(patchedTool.role, AgentMessageRole.tool);
      expect(patchedTool.toolCallId, 'call_x');
      expect(patchedTool.text, '{"error":"CANCELLED_BY_USER"}');
    });

    test('纯文本模型剥离历史图片并保留文字占位', () {
      final result = MessageTransformer.transform(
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
      expect(result.single.images, isEmpty);
      expect(result.single.text, contains('看看图'));
      expect(result.single.text, contains('截图'));
    });
  });

  group('OpenAI SSE 去重隔离', () {
    test('按 choiceIndex 与 toolCallIndex 隔离重复 id 并清空 finish_reason', () async {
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
                    'function': <String, Object?>{'name': 'fa', 'arguments': '{"a":1}'},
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
                    'function': <String, Object?>{'name': 'fb', 'arguments': '{"b":2}'},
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
      final normalized =
          await normalizeOpenAiSseStream(raw).transform(utf8.decoder).join();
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
  });

  group('多凭据脱敏', () {
    test('覆盖 apiKey、Bearer、x-api-key、x-goog-api-key 与 ?key=', () {
      final raw =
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
  });

  group('AiChatConfig 与多供应商密钥管理', () {
    test('v1 JSON 自动迁移为 legacy_default OpenAI 兼容档案', () {
      final config = AiChatConfig.fromJson(<String, Object?>{
        'enabled': true,
        'baseUrl': 'https://gateway.example.com/v1',
        'modelId': 'gpt-4.1',
        'allowLanHttp': false,
      });
      expect(config.providers, hasLength(1));
      final legacy = config.providers.single;
      expect(legacy.id, AiChatConfig.legacyProviderId);
      expect(legacy.name, '默认配置（OpenAI 兼容）');
      expect(legacy.protocol, ChatApiProtocol.openaiCompletions);
      expect(legacy.baseUrl, 'https://gateway.example.com/v1');
      expect(legacy.activeModelId, 'gpt-4.1');
      expect(config.activeProviderId, legacy.id);
      expect(config.baseUrl, legacy.baseUrl);
    });

    test('多供应商密钥完全隔离，修改单供应商 URL 仅解绑该供应商', () async {
      final assetStore = AssetStore(cache: MemoryCache());
      addTearDown(assetStore.close);
      final secrets = MemoryAiSecretStore();
      final repo = AiSettingsRepository(
        store: assetStore,
        secretStore: secrets,
      );
      final openai = _provider(
        id: 'openai',
        name: 'OpenAI',
        baseUrl: 'https://api.openai.com/v1',
      );
      final claude = _provider(
        id: 'claude',
        name: 'Claude',
        protocol: ChatApiProtocol.anthropicMessages,
        baseUrl: 'https://api.anthropic.com',
      );
      await repo.saveChatProvider(openai, newApiKey: 'openai-key', setActive: true);
      await repo.saveChatProvider(claude, newApiKey: 'claude-key');

      expect(await repo.readProviderApiKey('openai'), 'openai-key');
      expect(await repo.readProviderApiKey('claude'), 'claude-key');
      expect(
        await repo.hasProviderApiKey('openai'),
        isTrue,
      );
      expect(await repo.readProviderKeyStatuses(), <String, bool>{
        'openai': true,
        'claude': true,
      });

      await repo.setActiveChatProvider('claude', modelId: 'claude-sonnet-4-5');
      expect((await repo.load()).chat.activeProviderId, 'claude');
      expect(await repo.readProviderApiKey('openai'), 'openai-key');

      final movedOpenAi = openai.copyWith(baseUrl: 'https://new.example.com/v1');
      await repo.saveChatProvider(movedOpenAi);
      expect(await repo.readProviderApiKey('openai'), '');
      expect(await repo.hasProviderApiKey('openai'), isFalse);
      expect(await repo.readProviderApiKey('claude'), 'claude-key');
      final loaded = (await repo.load()).chat;
      expect(loaded.providerById('openai')!.baseUrl, 'https://new.example.com/v1');
      expect(loaded.providerById('openai')!.capabilityCache, isNull);
      expect(secrets.values[AiSettingsRepository.chatApiKeyKey], isNull);
    });

    test('并发保存不同供应商串行化且互不覆盖', () async {
      final assetStore = AssetStore(cache: MemoryCache());
      addTearDown(assetStore.close);
      final secrets = MemoryAiSecretStore();
      final repo = AiSettingsRepository(
        store: assetStore,
        secretStore: secrets,
      );
      await repo.saveChatProvider(
        _provider(id: 'a', baseUrl: 'https://a.example.com/v1'),
        newApiKey: 'key-a',
      );
      await Future.wait(<Future<void>>[
        repo.saveChatProvider(
          _provider(id: 'b', baseUrl: 'https://b.example.com/v1'),
          newApiKey: 'key-b',
        ),
        repo.saveChatProvider(
          _provider(id: 'c', baseUrl: 'https://c.example.com/v1'),
          newApiKey: 'key-c',
        ),
      ]);
      final config = (await repo.load()).chat;
      expect(
        config.providers.map((p) => p.id).toSet(),
        <String>{'a', 'b', 'c'},
      );
      expect(await repo.readProviderApiKey('a'), 'key-a');
      expect(await repo.readProviderApiKey('b'), 'key-b');
      expect(await repo.readProviderApiKey('c'), 'key-c');
    });
  });

  group('供应商预设完整性', () {
    test('覆盖必需预设、分组、协议与唯一 ID', () {
      final ids = kChatProviderPresets.map((preset) => preset.id).toList();
      expect(ids.toSet().length, ids.length);
      expect(
        ids,
        containsAll(<String>[
          'openai',
          'openai_responses',
          'anthropic',
          'google',
          'deepseek',
          'openrouter',
          'siliconflow',
          'zhipu',
          'moonshot',
          'ollama',
          'custom',
        ]),
      );
      final ollama = kChatProviderPresets.firstWhere((p) => p.id == 'ollama');
      expect(ollama.requiresLanHttp, isTrue);
      expect(ollama.baseUrl, 'http://127.0.0.1:11434/v1');
      final protocols = kChatProviderPresets.map((p) => p.protocol).toSet();
      expect(protocols, containsAll(ChatApiProtocol.values));
      final groups = kChatProviderPresets.map((p) => p.group).toSet();
      expect(groups, containsAll(ProviderPresetGroup.values));
      for (final preset in kChatProviderPresets) {
        expect(preset.name.trim(), isNotEmpty);
        expect(preset.description.trim(), isNotEmpty);
        final profile = preset.toProviderProfile();
        expect(profile.presetId, preset.id);
        expect(profile.protocol, preset.protocol);
      }
    });
  });
}

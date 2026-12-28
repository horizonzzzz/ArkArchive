import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dartantic_ai/dartantic_ai.dart';
import 'package:http/http.dart' as http;

import '../ai_settings.dart';
import '../chat_model_adapter.dart';

/// Anthropic Messages 协议驱动。
class AnthropicMessagesDriver extends BaseChatProtocolDriver {
  AnthropicMessagesDriver({this._innerClientFactory});

  final http.Client Function()? _innerClientFactory;

  @override
  ChatApiProtocol get protocol => ChatApiProtocol.anthropicMessages;

  @override
  Future<ModelDiscoveryResult> discoverModels({
    required AiChatConfig config,
    required AiChatProviderProfile provider,
    required String apiKey,
    AiCancelToken? cancelToken,
  }) async {
    final validation = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
      provider.baseUrl,
      protocol: protocol,
      allowLanHttp: provider.allowLanHttp,
      compat: provider.compat,
    );
    if (!validation.isValid) {
      throw ChatModelException(
        category: ChatModelErrorCategory.invalidUrl,
        message: sanitizeAiText(
          validation.error ?? '服务地址无效',
          apiKey,
          protocol: protocol,
        ),
      );
    }
    final modelsUrl = validation.modelsUrl;
    if (modelsUrl == null || modelsUrl.isEmpty) {
      throw const ChatModelException(
        category: ChatModelErrorCategory.invalidUrl,
        message: '服务地址缺少模型列表接口',
      );
    }
    final guard = GuardedAiHttpClient(
      allowedBaseUri: Uri.parse(validation.baseUrl),
      inner: _innerClientFactory?.call() ?? http.Client(),
      cancelToken: cancelToken,
      compat: provider.compat,
    );
    try {
      final request = http.Request('GET', Uri.parse(modelsUrl));
      request.headers['Accept'] = 'application/json';
      final version = provider.compat.anthropicVersion.trim();
      request.headers['anthropic-version'] = version.isEmpty
          ? '2023-06-01'
          : version;
      request.headers['x-api-key'] = apiKey;
      applyAuthHeaderMode(request, apiKey, provider.compat.authHeaderMode);
      final streamed = await guard.send(request).timeout(
        const Duration(seconds: 20),
      );
      final response = await http.Response.fromStream(streamed);
      final status = response.statusCode;
      if (status == 404 || status == 405 || status == 501) {
        return _unavailableDiscovery(
          provider.activeModelId,
          guard.requestCount,
          '服务未提供模型列表接口（HTTP $status）',
        );
      }
      if (status == 401 || status == 403) {
        throw ChatModelException(
          category: ChatModelErrorCategory.authFailed,
          message: sanitizeAiText(
            '鉴权失败（HTTP $status），请检查 API Key 与地址配置',
            apiKey,
            protocol: protocol,
          ),
          statusCode: status,
          rawCode: 'http_$status',
        );
      }
      if (status == 429) {
        throw ChatModelException(
          category: ChatModelErrorCategory.rateLimited,
          message: '模型列表请求被限流（HTTP 429），请稍后重试',
          statusCode: status,
          retryable: true,
          rawCode: 'http_429',
        );
      }
      if (status < 200 || status >= 300) {
        throw ChatModelException(
          category: status == 400 || status == 422
              ? ChatModelErrorCategory.modelIncompatible
              : ChatModelErrorCategory.unknown,
          message: sanitizeAiText(
            '模型列表请求失败（HTTP $status）：${_shortBody(response.body)}',
            apiKey,
            protocol: protocol,
          ),
          statusCode: status,
          rawCode: 'http_$status',
        );
      }
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      final data = decoded is Map<String, dynamic> ? decoded['data'] : null;
      final ids = <String>[];
      final infos = <DiscoveredModelInfo>[];
      if (data is List) {
        for (final item in data) {
          if (item is! Map) continue;
          final id = item['id'];
          if (id is! String || id.trim().isEmpty) continue;
          final trimmed = id.trim();
          ids.add(trimmed);
          final displayName = item['display_name'];
          infos.add(
            DiscoveredModelInfo(
              id: trimmed,
              displayName: displayName is String && displayName.trim().isNotEmpty
                  ? displayName.trim()
                  : null,
            ),
          );
        }
      }
      final current = provider.activeModelId.trim();
      final selected = ids.contains(current)
          ? current
          : (ids.isEmpty ? null : ids.first);
      return ModelDiscoveryResult(
        candidates: ids,
        modelInfos: infos,
        selectedModel: selected,
        needsSelection: ids.length > 1 && selected == null,
        requestCount: guard.requestCount,
      );
    } on ChatModelException {
      rethrow;
    } catch (error) {
      throw mapAiException(
        error,
        apiKey: apiKey,
        cancelToken: cancelToken,
        protocol: protocol,
      );
    } finally {
      guard.close();
    }
  }

  @override
  Future<ProtocolTurnOutcome> executeTurn(
    ChatTurnRequest request, {
    required AiChatProviderProfile provider,
    bool applyThinkingProfile = true,
  }) async {
    final validation = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
      provider.baseUrl,
      protocol: protocol,
      allowLanHttp: provider.allowLanHttp,
      compat: provider.compat,
    );
    if (!validation.isValid) {
      return ProtocolTurnOutcome.failure(
        ChatModelException(
          category: ChatModelErrorCategory.invalidUrl,
          message: sanitizeAiText(
            validation.error ?? '服务地址无效',
            request.apiKey,
            protocol: protocol,
          ),
        ),
        0,
      );
    }
    final modelId = (request.modelIdOverride ?? provider.activeModelId).trim();
    if (modelId.isEmpty) {
      return ProtocolTurnOutcome.failure(
        const ChatModelException(
          category: ChatModelErrorCategory.modelIncompatible,
          message: '未指定模型 ID，请先发现或填写模型 ID',
        ),
        0,
      );
    }
    final profile = applyThinkingProfile ? provider.profileFor(modelId) : null;
    final thinkingEnabled =
        profile != null && profile.supportsThinking && profile.shouldSendThinkingParam;
    final wireMode = provider.compat.thinkingWireMode;
    final adaptive =
        thinkingEnabled && wireMode == ThinkingWireMode.anthropicAdaptiveEffort;
    final budgetThinking = thinkingEnabled && !adaptive;
    final budget = math.max(1024, profile?.thinkingBudgetTokens ?? 4096);
    var maxTokens = request.maxTokens ?? profile?.maxOutputTokens ?? 8192;
    if (budgetThinking) {
      maxTokens = math.max(maxTokens, budget + 2048);
    }
    final effectiveTemperature =
        (adaptive || budgetThinking) ? null : request.temperature;
    final stripBeta = provider.compat.stripAnthropicDefaultBeta;
    final version = provider.compat.anthropicVersion.trim();

    final messages = MessageTransformer.transform(
      messages: request.messages,
      targetProtocol: protocol,
      targetModelId: modelId,
      supportsVision: profile?.supportsVision ?? provider.effectiveSupportsVision,
    );
    final guard = GuardedAiHttpClient(
      allowedBaseUri: Uri.parse(validation.baseUrl),
      inner: _innerClientFactory?.call() ?? http.Client(),
      cancelToken: request.cancelToken,
      compat: provider.compat,
      requestInterceptor: (outgoing) {
        if (stripBeta) {
          removeHeaderIgnoreCase(outgoing.headers, 'anthropic-beta');
        }
        if (version.isNotEmpty) {
          setHeaderIgnoreCase(outgoing.headers, 'anthropic-version', version);
        }
        applyAuthHeaderMode(
          outgoing,
          request.apiKey,
          provider.compat.authHeaderMode,
        );
        return rewriteJsonRequest(outgoing, (body) {
          // dartantic_ai 3.4.2 的 Anthropic 映射器会丢弃 thinking 块，
          // 开启思考且含 tool_use 时必须在 JSON 请求体中按签名回放思考块。
          if (thinkingEnabled) {
            body.remove('temperature');
            _injectSignedThinkingBlocks(body, messages, modelId);
            if (adaptive) {
              final effort = profile.reasoningEffort.trim();
              body['thinking'] = <String, Object?>{'type': 'adaptive'};
              if (effort.isNotEmpty) {
                body['output_config'] = <String, Object?>{'effort': effort};
              }
            }
          }
        });
      },
    );

    AnthropicChatModel? model;
    try {
      model = AnthropicChatModel(
        name: modelId,
        apiKey: request.apiKey,
        baseUrl: Uri.parse(validation.baseUrl),
        client: guard,
        tools: buildDartanticTools(request.tools),
        enableThinking: budgetThinking,
        autoDownloadFiles: false,
        defaultOptions: AnthropicChatOptions(
          maxTokens: maxTokens,
          temperature: effectiveTemperature,
          thinkingBudgetTokens: budgetThinking ? budget : null,
        ),
      );
      final stream = model.sendStream(
        messages
            .map(
              (message) =>
                  toDartanticMessage(message, includeThinkingParts: false),
            )
            .toList(growable: false),
      );
      final aggregate = await aggregateChatStream(
        stream,
        cancelToken: request.cancelToken,
        apiKey: request.apiKey,
        protocol: protocol,
        onPartialText: request.onPartialText,
      );
      return ProtocolTurnOutcome.success(
        ChatTurnResult(
          text: aggregate.text,
          toolCalls: aggregate.toolCalls,
          usage: aggregate.usage,
          requestCount: guard.requestCount,
          modelId: modelId,
          finishReason: aggregate.finishReason,
          originProtocol: protocol,
          originModelId: modelId,
          thinkingBlocks: aggregate.thinkingBlocks,
          providerMetadata: aggregate.providerMetadata,
        ),
      );
    } catch (error) {
      final mapped = mapAiException(
        error,
        apiKey: request.apiKey,
        cancelToken: request.cancelToken,
        protocol: protocol,
      );
      return ProtocolTurnOutcome.failure(mapped, guard.requestCount);
    } finally {
      model?.dispose();
      guard.close();
    }
  }

  /// 按 tool_use ID 精准将同源同模型的签名思考块插回对应的 Anthropic assistant 消息。
  static void _injectSignedThinkingBlocks(
    Map<String, dynamic> body,
    List<AgentChatMessage> transformedMessages,
    String targetModelId,
  ) {
    final rawMessages = body['messages'];
    if (rawMessages is! List || rawMessages.isEmpty) return;
    final assistantSources = <AgentChatMessage>[
      for (final msg in transformedMessages)
        if (msg.role == AgentMessageRole.assistant &&
            msg.toolCalls.isNotEmpty &&
            msg.originProtocol == ChatApiProtocol.anthropicMessages.name &&
            msg.originModelId == targetModelId &&
            msg.thinkingBlocks.any(
              (block) =>
                  block.signature != null && block.signature!.isNotEmpty,
            ))
          msg,
    ];
    if (assistantSources.isEmpty) return;
    for (final rawMsg in rawMessages) {
      if (rawMsg is! Map<String, dynamic>) continue;
      if (rawMsg['role'] != 'assistant') continue;
      final content = rawMsg['content'];
      if (content is! List || content.isEmpty) continue;
      final toolUseIds = <String>{
        for (final block in content)
          if (block is Map && block['type'] == 'tool_use' && block['id'] is String)
            block['id'] as String,
      };
      if (toolUseIds.isEmpty) continue;
      final hasThinkingAlready = content.any(
        (block) =>
            block is Map &&
            (block['type'] == 'thinking' ||
                block['type'] == 'redacted_thinking'),
      );
      if (hasThinkingAlready) continue;
      AgentChatMessage? match;
      for (final candidate in assistantSources) {
        if (candidate.toolCalls.any((call) => toolUseIds.contains(call.id))) {
          match = candidate;
          break;
        }
      }
      if (match == null) continue;
      final injected = <Object?>[
        for (final block in match.thinkingBlocks)
          if (block.signature != null && block.signature!.isNotEmpty)
            <String, Object?>{
              'type': 'thinking',
              'thinking': block.text,
              'signature': block.signature!,
            },
      ];
      if (injected.isEmpty) continue;
      rawMsg['content'] = <Object?>[...injected, ...content];
    }
  }

  static String _shortBody(String body) {
    final compact = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    return compact.length <= 300 ? compact : '${compact.substring(0, 300)}...';
  }

  static ModelDiscoveryResult _unavailableDiscovery(
    String currentModelId,
    int requestCount,
    String message,
  ) => ModelDiscoveryResult(
    candidates: currentModelId.trim().isEmpty
        ? const <String>[]
        : <String>[currentModelId.trim()],
    modelInfos: const <DiscoveredModelInfo>[],
    listUnavailable: true,
    diagnosticMessage: message,
    requestCount: requestCount,
  );
}

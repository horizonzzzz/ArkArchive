import 'dart:async';

import 'package:dartantic_ai/dartantic_ai.dart';
import 'package:http/http.dart' as http;

import '../ai_settings.dart';
import '../chat_model_adapter.dart';

/// OpenAI Chat Completions 协议驱动。
class OpenAIChatCompletionsDriver extends BaseChatProtocolDriver {
  OpenAIChatCompletionsDriver({this._innerClientFactory});

  final http.Client Function()? _innerClientFactory;

  @override
  ChatApiProtocol get protocol => ChatApiProtocol.openaiCompletions;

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
    try {
      return await fetchOpenAiCompatibleModels(
        validation: validation,
        currentModelId: provider.activeModelId,
        apiKey: apiKey,
        innerClient: _innerClientFactory?.call(),
        cancelToken: cancelToken,
        compat: provider.compat,
        authHeaderMode: provider.compat.authHeaderMode,
      );
    } on ChatModelException catch (error) {
      throw mapAiException(error, apiKey: apiKey, protocol: protocol);
    } catch (error) {
      throw mapAiException(
        error,
        apiKey: apiKey,
        cancelToken: cancelToken,
        protocol: protocol,
      );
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
    final maxOutputTokens = request.maxTokens ?? profile?.maxOutputTokens;
    final maxTokensField = provider.compat.maxOutputTokensField.trim();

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
      normalizeOpenAiSse: true,
      thinkingProfile: thinkingEnabled ? profile : null,
      requestInterceptor: (outgoing) {
        applyAuthHeaderMode(
          outgoing,
          request.apiKey,
          provider.compat.authHeaderMode,
        );
        return rewriteJsonRequest(outgoing, (body) {
          restoreOpenAiToolSchemas(body, request.tools, isResponses: false);
          if (maxTokensField.isNotEmpty && maxTokensField != 'max_tokens') {
            final existing = body.remove('max_tokens');
            if (existing != null) body[maxTokensField] = existing;
          }
          if (!thinkingEnabled) return;
          final effort = profile.reasoningEffort.trim();
          if (wireMode == ThinkingWireMode.openaiEnableThinking) {
            body['enable_thinking'] = true;
            body.remove('reasoning_effort');
            return;
          }
          if (effort.isNotEmpty) {
            body['reasoning_effort'] = effort;
          }
        });
      },
    );

    OpenAIChatModel? model;
    try {
      model = OpenAIChatModel(
        name: modelId,
        apiKey: request.apiKey,
        baseUrl: Uri.parse(validation.baseUrl),
        client: guard,
        tools: buildDartanticTools(request.tools),
        defaultOptions: OpenAIChatOptions(
          temperature: request.temperature,
          maxTokens: maxOutputTokens,
        ),
      );
      final stream = model.sendStream(
        messages.map(toDartanticMessage).toList(growable: false),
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
}

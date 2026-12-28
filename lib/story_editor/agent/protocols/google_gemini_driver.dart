import 'dart:async';
import 'dart:convert';

import 'package:dartantic_ai/dartantic_ai.dart';
import 'package:http/http.dart' as http;

import '../ai_settings.dart';
import '../chat_model_adapter.dart';

/// Google Gemini（Generative Language API）协议驱动。
class GoogleGeminiDriver extends BaseChatProtocolDriver {
  GoogleGeminiDriver({this._innerClientFactory});

  final http.Client Function()? _innerClientFactory;

  @override
  ChatApiProtocol get protocol => ChatApiProtocol.googleGenerativeAi;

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
      request.headers['x-goog-api-key'] = apiKey;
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
      final models = decoded is Map<String, dynamic>
          ? decoded['models']
          : null;
      final ids = <String>[];
      final infos = <DiscoveredModelInfo>[];
      if (models is List) {
        for (final item in models) {
          if (item is! Map) continue;
          final rawName = item['name'];
          if (rawName is! String || rawName.trim().isEmpty) continue;
          final methods = item['supportedGenerationMethods'];
          if (methods is List &&
              !methods.any((method) => method == 'generateContent')) {
            continue;
          }
          var id = rawName.trim();
          if (id.startsWith('models/')) {
            id = id.substring('models/'.length);
          }
          if (id.isEmpty || ids.contains(id)) continue;
          ids.add(id);
          final displayName = item['displayName'];
          final inputLimit = item['inputTokenLimit'];
          final int? contextWindowTokens = inputLimit is int
              ? (inputLimit > 0 ? inputLimit : null)
              : (inputLimit is num && inputLimit.isFinite && inputLimit > 0
                    ? inputLimit.toInt()
                    : null);
          infos.add(
            DiscoveredModelInfo(
              id: id,
              displayName: displayName is String && displayName.trim().isNotEmpty
                  ? displayName.trim()
                  : null,
              // 仅读取服务显式声明的字段，不凭模型名猜测视觉或思考能力。
              contextWindowTokens: contextWindowTokens,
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
    final effort = profile?.reasoningEffort.trim() ?? '';
    final lowerModel = modelId.toLowerCase();
    final useLevel =
        thinkingEnabled &&
        (wireMode == ThinkingWireMode.googleThinkingLevel ||
            (wireMode != ThinkingWireMode.googleThinkingBudget &&
                lowerModel.contains('gemini-3') &&
                (effort.isNotEmpty || profile.thinkingBudgetTokens == null)));
    final thinkingLevel = useLevel ? _mapThinkingLevel(effort) : null;
    final thinkingBudget = thinkingEnabled && !useLevel
        ? (profile.thinkingBudgetTokens ?? -1)
        : null;
    // 禁止同时传入 thinkingLevel 与 thinkingBudgetTokens，否则 SDK 抛 ArgumentError。
    assert(thinkingLevel == null || thinkingBudget == null);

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
      thinkingProfile: thinkingEnabled ? profile : null,
      requestInterceptor: (outgoing) {
        applyAuthHeaderMode(
          outgoing,
          request.apiKey,
          provider.compat.authHeaderMode,
        );
        return outgoing;
      },
    );

    GoogleChatModel? model;
    try {
      model = GoogleChatModel(
        name: modelId,
        apiKey: request.apiKey,
        baseUrl: Uri.parse(validation.baseUrl),
        client: guard,
        tools: buildDartanticTools(request.tools),
        enableThinking: thinkingEnabled,
        defaultOptions: GoogleChatModelOptions(
          temperature: request.temperature,
          maxOutputTokens: request.maxTokens ?? profile?.maxOutputTokens,
          thinkingLevel: thinkingLevel,
          thinkingBudgetTokens: thinkingBudget,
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

  static GoogleThinkingLevel _mapThinkingLevel(String raw) {
    final value = raw.trim().toLowerCase();
    return switch (value) {
      'minimal' => GoogleThinkingLevel.minimal,
      'low' => GoogleThinkingLevel.low,
      'medium' => GoogleThinkingLevel.medium,
      'high' || 'xhigh' || 'max' => GoogleThinkingLevel.high,
      _ => GoogleThinkingLevel.medium,
    };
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

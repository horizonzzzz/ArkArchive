import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartantic_ai/dartantic_ai.dart';
import 'package:http/http.dart' as http;

import '../ai_settings.dart';
import '../chat_model_adapter.dart';

import 'openai_completions_driver.dart';
import 'openai_responses_driver.dart';
import 'anthropic_messages_driver.dart';
import 'google_gemini_driver.dart';

/// dartantic_ai 3.4.2 内部使用的 Anthropic 思考签名元数据键。
const String anthropicThinkingSignatureKey = '_anthropic_thinking_signature';

/// dartantic_ai 3.4.2 内部使用的 Google 思考签名元数据键。
const String googleThinkingSignaturesKey = '_google_thought_signatures';

/// 渲染层或控制器可用的取消令牌，支持同步通知监听者。
class AiCancelToken {
  final Set<void Function()> _listeners = <void Function()>{};
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  /// 注册取消回调；若令牌已取消则立即回调。
  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final snapshot = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final listener in snapshot) {
      try {
        listener();
      } catch (_) {
        // 单个监听者异常不得阻断其他取消回调。
      }
    }
  }
}

enum ChatModelErrorCategory {
  invalidUrl,
  authFailed,
  rateLimited,
  modelIncompatible,
  networkUnreachable,
  cancelled,
  unknown,
}

/// 对外统一的模型调用异常；[message] 已脱敏，不得包含 API Key。
class ChatModelException implements Exception {
  const ChatModelException({
    required this.category,
    required this.message,
    this.statusCode,
    this.retryable = false,
    this.rawCode,
  });

  final ChatModelErrorCategory category;
  final String message;
  final int? statusCode;
  final bool retryable;
  final String? rawCode;

  @override
  String toString() =>
      'ChatModelException(${category.name}, statusCode: $statusCode, '
      'retryable: $retryable): $message';
}

/// 多凭据脱敏：覆盖明文 Key、Bearer、x-api-key、x-goog-api-key 与 URL `?key=`。
String sanitizeAiText(
  String text,
  String apiKey, {
  ChatApiProtocol? protocol,
}) {
  var result = text;
  final trimmedKey = apiKey.trim();
  if (trimmedKey.isNotEmpty) {
    result = result.replaceAll(trimmedKey, '[REDACTED]');
  }
  result = result.replaceAllMapped(
    RegExp(r'(x-api-key|x-goog-api-key|api-key)\s*[:=]\s*[^\s,;)\]}"]+',
        caseSensitive: false),
    (match) => '${match.group(1)}: [REDACTED]',
  );
  result = result.replaceAllMapped(
    RegExp(r'([?&]key=)[^&\s#]+', caseSensitive: false),
    (match) => '${match.group(1)}[REDACTED]',
  );
  result = result.replaceAll(
    RegExp(r'Bearer\s+[A-Za-z0-9._\-~+/=]+', caseSensitive: false),
    'Bearer [REDACTED]',
  );
  result = result.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (result.length > 320) {
    result = '${result.substring(0, 320)}…';
  }
  return result;
}

/// 与 [sanitizeAiText] 等价的多凭据脱敏入口。
String redactSensitiveText(String text, String apiKey) =>
    sanitizeAiText(text, apiKey);

/// 与 [sanitizeAiText] 等价的多凭据脱敏入口。
String sanitizeProviderText(
  String text, {
  required String apiKey,
  ChatApiProtocol? protocol,
}) => sanitizeAiText(text, apiKey, protocol: protocol);

ChatModelException sanitizeAiException(
  ChatModelException error,
  String apiKey, {
  ChatApiProtocol? protocol,
}) => ChatModelException(
  category: error.category,
  message: sanitizeAiText(error.message, apiKey, protocol: protocol),
  statusCode: error.statusCode,
  retryable: error.retryable,
  rawCode: error.rawCode,
);

int? _readErrorStatusCode(Object error) {
  try {
    final value = (error as dynamic).statusCode;
    if (value is int) return value;
  } catch (_) {
    // 非 HTTP 异常没有 statusCode 字段。
  }
  return null;
}

String? _readErrorStringField(Object error, String field) {
  try {
    final dynamic value = field == 'code'
        ? (error as dynamic).code
        : (error as dynamic).type;
    if (value == null) return null;
    final text = value.toString().trim();
    return text.isEmpty ? null : text;
  } catch (_) {
    return null;
  }
}

String _readRawErrorMessage(Object error) {
  try {
    final dynamic message = (error as dynamic).message;
    if (message is String && message.trim().isNotEmpty) {
      return message.trim();
    }
  } catch (_) {
    // 回退到 toString。
  }
  return error.toString();
}

/// 将底层 SDK / HTTP 异常映射为统一且已脱敏的 [ChatModelException]。
ChatModelException mapAiException(
  Object error, {
  required String apiKey,
  AiCancelToken? cancelToken,
  ChatApiProtocol? protocol,
}) {
  if (error is ChatModelException) {
    return sanitizeAiException(error, apiKey, protocol: protocol);
  }
  final typeName = error.runtimeType.toString();
  if ((cancelToken?.isCancelled ?? false) ||
      typeName.contains('AbortedException')) {
    return const ChatModelException(
      category: ChatModelErrorCategory.cancelled,
      message: '请求已取消',
    );
  }

  final statusCode = _readErrorStatusCode(error);
  final rawCode = _readErrorStringField(error, 'code') ?? typeName;
  final detail = sanitizeAiText(
    _readRawErrorMessage(error),
    apiKey,
    protocol: protocol,
  );

  if (statusCode == 401 || statusCode == 403) {
    return ChatModelException(
      category: ChatModelErrorCategory.authFailed,
      message: statusCode == 401
          ? '鉴权失败，请检查 API Key 是否有效'
          : '当前 API Key 无权访问该服务',
      statusCode: statusCode,
      rawCode: rawCode,
    );
  }
  if (statusCode == 429) {
    return ChatModelException(
      category: ChatModelErrorCategory.rateLimited,
      message: '请求过于频繁，服务已限流，请稍后重试',
      statusCode: statusCode,
      retryable: true,
      rawCode: rawCode,
    );
  }
  if (statusCode == 400 || statusCode == 404 || statusCode == 422) {
    return ChatModelException(
      category: ChatModelErrorCategory.modelIncompatible,
      message: detail.isEmpty
          ? '模型或请求参数与服务不兼容（HTTP $statusCode）'
          : '模型或请求参数与服务不兼容：$detail',
      statusCode: statusCode,
      rawCode: rawCode,
    );
  }
  if (statusCode == 408) {
    return ChatModelException(
      category: ChatModelErrorCategory.networkUnreachable,
      message: detail.isEmpty ? '请求超时' : '请求超时：$detail',
      statusCode: statusCode,
      retryable: true,
      rawCode: rawCode,
    );
  }
  if (statusCode != null && statusCode >= 500) {
    return ChatModelException(
      category: ChatModelErrorCategory.unknown,
      message: detail.isEmpty
          ? '服务端错误（HTTP $statusCode）'
          : '服务端错误（HTTP $statusCode）：$detail',
      statusCode: statusCode,
      retryable: true,
      rawCode: rawCode,
    );
  }
  if (error is SocketException ||
      error is HandshakeException ||
      error is HttpException ||
      error is http.ClientException ||
      error is TimeoutException ||
      typeName.contains('ConnectionException') ||
      typeName.contains('RequestTimeoutException') ||
      typeName.contains('ClientException')) {
    return ChatModelException(
      category: ChatModelErrorCategory.networkUnreachable,
      message: detail.isEmpty ? '无法连接服务' : '无法连接服务：$detail',
      statusCode: statusCode,
      retryable: true,
      rawCode: rawCode,
    );
  }
  if (error is FormatException ||
      typeName.contains('ParseException') ||
      typeName.contains('StreamException')) {
    return ChatModelException(
      category: ChatModelErrorCategory.modelIncompatible,
      message: detail.isEmpty ? '服务返回内容无法解析' : '服务返回内容无法解析：$detail',
      statusCode: statusCode,
      rawCode: rawCode,
    );
  }
  if (error is ArgumentError || error is TypeError) {
    return ChatModelException(
      category: ChatModelErrorCategory.modelIncompatible,
      message: detail.isEmpty ? '模型请求构造不兼容' : '模型请求构造不兼容：$detail',
      statusCode: statusCode,
      rawCode: rawCode,
    );
  }
  return ChatModelException(
    category: ChatModelErrorCategory.unknown,
    message: detail.isEmpty ? '模型调用失败' : '模型调用失败：$detail',
    statusCode: statusCode,
    rawCode: rawCode,
  );
}

/// 修改 HTTP 请求 JSON 请求体并重建请求，自动剔除旧 content-length。
http.BaseRequest rewriteJsonRequest(
  http.BaseRequest request,
  void Function(Map<String, dynamic> body) mutate,
) {
  if (request is! http.Request) return request;
  Object? decoded;
  try {
    decoded = jsonDecode(utf8.decode(request.bodyBytes));
  } on FormatException {
    return request;
  }
  if (decoded is! Map<String, dynamic>) return request;
  mutate(decoded);
  final rewritten = http.Request(request.method, request.url)
    ..followRedirects = false
    ..persistentConnection = request.persistentConnection;
  request.headers.forEach((key, value) {
    if (key.toLowerCase() == 'content-length') return;
    rewritten.headers[key] = value;
  });
  rewritten.bodyBytes = utf8.encode(jsonEncode(decoded));
  return rewritten;
}

/// 按大小写不敏感方式移除请求头（避免在 http 的自定义 Map 上使用 removeWhere）。
void removeHeaderIgnoreCase(Map<String, String> headers, String name) {
  final target = name.toLowerCase();
  final keys = headers.keys.where((key) => key.toLowerCase() == target).toList();
  for (final key in keys) {
    headers.remove(key);
  }
}

void setHeaderIgnoreCase(
  Map<String, String> headers,
  String name,
  String value,
) {
  removeHeaderIgnoreCase(headers, name);
  headers[name] = value;
}

/// 按兼容配置改写鉴权头，支持在协议默认/Bearer/x-api-key/x-goog-api-key 间切换。
void applyAuthHeaderMode(
  http.BaseRequest request,
  String apiKey,
  ChatAuthHeaderMode mode,
) {
  final headers = request.headers;
  switch (mode) {
    case ChatAuthHeaderMode.protocolDefault:
      return;
    case ChatAuthHeaderMode.bearer:
      removeHeaderIgnoreCase(headers, 'x-api-key');
      removeHeaderIgnoreCase(headers, 'x-goog-api-key');
      removeHeaderIgnoreCase(headers, 'api-key');
      setHeaderIgnoreCase(headers, 'Authorization', 'Bearer $apiKey');
    case ChatAuthHeaderMode.xApiKey:
      removeHeaderIgnoreCase(headers, 'authorization');
      removeHeaderIgnoreCase(headers, 'x-goog-api-key');
      setHeaderIgnoreCase(headers, 'x-api-key', apiKey);
    case ChatAuthHeaderMode.xGoogApiKey:
      removeHeaderIgnoreCase(headers, 'authorization');
      removeHeaderIgnoreCase(headers, 'x-api-key');
      setHeaderIgnoreCase(headers, 'x-goog-api-key', apiKey);
  }
}

/// 协议驱动层的单轮执行结果（错误不抛出，便于能力探针统一处理）。
class ProtocolTurnOutcome {
  const ProtocolTurnOutcome._({
    required this.result,
    required this.error,
    required this.requestCount,
  });

  factory ProtocolTurnOutcome.success(ChatTurnResult result) =>
      ProtocolTurnOutcome._(
        result: result,
        error: null,
        requestCount: result.requestCount,
      );

  factory ProtocolTurnOutcome.failure(
    ChatModelException error,
    int requestCount,
  ) => ProtocolTurnOutcome._(
    result: null,
    error: error,
    requestCount: requestCount,
  );

  final ChatTurnResult? result;
  final ChatModelException? error;
  final int requestCount;
}

/// 单一 API 协议的驱动接口。
abstract interface class ChatProtocolDriver {
  ChatApiProtocol get protocol;

  Future<ModelDiscoveryResult> discoverModels({
    required AiChatConfig config,
    required AiChatProviderProfile provider,
    required String apiKey,
    AiCancelToken? cancelToken,
  });

  Future<CapabilityProbeResult> probeCapabilities({
    required AiChatConfig config,
    required AiChatProviderProfile provider,
    required String apiKey,
    String? modelId,
    AiCancelToken? cancelToken,
  });

  Future<ChatTurnResult> sendTurn(
    ChatTurnRequest request, {
    required AiChatProviderProfile provider,
  });
}

/// 合法的最小 4×4 纯红 PNG，仅用于识图能力探针，不含任何作品内容。
const String probePngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEElEQVR4nGP4z8'
    'AARwzEcQCukw/x0F8jngAAAABJRU5ErkJggg==';

const AgentToolSpec echoProbeToolSpec = AgentToolSpec(
  name: 'echo_probe',
  description: '无副作用探测工具：将传入的 token 原样回传。',
  inputSchema: <String, Object?>{
    'type': 'object',
    'properties': <String, Object?>{
      'token': <String, Object?>{'type': 'string', 'description': '任意短字符串'},
    },
    'required': <Object?>['token'],
  },
);

const String toolProbePrompt = '请调用 echo_probe 工具并传入 token="ping"，不要输出其他内容。';
const String visionProbePrompt = '请用一句话描述这张图片的主要颜色。';

/// 提供统一能力探针与发送入口的驱动基类。
abstract class BaseChatProtocolDriver implements ChatProtocolDriver {
  const BaseChatProtocolDriver();

  /// 执行单轮对话；出错时返回带错误分类的结果而非抛出。
  Future<ProtocolTurnOutcome> executeTurn(
    ChatTurnRequest request, {
    required AiChatProviderProfile provider,
    bool applyThinkingProfile = true,
  });

  @override
  Future<ChatTurnResult> sendTurn(
    ChatTurnRequest request, {
    required AiChatProviderProfile provider,
  }) async {
    final outcome = await executeTurn(request, provider: provider);
    if (outcome.error != null) throw outcome.error!;
    return outcome.result!;
  }

  @override
  Future<CapabilityProbeResult> probeCapabilities({
    required AiChatConfig config,
    required AiChatProviderProfile provider,
    required String apiKey,
    String? modelId,
    AiCancelToken? cancelToken,
  }) async {
    final validation = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
      provider.baseUrl,
      protocol: protocol,
      allowLanHttp: provider.allowLanHttp,
      compat: provider.compat,
    );
    final testedAt = DateTime.now().toUtc();
    final resolvedModel = (modelId ?? provider.activeModelId).trim();
    if (!validation.isValid) {
      return CapabilityProbeResult(
        baseUrl: provider.baseUrl.trim(),
        resolvedModel: resolvedModel,
        authOk: false,
        toolsOk: false,
        visionOk: false,
        errorCategory: ChatModelErrorCategory.invalidUrl,
        errorSummary: sanitizeAiText(
          validation.error ?? '服务地址无效',
          apiKey,
          protocol: protocol,
        ),
        requestCount: 0,
        testedAt: testedAt,
      );
    }
    final baseUrl = validation.baseUrl;
    if (resolvedModel.isEmpty) {
      return CapabilityProbeResult(
        baseUrl: baseUrl,
        resolvedModel: resolvedModel,
        authOk: false,
        toolsOk: false,
        visionOk: false,
        errorCategory: ChatModelErrorCategory.modelIncompatible,
        errorSummary: '未指定模型 ID，请先发现或填写模型 ID',
        requestCount: 0,
        testedAt: testedAt,
      );
    }

    var requestCount = 0;
    var authOk = false;
    var toolsOk = false;
    var visionOk = false;
    ChatModelException? fatal;

    final toolProbeRequest = ChatTurnRequest(
      config: config,
      apiKey: apiKey,
      provider: provider,
      modelIdOverride: resolvedModel,
      messages: <AgentChatMessage>[AgentChatMessage.user(toolProbePrompt)],
      tools: const <AgentToolSpec>[echoProbeToolSpec],
      cancelToken: cancelToken,
    );
    final firstOutcome = await executeTurn(
      toolProbeRequest,
      provider: provider,
      applyThinkingProfile: false,
    );
    requestCount += firstOutcome.requestCount;
    if (firstOutcome.error != null) {
      final error = firstOutcome.error!;
      if (_isToolUnsupportedError(error)) {
        authOk = true;
        toolsOk = false;
      } else {
        fatal = error;
      }
    } else {
      authOk = true;
      final firstResult = firstOutcome.result!;
      final call = _findEchoProbeCall(firstResult.toolCalls);
      if (call == null) {
        toolsOk = false;
      } else {
        final roundTripRequest = ChatTurnRequest(
          config: config,
          apiKey: apiKey,
          provider: provider,
          modelIdOverride: resolvedModel,
          messages: <AgentChatMessage>[
            AgentChatMessage.user(toolProbePrompt),
            AgentChatMessage.assistant(
              firstResult.text,
              toolCalls: <AgentToolCall>[call],
            ),
            AgentChatMessage.tool(
              toolCallId: call.id,
              toolName: call.name,
              content: jsonEncode(<String, Object?>{
                'echo': call.arguments['token'] ?? '',
              }),
            ),
          ],
          tools: const <AgentToolSpec>[echoProbeToolSpec],
          cancelToken: cancelToken,
        );
        final roundTripOutcome = await executeTurn(
          roundTripRequest,
          provider: provider,
          applyThinkingProfile: false,
        );
        requestCount += roundTripOutcome.requestCount;
        if (roundTripOutcome.error != null) {
          final error = roundTripOutcome.error!;
          if (_isToolUnsupportedError(error)) {
            toolsOk = false;
          } else {
            fatal = error;
          }
        } else {
          toolsOk = true;
        }
      }
    }

    if (fatal == null && authOk) {
      final visionRequest = ChatTurnRequest(
        config: config,
        apiKey: apiKey,
        provider: provider,
        modelIdOverride: resolvedModel,
        messages: <AgentChatMessage>[
          AgentChatMessage.user(
            visionProbePrompt,
            images: <AgentImageAttachment>[
              AgentImageAttachment(
                bytes: base64Decode(probePngBase64),
                mimeType: 'image/png',
                label: 'probe.png',
              ),
            ],
          ),
        ],
        tools: const <AgentToolSpec>[],
        cancelToken: cancelToken,
      );
      final visionOutcome = await executeTurn(
        visionRequest,
        provider: provider,
        applyThinkingProfile: false,
      );
      requestCount += visionOutcome.requestCount;
      if (visionOutcome.error != null) {
        final error = visionOutcome.error!;
        if (_isVisionUnsupportedError(error)) {
          visionOk = false;
        } else {
          fatal = error;
        }
      } else {
        visionOk = true;
      }
    }

    return CapabilityProbeResult(
      baseUrl: baseUrl,
      resolvedModel: resolvedModel,
      authOk: authOk,
      toolsOk: toolsOk,
      visionOk: visionOk,
      errorCategory: fatal?.category,
      errorSummary: fatal == null
          ? null
          : sanitizeAiText(fatal.message, apiKey, protocol: protocol),
      requestCount: requestCount,
      testedAt: testedAt,
    );
  }

  bool _isToolUnsupportedError(ChatModelException error) =>
      error.category == ChatModelErrorCategory.modelIncompatible &&
      (error.statusCode == 400 || error.statusCode == 422);

  bool _isVisionUnsupportedError(ChatModelException error) {
    final status = error.statusCode;
    return error.category == ChatModelErrorCategory.modelIncompatible &&
        (status == 400 || status == 415 || status == 422);
  }

  AgentToolCall? _findEchoProbeCall(List<AgentToolCall> calls) {
    for (final call in calls) {
      if (call.name == 'echo_probe') return call;
    }
    return calls.isEmpty ? null : calls.first;
  }
}

/// 负责按协议分发发现模型、能力探针与对话请求的注册表。
class ChatProtocolRegistry {
  ChatProtocolRegistry({
    List<ChatProtocolDriver>? drivers,
    http.Client Function()? innerClientFactory,
  }) : _drivers = <ChatApiProtocol, ChatProtocolDriver>{
         for (final driver
             in drivers ??
                 defaultDrivers(innerClientFactory: innerClientFactory))
           driver.protocol: driver,
       };

  final Map<ChatApiProtocol, ChatProtocolDriver> _drivers;

  static List<ChatProtocolDriver> defaultDrivers({
    http.Client Function()? innerClientFactory,
  }) => <ChatProtocolDriver>[
    OpenAIChatCompletionsDriver(innerClientFactory: innerClientFactory),
    OpenAIResponsesDriver(innerClientFactory: innerClientFactory),
    AnthropicMessagesDriver(innerClientFactory: innerClientFactory),
    GoogleGeminiDriver(innerClientFactory: innerClientFactory),
  ];

  ChatProtocolDriver driverFor(ChatApiProtocol protocol) {
    final driver = _drivers[protocol];
    if (driver == null) {
      throw ChatModelException(
        category: ChatModelErrorCategory.modelIncompatible,
        message: '不支持的 API 协议：${protocol.name}',
      );
    }
    return driver;
  }

  Future<ModelDiscoveryResult> discoverModels({
    required AiChatConfig config,
    required AiChatProviderProfile provider,
    required String apiKey,
    AiCancelToken? cancelToken,
  }) => driverFor(provider.protocol).discoverModels(
    config: config,
    provider: provider,
    apiKey: apiKey,
    cancelToken: cancelToken,
  );

  Future<CapabilityProbeResult> probeCapabilities({
    required AiChatConfig config,
    required AiChatProviderProfile provider,
    required String apiKey,
    String? modelId,
    AiCancelToken? cancelToken,
  }) => driverFor(provider.protocol).probeCapabilities(
    config: config,
    provider: provider,
    apiKey: apiKey,
    modelId: modelId,
    cancelToken: cancelToken,
  );

  Future<ChatTurnResult> sendTurn(
    ChatTurnRequest request, {
    required AiChatProviderProfile provider,
  }) => driverFor(provider.protocol).sendTurn(request, provider: provider);
}

/// 流式响应聚合器：统一汇总正文、工具调用、用量、思考块与提供方元数据。
class StreamChatAggregate {
  final StringBuffer _textBuffer = StringBuffer();
  final StringBuffer _thinkingBuffer = StringBuffer();
  final Map<String, AgentToolCall> _toolCalls = <String, AgentToolCall>{};
  ChatTokenUsage usage = const ChatTokenUsage();
  String? finishReason;
  String? thinkingSignature;
  Map<String, Object?> providerMetadata = <String, Object?>{};

  String get text => _textBuffer.toString();
  List<AgentToolCall> get toolCalls => _toolCalls.values.toList(growable: false);

  List<AgentThinkingBlock> get thinkingBlocks {
    final thinking = _thinkingBuffer.toString();
    final signature = thinkingSignature;
    if (thinking.isEmpty && (signature == null || signature.isEmpty)) {
      return const <AgentThinkingBlock>[];
    }
    return <AgentThinkingBlock>[
      AgentThinkingBlock(
        text: thinking,
        signature: signature == null || signature.isEmpty ? null : signature,
      ),
    ];
  }

  void add(ChatResult<ChatMessage> result) {
    final output = result.output;
    final messageToolCalls = output.toolCalls;
    if (messageToolCalls.isNotEmpty) {
      // 末尾完整消息包含累计文本，覆盖增量缓冲以避免重复拼接。
      if (output.text.isNotEmpty) {
        _textBuffer
          ..clear()
          ..write(output.text);
      }
      for (var index = 0; index < messageToolCalls.length; index++) {
        final part = messageToolCalls[index];
        final id = part.callId.trim().isNotEmpty
            ? part.callId
            : 'call_${_toolCalls.length}_$index';
        _toolCalls[id] = AgentToolCall(
          id: id,
          name: part.toolName,
          arguments: part.arguments ?? const <String, Object?>{},
        );
      }
    } else if (output.text.isNotEmpty) {
      _textBuffer.write(output.text);
    }

    for (final part in output.parts) {
      if (part is ThinkingPart && part.text.isNotEmpty) {
        _thinkingBuffer.write(part.text);
      }
    }
    final outputSignature = output.metadata[anthropicThinkingSignatureKey];
    if (outputSignature is String && outputSignature.isNotEmpty) {
      thinkingSignature = outputSignature;
    }
    final resultSignature = result.metadata[anthropicThinkingSignatureKey];
    if (resultSignature is String && resultSignature.isNotEmpty) {
      thinkingSignature = resultSignature;
    }
    if (result.metadata.isNotEmpty) {
      providerMetadata = <String, Object?>{
        ...providerMetadata,
        ...Map<String, Object?>.from(result.metadata),
      };
    }
    if (output.metadata.isNotEmpty) {
      providerMetadata = <String, Object?>{
        ...providerMetadata,
        ...Map<String, Object?>.from(output.metadata),
      };
    }

    final resultUsage = result.usage;
    if (resultUsage != null &&
        (resultUsage.promptTokens != null ||
            resultUsage.responseTokens != null ||
            resultUsage.totalTokens != null)) {
      usage = ChatTokenUsage(
        promptTokens: resultUsage.promptTokens,
        completionTokens: resultUsage.responseTokens,
        totalTokens: resultUsage.totalTokens,
      );
    }
    final mappedFinish = _mapFinishReason(result.finishReason);
    if (mappedFinish != null) finishReason = mappedFinish;
  }

  String? _mapFinishReason(FinishReason? reason) {
    if (reason == null) return null;
    return switch (reason) {
      FinishReason.stop => 'stop',
      FinishReason.length => 'length',
      FinishReason.toolCalls => 'tool_calls',
      FinishReason.contentFilter => 'content_filter',
      FinishReason.recitation => 'recitation',
      FinishReason.unspecified => null,
    };
  }
}

/// 聚合 dartantic 流并处理取消与增量回调。
Future<StreamChatAggregate> aggregateChatStream(
  Stream<ChatResult<ChatMessage>> stream, {
  required AiCancelToken? cancelToken,
  required String apiKey,
  ChatApiProtocol? protocol,
  void Function(String cumulativeText)? onPartialText,
}) {
  final completer = Completer<StreamChatAggregate>();
  final aggregate = StreamChatAggregate();
  late final StreamSubscription<ChatResult<ChatMessage>> subscription;
  var cancelHandled = false;

  void completeError(Object error, [StackTrace? stackTrace]) {
    if (completer.isCompleted) return;
    if (stackTrace != null) {
      completer.completeError(error, stackTrace);
    } else {
      completer.completeError(error);
    }
  }

  void onCancel() {
    if (cancelHandled || completer.isCompleted) return;
    cancelHandled = true;
    unawaited(subscription.cancel().catchError((_) {}));
    completeError(
      const ChatModelException(
        category: ChatModelErrorCategory.cancelled,
        message: '请求已取消',
      ),
    );
  }

  subscription = stream.listen(
    (chunk) {
      final previousText = aggregate.text;
      aggregate.add(chunk);
      final nextText = aggregate.text;
      if (onPartialText != null &&
          nextText != previousText &&
          nextText.isNotEmpty &&
          !(cancelToken?.isCancelled ?? false)) {
        try {
          onPartialText(nextText);
        } catch (_) {
          // 展示回调异常不得中断模型响应聚合。
        }
      }
    },
    onError: (Object error, StackTrace stackTrace) {
      completeError(
        mapAiException(
          error,
          apiKey: apiKey,
          cancelToken: cancelToken,
          protocol: protocol,
        ),
        stackTrace,
      );
    },
    onDone: () {
      if (!completer.isCompleted) completer.complete(aggregate);
    },
    cancelOnError: true,
  );

  if (cancelToken != null) {
    if (cancelToken.isCancelled) {
      onCancel();
    } else {
      cancelToken.addListener(onCancel);
    }
  }

  return completer.future.whenComplete(() {
    cancelToken?.removeListener(onCancel);
  });
}

/// 构造 dartantic [Tool] 列表。
List<Tool<Map<String, dynamic>>> buildDartanticTools(
  List<AgentToolSpec> specs,
) => specs
    .map(
      (spec) => Tool<Map<String, dynamic>>(
        name: spec.name,
        description: spec.description,
        inputSchema: Schema.fromMap(spec.inputSchema),
        // 工具由外层控制器执行，此处仅用于向模型声明 schema。
        onCall: (_) => const <String, Object?>{},
      ),
    )
    .toList(growable: false);

Map<String, Object?> _asStringObjectMap(Map<dynamic, dynamic> raw) =>
    <String, Object?>{for (final entry in raw.entries) '${entry.key}': entry.value};

/// 以非 strict 模式规范化工具 JSON Schema：
/// - 保留原有的 `required`、`additionalProperties` 与条件规则，不把可选字段塞进 `required`；
/// - 保证 `type: "object"` 始终包含 `properties`（空对象补 `{}`，满足 OpenAI 协议要求）；
/// - 递归移除 `format` 键并规范化可空 `type` 数组。
Map<String, Object?> prepareNonStrictOpenAiToolSchema(
  Map<String, Object?> schema,
) {
  final result = <String, Object?>{};
  for (final entry in schema.entries) {
    final key = entry.key;
    final value = entry.value;
    if (key == 'format') continue;
    if (key == 'type' && value is List) {
      final nonNullTypes = value.where((t) => t != 'null').toList();
      result[key] = nonNullTypes.length == 1 ? nonNullTypes.first : value;
      continue;
    }
    if (key == 'properties' && value is Map) {
      result[key] = <String, Object?>{
        for (final prop in value.entries)
          '${prop.key}': prop.value is Map
              ? prepareNonStrictOpenAiToolSchema(
                  _asStringObjectMap(prop.value as Map),
                )
              : prop.value,
      };
      continue;
    }
    if (key == 'items' && value is Map) {
      result[key] = prepareNonStrictOpenAiToolSchema(_asStringObjectMap(value));
      continue;
    }
    if ((key == 'anyOf' || key == 'oneOf' || key == 'allOf') && value is List) {
      result[key] = <Object?>[
        for (final branch in value)
          branch is Map
              ? prepareNonStrictOpenAiToolSchema(_asStringObjectMap(branch))
              : branch,
      ];
      continue;
    }
    if ((key == 'if' || key == 'then' || key == 'else') && value is Map) {
      result[key] = prepareNonStrictOpenAiToolSchema(_asStringObjectMap(value));
      continue;
    }
    if ((key == 'definitions' || key == r'$defs') && value is Map) {
      result[key] = <String, Object?>{
        for (final def in value.entries)
          '${def.key}': def.value is Map
              ? prepareNonStrictOpenAiToolSchema(
                  _asStringObjectMap(def.value as Map),
                )
              : def.value,
      };
      continue;
    }
    result[key] = value;
  }

  if (result['type'] == 'object' && result['properties'] is! Map) {
    result['properties'] = <String, Object?>{};
  }
  return result;
}

/// 修正 dartantic_ai 3.4.2 的 `OpenAIUtils.prepareSchemaForOpenAI` 默认 `strict: true`
/// 把所有可选字段强行写入 `required` 的问题，还原各工具原始非 strict Schema。
void restoreOpenAiToolSchemas(
  Map<String, dynamic> body,
  List<AgentToolSpec> specs, {
  required bool isResponses,
}) {
  final rawTools = body['tools'];
  if (rawTools is! List || specs.isEmpty) return;
  final specByName = <String, AgentToolSpec>{
    for (final spec in specs) spec.name: spec,
  };
  for (final item in rawTools) {
    if (item is! Map || item['type'] != 'function') continue;
    if (isResponses) {
      final name = item['name'];
      final spec = name is String ? specByName[name] : null;
      if (spec == null) continue;
      item['parameters'] = prepareNonStrictOpenAiToolSchema(spec.inputSchema);
      // OpenAI Responses API 省略 strict 时服务端默认按 true 校验，非 strict Schema 必须显式设为 false。
      item['strict'] = false;
    } else {
      final fn = item['function'];
      if (fn is! Map) continue;
      final name = fn['name'];
      final spec = name is String ? specByName[name] : null;
      if (spec == null) continue;
      fn['parameters'] = prepareNonStrictOpenAiToolSchema(spec.inputSchema);
    }
  }
}

/// 把统一消息转换为 dartantic 消息；[message] 应已经过 [MessageTransformer]。
ChatMessage toDartanticMessage(
  AgentChatMessage message, {
  bool includeThinkingParts = true,
}) {
  switch (message.role) {
    case AgentMessageRole.system:
      return ChatMessage.system(message.text);
    case AgentMessageRole.user:
      return ChatMessage.user(
        message.text,
        parts: <StandardPart>[
          for (final image in message.images)
            DataPart(
              image.bytes,
              mimeType: image.mimeType,
              name: image.label,
            ),
        ],
      );
    case AgentMessageRole.assistant:
      final metadata = <String, Object?>{...message.providerMetadata};
      if (!metadata.containsKey(anthropicThinkingSignatureKey)) {
        for (final thinking in message.thinkingBlocks) {
          final sig = thinking.signature?.trim();
          if (sig != null && sig.isNotEmpty) {
            metadata[anthropicThinkingSignatureKey] = sig;
            break;
          }
        }
      }
      return ChatMessage.model(
        message.text,
        parts: <StandardPart>[
          if (includeThinkingParts)
            for (final thinking in message.thinkingBlocks)
              if (thinking.text.isNotEmpty) ThinkingPart(thinking.text),
          for (final call in message.toolCalls)
            ToolPart.call(
              callId: call.id,
              toolName: call.name,
              arguments: call.arguments,
            ),
        ],
        metadata: metadata,
      );
    case AgentMessageRole.tool:
      // dartantic 使用带 ToolPart.result 的 user 消息表达 OpenAI role=tool。
      return ChatMessage(
        role: ChatMessageRole.user,
        parts: <StandardPart>[
          ToolPart.result(
            callId: message.toolCallId ?? '',
            toolName: message.toolName ?? '',
            result: message.text,
          ),
        ],
      );
  }
}

/// Anthropic 请求必须使用严格工具调用 ID；OpenAI 限制最大 40 字符。
class MessageTransformer {
  MessageTransformer._();

  static const int _openAiMaxToolIdLength = 40;

  static List<AgentChatMessage> transform({
    required List<AgentChatMessage> messages,
    required ChatApiProtocol targetProtocol,
    String? targetModelId,
    bool supportsVision = true,
  }) {
    final merged = _mergeSystemMessages(messages);
    final visionAdjusted = supportsVision
        ? merged
        : merged.map(_stripImages).toList(growable: false);
    final protocolAdjusted = _normalizeToolCallIds(
      visionAdjusted,
      targetProtocol,
    );
    final completed = _completeOrphanToolCalls(protocolAdjusted);
    return completed.map((message) {
      final sameModel =
          message.originModelId != null &&
          targetModelId != null &&
          message.originModelId == targetModelId;
      final preserve =
          message.originProtocol == targetProtocol.name && sameModel;
      if (preserve) {
        if (message.thinkingBlocks.isEmpty &&
            message.providerMetadata.isEmpty) {
          return message;
        }
        return _copyMessage(message);
      }
      final strippedMetadata = <String, Object?>{
        ...message.providerMetadata,
      }..remove(anthropicThinkingSignatureKey)..remove(googleThinkingSignaturesKey);
      return _copyMessage(
        message,
        // 跨协议或跨模型切换时完全剥离思考块与签名，防止目标接口因缺签名报错。
        thinkingBlocks: const <AgentThinkingBlock>[],
        providerMetadata: strippedMetadata,
      );
    }).toList(growable: false);
  }

  static List<AgentChatMessage> _mergeSystemMessages(
    List<AgentChatMessage> messages,
  ) {
    final systemTexts = <String>[];
    final rest = <AgentChatMessage>[];
    for (final message in messages) {
      if (message.role == AgentMessageRole.system) {
        if (message.text.trim().isNotEmpty) systemTexts.add(message.text.trim());
      } else {
        rest.add(message);
      }
    }
    if (systemTexts.isEmpty) return messages;
    return <AgentChatMessage>[
      AgentChatMessage.system(systemTexts.join('\n\n')),
      ...rest,
    ];
  }

  static List<AgentChatMessage> _normalizeToolCallIds(
    List<AgentChatMessage> messages,
    ChatApiProtocol protocol,
  ) {
    final idMap = <String, String>{};
    final used = <String>{};
    var counter = 0;

    String normalize(String rawId) {
      final existing = idMap[rawId];
      if (existing != null) return existing;
      var candidate = rawId.trim();
      final int maxLen;
      switch (protocol) {
        case ChatApiProtocol.anthropicMessages:
          maxLen = 64;
          candidate = candidate.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
          if (candidate.isEmpty) candidate = 'call_${counter++}';
          if (candidate.length > maxLen) {
            candidate = candidate.substring(0, maxLen);
          }
        case ChatApiProtocol.openaiCompletions:
        case ChatApiProtocol.openaiResponses:
          maxLen = _openAiMaxToolIdLength;
          candidate = candidate.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
          if (candidate.isEmpty) candidate = 'call_${counter++}';
          if (candidate.length > maxLen) {
            candidate = candidate.substring(0, maxLen);
          }
        case ChatApiProtocol.googleGenerativeAi:
          maxLen = 64;
          candidate = candidate.replaceAll(RegExp(r'[^a-zA-Z0-9_.-]'), '_');
          if (candidate.isEmpty) candidate = 'call_${counter++}';
          if (candidate.length > maxLen) {
            candidate = candidate.substring(0, maxLen);
          }
      }
      var unique = candidate;
      var suffix = 1;
      while (!used.add(unique)) {
        final tail = '_$suffix';
        final base = candidate.length + tail.length > maxLen
            ? candidate.substring(0, maxLen - tail.length)
            : candidate;
        unique = '$base$tail';
        suffix++;
      }
      idMap[rawId] = unique;
      return unique;
    }

    final result = <AgentChatMessage>[];
    for (final message in messages) {
      if (message.role == AgentMessageRole.assistant &&
          message.toolCalls.isNotEmpty) {
        final remappedCalls = message.toolCalls
            .map(
              (call) => AgentToolCall(
                id: normalize(call.id),
                name: call.name,
                arguments: call.arguments,
              ),
            )
            .toList(growable: false);
        final metadata = _remapGoogleSignatures(message.providerMetadata, idMap);
        result.add(
          _copyMessage(
            message,
            toolCalls: remappedCalls,
            providerMetadata: metadata,
          ),
        );
      } else if (message.role == AgentMessageRole.tool) {
        final original = message.toolCallId ?? '';
        final remapped = idMap[original] ?? normalize(original);
        result.add(_copyMessage(message, toolCallId: remapped));
      } else {
        result.add(message);
      }
    }
    return result;
  }

  static Map<String, Object?> _remapGoogleSignatures(
    Map<String, Object?> metadata,
    Map<String, String> idMap,
  ) {
    if (metadata.isEmpty || !metadata.containsKey(googleThinkingSignaturesKey)) {
      return metadata;
    }
    final raw = metadata[googleThinkingSignaturesKey];
    if (raw is! Map) return metadata;
    final remapped = <String, Object?>{};
    raw.forEach((key, value) {
      final mappedKey = idMap[key.toString()] ?? key.toString();
      remapped[mappedKey] = value;
    });
    return <String, Object?>{
      ...metadata,
      googleThinkingSignaturesKey: remapped,
    };
  }

  static List<AgentChatMessage> _completeOrphanToolCalls(
    List<AgentChatMessage> messages,
  ) {
    final result = <AgentChatMessage>[];
    for (var index = 0; index < messages.length; index++) {
      final message = messages[index];
      result.add(message);
      if (message.role != AgentMessageRole.assistant ||
          message.toolCalls.isEmpty) {
        continue;
      }
      // 协议要求工具响应紧跟在对应 assistant(toolCalls) 之后的连续 tool 段内。
      final contiguousAnsweredIds = <String>{};
      var cursor = index + 1;
      while (cursor < messages.length &&
          messages[cursor].role == AgentMessageRole.tool) {
        final id = messages[cursor].toolCallId ?? '';
        if (id.isNotEmpty) contiguousAnsweredIds.add(id);
        cursor++;
      }
      for (final call in message.toolCalls) {
        if (contiguousAnsweredIds.contains(call.id)) continue;
        result.add(
          AgentChatMessage.tool(
            toolCallId: call.id,
            toolName: call.name,
            content: '{"error":"CANCELLED_BY_USER"}',
          ),
        );
      }
    }
    return result;
  }

  static AgentChatMessage _stripImages(AgentChatMessage message) {
    if (message.role != AgentMessageRole.user || message.images.isEmpty) {
      return message;
    }
    final placeholders = message.images
        .map((image) => '[图片已省略：${image.label ?? image.mimeType}]')
        .join('\n');
    final text = message.text.trim().isEmpty
        ? placeholders
        : '${message.text}\n$placeholders';
    return _copyMessage(
      message,
      text: text,
      images: const <AgentImageAttachment>[],
    );
  }

  static AgentChatMessage _copyMessage(
    AgentChatMessage message, {
    String? text,
    List<AgentImageAttachment>? images,
    List<AgentToolCall>? toolCalls,
    String? toolCallId,
    List<AgentThinkingBlock>? thinkingBlocks,
    Map<String, Object?>? providerMetadata,
  }) {
    switch (message.role) {
      case AgentMessageRole.system:
        return AgentChatMessage.system(
          text ?? message.text,
          displayKind: message.displayKind,
          turnId: message.turnId,
        );
      case AgentMessageRole.user:
        return AgentChatMessage.user(
          text ?? message.text,
          images: images ?? message.images,
          displayKind: message.displayKind,
          turnId: message.turnId,
        );
      case AgentMessageRole.assistant:
        return AgentChatMessage.assistant(
          text ?? message.text,
          toolCalls: toolCalls ?? message.toolCalls,
          displayKind: message.displayKind,
          turnId: message.turnId,
          originProtocol: message.originProtocol,
          originModelId: message.originModelId,
          thinkingBlocks: thinkingBlocks ?? message.thinkingBlocks,
          providerMetadata: providerMetadata ?? message.providerMetadata,
        );
      case AgentMessageRole.tool:
        return AgentChatMessage.tool(
          toolCallId: toolCallId ?? message.toolCallId ?? '',
          toolName: message.toolName ?? '',
          content: text ?? message.text,
          displayKind: message.displayKind,
          turnId: message.turnId,
        );
    }
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'ai_settings.dart';

import 'protocols/chat_protocol.dart';
import 'protocols/guarded_ai_http_client.dart';

export 'protocols/chat_protocol.dart';
export 'protocols/guarded_ai_http_client.dart';
/// 对话模型适配层：隔离 UI/控制器与具体模型 SDK，并集中处理地址与鉴权安全边界。


class ChatTokenUsage {
  const ChatTokenUsage({
    this.promptTokens,
    this.completionTokens,
    this.totalTokens,
  });

  final int? promptTokens;
  final int? completionTokens;
  final int? totalTokens;

  /// 服务未返回任何用量字段时为 false，不能把缺失误判为 0。
  bool get isKnown =>
      promptTokens != null || completionTokens != null || totalTokens != null;
}

class AgentToolSpec {
  const AgentToolSpec({
    required this.name,
    required this.description,
    this.inputSchema = const <String, Object?>{'type': 'object'},
  });

  final String name;
  final String description;
  final Map<String, Object?> inputSchema;
}

class AgentToolCall {
  AgentToolCall({
    required this.id,
    required this.name,
    Map<String, Object?> arguments = const <String, Object?>{},
  }) : arguments = Map<String, Object?>.unmodifiable(arguments);

  final String id;
  final String name;
  final Map<String, Object?> arguments;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'arguments': arguments,
  };

  factory AgentToolCall.fromJson(Map<String, Object?> json) {
    final rawArgs = json['arguments'];
    return AgentToolCall(
      id: json['id'] is String ? json['id']! as String : '',
      name: json['name'] is String ? json['name']! as String : '',
      arguments: rawArgs is Map
          ? rawArgs.map(
              (key, value) => MapEntry<String, Object?>(key.toString(), value),
            )
          : const <String, Object?>{},
    );
  }
}

class AgentImageAttachment {
  AgentImageAttachment({
    required this.bytes,
    required this.mimeType,
    this.label,
    this.frameId,
  });

  final Uint8List bytes;
  final String mimeType;
  final String? label;
  final String? frameId;

  Map<String, Object?> toJson() => <String, Object?>{
    'bytesBase64': base64Encode(bytes),
    'mimeType': mimeType,
    if (label != null) 'label': label,
    if (frameId != null) 'frameId': frameId,
  };

  factory AgentImageAttachment.fromJson(Map<String, Object?> json) {
    final raw = json['bytesBase64'];
    final bytes = raw is String
        ? base64Decode(raw)
        : raw is List
        ? Uint8List.fromList(
            raw.whereType<num>().map((value) => value.toInt()).toList(),
          )
        : Uint8List(0);
    return AgentImageAttachment(
      bytes: bytes,
      mimeType: json['mimeType'] is String
          ? json['mimeType']! as String
          : 'application/octet-stream',
      label: json['label'] is String ? json['label']! as String : null,
      frameId: json['frameId'] is String ? json['frameId']! as String : null,
    );
  }
}

enum AgentMessageRole { system, user, assistant, tool }

/// 用于 UI 决定消息呈现方式，避免将内部协议消息或自动试播回传渲染为用户气泡。
enum AgentMessageDisplayKind {
  userPrompt,
  assistantText,
  previewFeedback,
  toolInternal,
  systemNotice,
}

/// 模型返回的思考块；[signature] 仅在原协议/原模型回放时带回，跨协议时会被剥离。
class AgentThinkingBlock {
  const AgentThinkingBlock({
    required this.text,
    this.signature,
    this.redactedData,
  });

  final String text;
  final String? signature;
  final String? redactedData;

  Map<String, Object?> toJson() => <String, Object?>{
    'text': text,
    if (signature != null) 'signature': signature,
    if (redactedData != null) 'redactedData': redactedData,
  };

  factory AgentThinkingBlock.fromJson(Map<String, Object?> json) =>
      AgentThinkingBlock(
        text: json['text'] is String ? json['text']! as String : '',
        signature: json['signature'] is String
            ? json['signature']! as String
            : null,
        redactedData: json['redactedData'] is String
            ? json['redactedData']! as String
            : null,
      );

  @override
  bool operator ==(Object other) =>
      other is AgentThinkingBlock &&
      other.text == text &&
      other.signature == signature &&
      other.redactedData == redactedData;

  @override
  int get hashCode => Object.hash(text, signature, redactedData);
}

class AgentChatMessage {
  AgentChatMessage._({
    required this.role,
    this.text = '',
    List<AgentImageAttachment> images = const <AgentImageAttachment>[],
    List<AgentToolCall> toolCalls = const <AgentToolCall>[],
    this.toolCallId,
    this.toolName,
    this.displayKind,
    this.turnId,
    this.originProtocol,
    this.originModelId,
    List<AgentThinkingBlock> thinkingBlocks = const <AgentThinkingBlock>[],
    Map<String, Object?> providerMetadata = const <String, Object?>{},
  }) : images = List<AgentImageAttachment>.unmodifiable(images),
       toolCalls = List<AgentToolCall>.unmodifiable(toolCalls),

       thinkingBlocks = List<AgentThinkingBlock>.unmodifiable(thinkingBlocks),
       providerMetadata = Map<String, Object?>.unmodifiable(providerMetadata);

  final AgentMessageRole role;
  final String text;
  final List<AgentImageAttachment> images;
  final List<AgentToolCall> toolCalls;
  final String? toolCallId;
  final String? toolName;
  final AgentMessageDisplayKind? displayKind;
  final String? turnId;

  /// 产生该 assistant 消息时的协议与模型；用于判断思考签名能否安全回放。
  final String? originProtocol;
  final String? originModelId;
  final List<AgentThinkingBlock> thinkingBlocks;
  final Map<String, Object?> providerMetadata;

  /// 工具结果的便捷别名，与 [text] 指向同一内容。
  String get content => text;
  factory AgentChatMessage.system(
    String text, {
    AgentMessageDisplayKind? displayKind,
    String? turnId,
  }) => AgentChatMessage._(
    role: AgentMessageRole.system,
    text: text,
    displayKind: displayKind,
    turnId: turnId,
  );

  factory AgentChatMessage.user(
    String text, {
    List<AgentImageAttachment> images = const <AgentImageAttachment>[],
    AgentMessageDisplayKind? displayKind,
    String? turnId,
  }) => AgentChatMessage._(
    role: AgentMessageRole.user,
    text: text,
    images: images,
    displayKind: displayKind,
    turnId: turnId,
  );

  factory AgentChatMessage.assistant(
    String text, {
    List<AgentToolCall> toolCalls = const <AgentToolCall>[],
    AgentMessageDisplayKind? displayKind,
    String? turnId,
    String? originProtocol,
    String? originModelId,
    List<AgentThinkingBlock> thinkingBlocks = const <AgentThinkingBlock>[],
    Map<String, Object?> providerMetadata = const <String, Object?>{},
  }) => AgentChatMessage._(
    role: AgentMessageRole.assistant,
    text: text,
    toolCalls: toolCalls,
    displayKind: displayKind,
    turnId: turnId,
    originProtocol: originProtocol,
    originModelId: originModelId,
    thinkingBlocks: thinkingBlocks,
    providerMetadata: providerMetadata,
  );

  /// 复制消息并允许仅替换内容字段；协议元数据默认原样保留。
  AgentChatMessage copyWith({
    String? text,
    List<AgentImageAttachment>? images,
    List<AgentToolCall>? toolCalls,
    String? toolCallId,
    String? toolName,
    AgentMessageDisplayKind? displayKind,
    String? turnId,
    String? originProtocol,
    String? originModelId,
    List<AgentThinkingBlock>? thinkingBlocks,
    Map<String, Object?>? providerMetadata,
  }) => AgentChatMessage._(
    role: role,
    text: text ?? this.text,
    images: images ?? this.images,
    toolCalls: toolCalls ?? this.toolCalls,
    toolCallId: toolCallId ?? this.toolCallId,
    toolName: toolName ?? this.toolName,
    displayKind: displayKind ?? this.displayKind,
    turnId: turnId ?? this.turnId,
    originProtocol: originProtocol ?? this.originProtocol,
    originModelId: originModelId ?? this.originModelId,
    thinkingBlocks: thinkingBlocks ?? this.thinkingBlocks,
    providerMetadata: providerMetadata ?? this.providerMetadata,
  );

  factory AgentChatMessage.tool({
    required String toolCallId,
    required String toolName,
    required String content,
    AgentMessageDisplayKind? displayKind,
    String? turnId,
  }) => AgentChatMessage._(
    role: AgentMessageRole.tool,
    text: content,
    toolCallId: toolCallId,
    toolName: toolName,
    displayKind: displayKind,
    turnId: turnId,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'role': role.name,
    'text': text,
    if (role == AgentMessageRole.tool) 'content': text,
    if (images.isNotEmpty)
      'images': images.map((image) => image.toJson()).toList(growable: false),
    if (toolCalls.isNotEmpty)
      'toolCalls': toolCalls
          .map((call) => call.toJson())
          .toList(growable: false),
    if (toolCallId != null) 'toolCallId': toolCallId,
    if (toolName != null) 'toolName': toolName,
    if (displayKind != null) 'displayKind': displayKind!.name,
    if (turnId != null) 'turnId': turnId,
    if (originProtocol != null) 'originProtocol': originProtocol,
    if (originModelId != null) 'originModelId': originModelId,
    if (thinkingBlocks.isNotEmpty)
      'thinkingBlocks': thinkingBlocks
          .map((block) => block.toJson())
          .toList(growable: false),
    if (providerMetadata.isNotEmpty) 'providerMetadata': providerMetadata,
  };

  factory AgentChatMessage.fromJson(Map<String, Object?> json) {
    final roleName = json['role'] is String ? json['role']! as String : '';
    final role = AgentMessageRole.values.firstWhere(
      (value) => value.name == roleName,
      orElse: () => AgentMessageRole.user,
    );
    final rawText = json['text'] ?? json['content'];
    final text = rawText is String ? rawText : '';
    final rawImages = json['images'];
    final images = rawImages is List
        ? rawImages
              .whereType<Map>()
              .map(
                (item) => AgentImageAttachment.fromJson(
                  item.map(
                    (key, value) =>
                        MapEntry<String, Object?>(key.toString(), value),
                  ),
                ),
              )
              .toList(growable: false)
        : const <AgentImageAttachment>[];
    final rawCalls = json['toolCalls'];
    final toolCalls = rawCalls is List
        ? rawCalls
              .whereType<Map>()
              .map(
                (item) => AgentToolCall.fromJson(
                  item.map(
                    (key, value) =>
                        MapEntry<String, Object?>(key.toString(), value),
                  ),
                ),
              )
              .toList(growable: false)
        : const <AgentToolCall>[];
    final rawThinking = json['thinkingBlocks'];
    final thinkingBlocks = rawThinking is List
        ? rawThinking
              .whereType<Map>()
              .map(
                (item) => AgentThinkingBlock.fromJson(
                  item.map(
                    (key, value) =>
                        MapEntry<String, Object?>(key.toString(), value),
                  ),
                ),
              )
              .toList(growable: false)
        : const <AgentThinkingBlock>[];
    final rawMetadata = json['providerMetadata'];
    final providerMetadata = rawMetadata is Map
        ? rawMetadata.map(
            (key, value) => MapEntry<String, Object?>(key.toString(), value),
          )
        : const <String, Object?>{};
    return AgentChatMessage._(
      role: role,
      text: text,
      images: images,
      toolCalls: toolCalls,
      toolCallId: json['toolCallId'] is String
          ? json['toolCallId']! as String
          : null,
      toolName: json['toolName'] is String
          ? json['toolName']! as String
          : null,
      displayKind: _parseDisplayKind(json['displayKind']),
      turnId: json['turnId'] is String ? json['turnId']! as String : null,
      originProtocol: json['originProtocol'] is String
          ? json['originProtocol']! as String
          : null,
      originModelId: json['originModelId'] is String
          ? json['originModelId']! as String
          : null,
      thinkingBlocks: thinkingBlocks,
      providerMetadata: providerMetadata,
    );
  }

  static AgentMessageDisplayKind? _parseDisplayKind(Object? raw) {
    if (raw is! String) return null;
    for (final value in AgentMessageDisplayKind.values) {
      if (value.name == raw) return value;
    }
    return null;
  }
}

class ChatTurnRequest {
  const ChatTurnRequest({
    required this.config,
    required this.apiKey,
    this.modelIdOverride,
    this.messages = const <AgentChatMessage>[],
    this.tools = const <AgentToolSpec>[],
    this.temperature,
    this.maxTokens,
    this.cancelToken,
    this.provider,
    this.onPartialText,
  });

  final AiChatConfig config;
  final String apiKey;
  final String? modelIdOverride;
  final List<AgentChatMessage> messages;
  final List<AgentToolSpec> tools;
  final double? temperature;
  final int? maxTokens;
  final AiCancelToken? cancelToken;

  /// 显式指定供应商档案；缺省时由适配器取 [config.activeProvider]。
  final AiChatProviderProfile? provider;


  /// 流式响应期间每当累计正文变化时回调最新完整正文（不含未落定的工具参数）。
  final void Function(String cumulativeText)? onPartialText;
}

class ChatTurnResult {
  const ChatTurnResult({
    required this.text,
    this.toolCalls = const <AgentToolCall>[],
    this.usage = const ChatTokenUsage(),
    this.requestCount = 0,
    required this.modelId,
    this.finishReason,
    this.originProtocol,
    this.originModelId,
    this.thinkingBlocks = const <AgentThinkingBlock>[],
    this.providerMetadata = const <String, Object?>{},
  });

  final String text;
  final List<AgentToolCall> toolCalls;
  final ChatTokenUsage usage;
  final int requestCount;
  final String modelId;
  final String? finishReason;
  final ChatApiProtocol? originProtocol;
  final String? originModelId;
  final List<AgentThinkingBlock> thinkingBlocks;
  final Map<String, Object?> providerMetadata;
}

/// 从 `/models` 接口解析出的单个模型元数据。
class DiscoveredModelInfo {
  const DiscoveredModelInfo({
    required this.id,
    this.displayName,
    this.supportsVision,
    this.supportsThinking,
    this.contextWindowTokens,
  });

  final String id;
  final String? displayName;

  /// 仅当服务响应显式声明视觉能力时有值；未声明时为 null。
  final bool? supportsVision;

  /// 仅当服务响应显式声明思考/推理能力时有值；未声明时为 null。
  final bool? supportsThinking;

  /// 服务声明的上下文窗口 Token 数（例如 Gemini 的 `inputTokenLimit`）。
  final int? contextWindowTokens;
}

class ModelDiscoveryResult {
  const ModelDiscoveryResult({
    this.candidates = const <String>[],
    this.modelInfos = const <DiscoveredModelInfo>[],
    this.selectedModel,
    this.needsSelection = false,
    this.listUnavailable = false,
    this.diagnosticMessage,
    this.requestCount = 0,
  });

  final List<String> candidates;
  final List<DiscoveredModelInfo> modelInfos;
  final String? selectedModel;
  final bool needsSelection;
  final bool listUnavailable;
  final String? diagnosticMessage;
  final int requestCount;
}

class CapabilityProbeResult {
  const CapabilityProbeResult({
    required this.baseUrl,
    required this.resolvedModel,
    required this.authOk,
    required this.toolsOk,
    required this.visionOk,
    this.errorCategory,
    this.errorSummary,
    this.requestCount = 0,
    this.latencyMs,
    required this.testedAt,
  });

  final String baseUrl;
  final String resolvedModel;
  final bool authOk;
  final bool toolsOk;
  final bool visionOk;
  final ChatModelErrorCategory? errorCategory;
  final String? errorSummary;
  final int requestCount;
  final int? latencyMs;
  final DateTime testedAt;

  ModelCapabilityCache toCapabilityCache({ChatApiProtocol? protocol}) =>
      ModelCapabilityCache(
        baseUrl: baseUrl,
        modelId: resolvedModel,
        authOk: authOk,
        toolsOk: toolsOk,
        visionOk: visionOk,
        testedAt: testedAt,
        errorSummary: errorSummary,
        protocol: protocol,
      );
}

abstract interface class ChatModelAdapter {
  Future<ModelDiscoveryResult> discoverModels({
    required AiChatConfig config,
    required String apiKey,
    AiCancelToken? cancelToken,
  });

  Future<CapabilityProbeResult> probeCapabilities({
    required AiChatConfig config,
    required String apiKey,
    String? modelId,
    AiCancelToken? cancelToken,
  });

  Future<ChatTurnResult> sendTurn(ChatTurnRequest request);
}



const List<String> _preferredModelPatterns = <String>[
  'gpt-4.1',
  'gpt-4o',
  'gpt-4',
  'claude-',
  'gemini-',
  'deepseek-',
  'qwen',
  'glm-',
  'mistral',
  'llama',
];

ModelDiscoveryResult _unavailableModelDiscovery(
  String currentModelId,
  int requestCount,
  String diagnostic,
) {
  final userModel = currentModelId.trim();
  return ModelDiscoveryResult(
    candidates: const <String>[],
    selectedModel: userModel.isEmpty ? null : userModel,
    needsSelection: userModel.isEmpty,
    listUnavailable: true,
    diagnosticMessage: diagnostic,
    requestCount: requestCount,
  );
}

/// 仅解析响应中明确声明的视觉能力字段，避免仅凭模型名称猜测。
bool? _parseSupportsVision(Map<dynamic, dynamic> item) {
  for (final key in const ['supports_vision', 'supportsVision', 'vision']) {
    if (item[key] is bool) return item[key] as bool;
  }
  final capabilities = item['capabilities'];
  if (capabilities is Map) {
    for (final key in const ['vision', 'image_input', 'image', 'multimodal']) {
      if (capabilities[key] is bool) return capabilities[key] as bool;
    }
  }
  final architecture = item['architecture'];
  final modalities = architecture is Map
      ? (architecture['input_modalities'] ?? item['input_modalities'])
      : item['input_modalities'];
  if (modalities is List) {
    final normalized = modalities
        .whereType<String>()
        .map((value) => value.trim().toLowerCase())
        .toSet();
    if (normalized.isNotEmpty) return normalized.contains('image');
  }
  if (architecture is Map && architecture['modality'] is String) {
    final modality = (architecture['modality'] as String).toLowerCase();
    final inputPart = modality.split('->').first;
    if (inputPart.isNotEmpty) return inputPart.contains('image');
  }
  return null;
}

/// 仅解析响应中明确声明的思考/推理能力字段。
bool? _parseSupportsThinking(Map<dynamic, dynamic> item) {
  for (final key in const [
    'supports_thinking',
    'supportsThinking',
    'supports_reasoning',
    'supportsReasoning',
    'reasoning',
  ]) {
    if (item[key] is bool) return item[key] as bool;
  }
  final capabilities = item['capabilities'];
  if (capabilities is Map) {
    for (final key in const ['thinking', 'reasoning']) {
      if (capabilities[key] is bool) return capabilities[key] as bool;
    }
  }
  final supportedParams =
      item['supported_parameters'] ?? item['supportedParameters'];
  if (supportedParams is List) {
    final normalized = supportedParams
        .whereType<String>()
        .map((value) => value.trim().toLowerCase())
        .toSet();
    if (normalized.isNotEmpty) {
      return normalized.contains('reasoning') ||
          normalized.contains('reasoning_effort') ||
          normalized.contains('thinking') ||
          normalized.contains('enable_thinking');
    }
  }
  return null;
}

_ParsedModelList? _parseModelListPayload(Object? decoded) {
  String? gatewayDefault;
  Object? rawList;
  if (decoded is Map) {
    final rawDefault = decoded['default_model'] ?? decoded['defaultModel'];
    if (rawDefault is String && rawDefault.trim().isNotEmpty) {
      gatewayDefault = rawDefault.trim();
    }
    if (decoded.containsKey('data')) {
      rawList = decoded['data'];
      if (rawList is! List) return null;
    } else if (decoded['models'] is List) {
      rawList = decoded['models'];
    } else if (gatewayDefault != null) {
      // 仅声明了默认模型而未提供候选列表。
      return _ParsedModelList(
        candidates: <String>[gatewayDefault],
        infos: <DiscoveredModelInfo>[DiscoveredModelInfo(id: gatewayDefault)],
        gatewayDefault: gatewayDefault,
      );
    } else {
      return null;
    }
  } else if (decoded is List) {
    rawList = decoded;
  } else {
    return null;
  }

  final candidates = <String>[];
  final infos = <DiscoveredModelInfo>[];
  final seen = <String>{};
  for (final item in rawList as List) {
    String? id;
    String? displayName;
    bool? supportsVision;
    bool? supportsThinking;
    if (item is String) {
      id = item.trim();
    } else if (item is Map) {
      final rawId = item['id'] ?? item['model'];
      if (rawId is String) id = rawId.trim();
      final rawName = item['display_name'] ?? item['name'];
      if (rawName is String) {
        final trimmed = rawName.trim();
        if (trimmed.isNotEmpty && trimmed != id) displayName = trimmed;
      }
      supportsVision = _parseSupportsVision(item);
      supportsThinking = _parseSupportsThinking(item);
    }
    if (id != null && id.isNotEmpty && seen.add(id)) {
      candidates.add(id);
      infos.add(
        DiscoveredModelInfo(
          id: id,
          displayName: displayName,
          supportsVision: supportsVision,
          supportsThinking: supportsThinking,
        ),
      );
    }
  }
  return _ParsedModelList(
    candidates: candidates,
    infos: infos,
    gatewayDefault: gatewayDefault,
  );
}

String? _selectPreferredChatModel(List<String> candidates) {
  for (final pattern in _preferredModelPatterns) {
    final matches = candidates
        .where((candidate) => candidate.toLowerCase().contains(pattern))
        .toList();
    if (matches.isEmpty) continue;
    matches.sort((a, b) {
      final byLength = a.length.compareTo(b.length);
      return byLength != 0 ? byLength : a.compareTo(b);
    });
    return matches.first;
  }
  // 无法判断优先级时交由用户选择，避免擅自试用未知高价模型。
  return null;
}

/// 通过 OpenAI 兼容的 `GET <modelsUrl>` 拉取可用模型列表。
///
/// 复用 [GuardedAiHttpClient] 强制同源校验并阻断重定向，错误消息会脱敏以防泄露 [apiKey]。
Future<ModelDiscoveryResult> fetchOpenAiCompatibleModels({
  required EndpointValidationResult validation,
  required String currentModelId,
  required String apiKey,
  http.Client? innerClient,
  AiCancelToken? cancelToken,
  Duration? timeout,
  bool selectPreferredChatModel = true,
  ChatApiCompat? compat,
  ChatAuthHeaderMode authHeaderMode = ChatAuthHeaderMode.protocolDefault,
}) async {
  if (!validation.isValid) {
    throw ChatModelException(
      category: ChatModelErrorCategory.invalidUrl,
      message: sanitizeAiText(validation.error ?? '服务地址无效', apiKey),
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
    inner: innerClient ?? http.Client(),
    cancelToken: cancelToken,
    compat: compat ?? const ChatApiCompat(),
  );
  try {
    final discoveryRequest = http.Request('GET', Uri.parse(modelsUrl));
    discoveryRequest.headers['Accept'] = 'application/json';
    discoveryRequest.headers['Authorization'] = 'Bearer $apiKey';
    applyAuthHeaderMode(discoveryRequest, apiKey, authHeaderMode);
    final requestFuture = guard.send(discoveryRequest);
    final streamed = timeout == null
        ? await requestFuture
        : await requestFuture.timeout(timeout);
    final response = await http.Response.fromStream(streamed);
    final requestCount = guard.requestCount;
    final status = response.statusCode;

    if (status == 401 || status == 403) {
      throw ChatModelException(
        category: ChatModelErrorCategory.authFailed,
        message: status == 401
            ? '鉴权失败，请检查 API Key 是否有效'
            : '当前 API Key 无权访问该服务',
        statusCode: status,
        rawCode: 'http_$status',
      );
    }
    if (status == 429) {
      throw const ChatModelException(
        category: ChatModelErrorCategory.rateLimited,
        message: '请求过于频繁，服务已限流，请稍后重试',
        statusCode: 429,
        retryable: true,
        rawCode: 'http_429',
      );
    }
    if (status == 404 || status == 405 || status == 501) {
      return _unavailableModelDiscovery(
        currentModelId,
        requestCount,
        '服务未提供模型列表接口（HTTP $status），请手动填写模型 ID',
      );
    }
    if (status < 200 || status >= 300) {
      throw ChatModelException(
        category: ChatModelErrorCategory.unknown,
        message: '获取模型列表失败（HTTP $status）',
        statusCode: status,
        retryable: status >= 500,
        rawCode: 'http_$status',
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      return _unavailableModelDiscovery(
        currentModelId,
        requestCount,
        '模型列表响应不是有效的 JSON，请手动填写模型 ID',
      );
    }
    final parsed = _parseModelListPayload(decoded);
    if (parsed == null) {
      return _unavailableModelDiscovery(
        currentModelId,
        requestCount,
        '模型列表响应格式无法识别，请手动填写模型 ID',
      );
    }

    final candidates = parsed.candidates;
    final userModel = currentModelId.trim();
    final gatewayDefault = parsed.gatewayDefault;
    String? selected;
    if (userModel.isNotEmpty && candidates.contains(userModel)) {
      // 尊重用户已选模型。
      selected = userModel;
    } else if (gatewayDefault != null &&
        (candidates.isEmpty || candidates.contains(gatewayDefault))) {
      selected = gatewayDefault;
    } else if (candidates.length == 1) {
      selected = candidates.first;
    } else if (selectPreferredChatModel && candidates.isNotEmpty) {
      selected = _selectPreferredChatModel(candidates);
    }
    final needsSelection = selected == null;
    return ModelDiscoveryResult(
      candidates: List<String>.unmodifiable(candidates),
      modelInfos: List<DiscoveredModelInfo>.unmodifiable(parsed.infos),
      selectedModel: selected,
      needsSelection: needsSelection,
      listUnavailable: false,
      diagnosticMessage: candidates.isEmpty
          ? '服务返回的模型列表为空，请手动填写模型 ID'
          : needsSelection
          ? '检测到多个可用模型，请选择要使用的模型 ID'
          : null,
      requestCount: requestCount,
    );
  } on ChatModelException catch (error) {
    throw sanitizeAiException(error, apiKey);
  } catch (error) {
    throw mapAiException(error, apiKey: apiKey, cancelToken: cancelToken);
  } finally {
    guard.close();
  }
}

/// 多协议适配器：按供应商档案的 [ChatApiProtocol] 分发请求。
class MultiProtocolChatModelAdapter implements ChatModelAdapter {
  const MultiProtocolChatModelAdapter({
    this.innerClientFactory,
    this.registry,
  });

  /// 测试可注入自定义底层客户端；生产环境使用系统默认客户端。
  final http.Client Function()? innerClientFactory;
  final ChatProtocolRegistry? registry;

  ChatProtocolRegistry get _registry =>
      registry ?? ChatProtocolRegistry(innerClientFactory: innerClientFactory);

  @override
  Future<ModelDiscoveryResult> discoverModels({
    required AiChatConfig config,
    required String apiKey,
    AiCancelToken? cancelToken,
  }) {
    final provider = config.activeProvider;
    return _registry.discoverModels(
      config: config,
      provider: provider,
      apiKey: apiKey,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<CapabilityProbeResult> probeCapabilities({
    required AiChatConfig config,
    required String apiKey,
    String? modelId,
    AiCancelToken? cancelToken,
  }) async {
    final provider = config.activeProvider;
    final stopwatch = Stopwatch()..start();
    final result = await _registry.probeCapabilities(
      config: config,
      provider: provider,
      apiKey: apiKey,
      modelId: modelId,
      cancelToken: cancelToken,
    );
    stopwatch.stop();
    if (result.latencyMs != null) return result;
    return CapabilityProbeResult(
      baseUrl: result.baseUrl,
      resolvedModel: result.resolvedModel,
      authOk: result.authOk,
      toolsOk: result.toolsOk,
      visionOk: result.visionOk,
      errorCategory: result.errorCategory,
      errorSummary: result.errorSummary,
      requestCount: result.requestCount,
      latencyMs: stopwatch.elapsedMilliseconds,
      testedAt: result.testedAt,
    );
  }

  @override
  Future<ChatTurnResult> sendTurn(ChatTurnRequest request) {
    final provider = request.provider ?? request.config.activeProvider;
    return _registry.sendTurn(request, provider: provider);
  }
}

/// 兼容入口：保留旧构造参数与 `innerClientFactory` 测试注入能力。
class DartanticChatModelAdapter implements ChatModelAdapter {
  const DartanticChatModelAdapter({this.innerClientFactory});

  /// 测试可注入自定义底层客户端；生产环境使用系统默认客户端。
  final http.Client Function()? innerClientFactory;

  MultiProtocolChatModelAdapter get _delegate =>
      MultiProtocolChatModelAdapter(innerClientFactory: innerClientFactory);

  @override
  Future<ModelDiscoveryResult> discoverModels({
    required AiChatConfig config,
    required String apiKey,
    AiCancelToken? cancelToken,
  }) => _delegate.discoverModels(
    config: config,
    apiKey: apiKey,
    cancelToken: cancelToken,
  );

  @override
  Future<CapabilityProbeResult> probeCapabilities({
    required AiChatConfig config,
    required String apiKey,
    String? modelId,
    AiCancelToken? cancelToken,
  }) => _delegate.probeCapabilities(
    config: config,
    apiKey: apiKey,
    modelId: modelId,
    cancelToken: cancelToken,
  );

  @override
  Future<ChatTurnResult> sendTurn(ChatTurnRequest request) =>
      _delegate.sendTurn(request);
}

class _ParsedModelList {
  const _ParsedModelList({
    required this.candidates,
    required this.infos,
    required this.gatewayDefault,
  });

  final List<String> candidates;
  final List<DiscoveredModelInfo> infos;
  final String? gatewayDefault;
}


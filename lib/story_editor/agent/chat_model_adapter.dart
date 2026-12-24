import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartantic_ai/dartantic_ai.dart';
import 'package:http/http.dart' as http;

import 'ai_settings.dart';

/// 对话模型适配层：隔离 UI/控制器与具体模型 SDK，并集中处理地址与鉴权安全边界。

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
  }) : images = List<AgentImageAttachment>.unmodifiable(images),
       toolCalls = List<AgentToolCall>.unmodifiable(toolCalls);

  final AgentMessageRole role;
  final String text;
  final List<AgentImageAttachment> images;
  final List<AgentToolCall> toolCalls;
  final String? toolCallId;
  final String? toolName;
  final AgentMessageDisplayKind? displayKind;
  final String? turnId;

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
  }) => AgentChatMessage._(
    role: AgentMessageRole.assistant,
    text: text,
    toolCalls: toolCalls,
    displayKind: displayKind,
    turnId: turnId,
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
  });

  final String text;
  final List<AgentToolCall> toolCalls;
  final ChatTokenUsage usage;
  final int requestCount;
  final String modelId;
  final String? finishReason;
}

/// 从 `/models` 接口解析出的单个模型元数据。
class DiscoveredModelInfo {
  const DiscoveredModelInfo({
    required this.id,
    this.displayName,
    this.supportsVision,
    this.supportsThinking,
  });

  final String id;
  final String? displayName;

  /// 仅当服务响应显式声明视觉能力时有值；未声明时为 null。
  final bool? supportsVision;

  /// 仅当服务响应显式声明思考/推理能力时有值；未声明时为 null。
  final bool? supportsThinking;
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
  final DateTime testedAt;

  ModelCapabilityCache toCapabilityCache() => ModelCapabilityCache(
    baseUrl: baseUrl,
    modelId: resolvedModel,
    authOk: authOk,
    toolsOk: toolsOk,
    visionOk: visionOk,
    testedAt: testedAt,
    errorSummary: errorSummary,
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

/// 受控 HTTP 客户端：只向已校验的同源地址发送请求，并阻断重定向扩散。
class GuardedAiHttpClient extends http.BaseClient {
  GuardedAiHttpClient({
    required this.allowedBaseUri,
    http.Client? inner,
    this.cancelToken,
    this.thinkingProfile,
  }) : _inner = inner ?? http.Client() {
    _onCancel = _abort;
    cancelToken?.addListener(_onCancel);
  }

  final Uri allowedBaseUri;
  final AiCancelToken? cancelToken;
  final AiModelProfile? thinkingProfile;
  final http.Client _inner;
  late final void Function() _onCancel;

  int _requestCount = 0;
  bool _closed = false;
  bool _aborted = false;

  int get requestCount => _requestCount;

  static const Set<int> _redirectStatusCodes = <int>{
    301,
    302,
    303,
    307,
    308,
  };

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (_closed || _aborted || (cancelToken?.isCancelled ?? false)) {
      throw const ChatModelException(
        category: ChatModelErrorCategory.cancelled,
        message: '请求已取消',
      );
    }

    // 仅允许与已校验配置同源，禁止把 Bearer Key 发往第三方主机。
    final expectedOrigin = AiEndpointValidator.originOf(allowedBaseUri);
    final actualOrigin = AiEndpointValidator.originOf(request.url);
    if (actualOrigin != expectedOrigin) {
      throw const ChatModelException(
        category: ChatModelErrorCategory.invalidUrl,
        message: '已拒绝向非配置服务源的地址发送请求',
        rawCode: 'cross_origin_blocked',
      );
    }

    // 禁止底层自动跟随重定向，避免鉴权头被转发到重定向目标。
    var outgoing = request;
    final profile = thinkingProfile;
    if (profile != null && profile.shouldSendThinkingParam) {
      outgoing = _applyThinkingParams(request, profile);
    }
    outgoing.followRedirects = false;

    _requestCount += 1;
    http.StreamedResponse response;
    try {
      response = await _inner.send(outgoing);
    } on ChatModelException {
      rethrow;
    } catch (_) {
      if (_aborted || (cancelToken?.isCancelled ?? false)) {
        throw const ChatModelException(
          category: ChatModelErrorCategory.cancelled,
          message: '请求已取消',
        );
      }
      rethrow;
    }

    if (_redirectStatusCodes.contains(response.statusCode)) {
      try {
        await response.stream.drain<void>();
      } catch (_) {
        // 丢弃重定向响应体失败不影响拒绝决定。
      }
      throw ChatModelException(
        category: ChatModelErrorCategory.invalidUrl,
        message:
            '服务返回重定向响应（HTTP ${response.statusCode}），'
            '已拒绝跟随以避免向其他地址转发鉴权信息',
        statusCode: response.statusCode,
        rawCode: 'redirect_blocked',
      );
    }
    final contentType = response.headers['content-type']?.toLowerCase() ?? '';
    if (response.statusCode >= 200 &&
        response.statusCode < 300 &&
        contentType.contains('text/event-stream')) {
      return http.StreamedResponse(
        _normalizeOpenAiSseStream(response.stream),
        response.statusCode,
        request: response.request,
        headers: response.headers,
        isRedirect: response.isRedirect,
        persistentConnection: response.persistentConnection,
        reasonPhrase: response.reasonPhrase,
      );
    }
    return response;
  }

  /// 按模型级思考配置向 `/chat/completions` 请求体注入标准 `reasoning_effort` 字段。
  ///
  /// 当前统一只使用 OpenAI 兼容标准字段；后续接入 Anthropic 等其他接口格式时再扩展思考参数协议。
  static http.BaseRequest _applyThinkingParams(
    http.BaseRequest request,
    AiModelProfile profile,
  ) {
    if (request is! http.Request) return request;
    if (request.method.toUpperCase() != 'POST') return request;
    if (!request.url.path.endsWith('/chat/completions')) return request;
    final effort = profile.reasoningEffort.trim();
    if (!profile.supportsThinking || effort.isEmpty) return request;
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(request.bodyBytes));
    } on FormatException {
      return request;
    }
    if (decoded is! Map<String, dynamic>) return request;
    decoded['reasoning_effort'] = effort;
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

  /// 规范化 OpenAI 兼容网关的 SSE 流：
  /// 部分代理会在同一个 tool_call 的后续 arguments 增量分片里重复携带相同 id，
  /// 而 dartantic_ai 会把带 id 的分片当成新的 tool_call 导致半截 JSON 解析失败。
  /// 这里按 tool_call.index / id 去重续传分片上的重复 id，并清理空字符串 finish_reason。
  static Stream<List<int>> _normalizeOpenAiSseStream(
    Stream<List<int>> source,
  ) async* {
    final seenIdsByIndex = <int, String>{};
    final seenIds = <String>{};
    final seenNamesByIndex = <int, String>{};
    final lines = source
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter());
    await for (final line in lines) {
      if (!line.startsWith('data:')) {
        yield utf8.encode('$line\n');
        continue;
      }
      final payload = line.substring(5).trim();
      if (payload.isEmpty || payload == '[DONE]' || !payload.startsWith('{')) {
        yield utf8.encode('$line\n');
        continue;
      }
      try {
        final decoded = jsonDecode(payload);
        if (decoded is! Map<String, dynamic>) {
          yield utf8.encode('$line\n');
          continue;
        }
        var mutated = false;
        final choices = decoded['choices'];
        if (choices is List) {
          for (final choice in choices) {
            if (choice is! Map<String, dynamic>) continue;
            if (choice['finish_reason'] == '') {
              choice['finish_reason'] = null;
              mutated = true;
            }
            final delta = choice['delta'];
            if (delta is! Map<String, dynamic>) continue;
            final toolCalls = delta['tool_calls'];
            if (toolCalls is! List) continue;
            for (final rawCall in toolCalls) {
              if (rawCall is! Map<String, dynamic>) continue;
              final idx = rawCall['index'] is int ? rawCall['index'] as int : 0;
              final id = rawCall['id'];
              final fn = rawCall['function'];
              final fnName = fn is Map<String, dynamic> && fn['name'] is String
                  ? fn['name'] as String
                  : null;
              if (id is String && id.isNotEmpty) {
                if (seenIdsByIndex[idx] == id || seenIds.contains(id)) {
                  rawCall.remove('id');
                  rawCall.remove('type');
                  if (fn is Map<String, dynamic>) {
                    if (fnName == '' ||
                        (fnName != null && fnName == seenNamesByIndex[idx])) {
                      fn.remove('name');
                    }
                  }
                  mutated = true;
                } else {
                  seenIdsByIndex[idx] = id;
                  seenIds.add(id);
                  if (fnName != null && fnName.isNotEmpty) {
                    seenNamesByIndex[idx] = fnName;
                  }
                }
              } else if (fnName != null &&
                  fnName.isNotEmpty &&
                  !seenNamesByIndex.containsKey(idx)) {
                seenNamesByIndex[idx] = fnName;
              }
            }
          }
        }
        yield utf8.encode(
          mutated ? 'data: ${jsonEncode(decoded)}\n' : '$line\n',
        );
      } catch (_) {
        yield utf8.encode('$line\n');
      }
    }
  }

  void _abort() {
    _aborted = true;
    close();
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    cancelToken?.removeListener(_onCancel);
    try {
      _inner.close();
    } catch (_) {
      // 底层关闭异常不应向外抛出。
    }
  }
}

/// 合法的最小 4×4 纯红 PNG，仅用于识图能力探针，不含任何作品内容。
const String _probePngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEElEQVR4nGP4z8'
    'AARwzEcQCukw/x0F8jngAAAABJRU5ErkJggg==';

const AgentToolSpec _echoProbeToolSpec = AgentToolSpec(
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

const String _toolProbePrompt = '请调用 echo_probe 工具并传入 token="ping"，不要输出其他内容。';
const String _visionProbePrompt = '请用一句话描述这张图片的主要颜色。';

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

/// 脱敏：移除明文 API Key 与 Bearer 凭证，并压缩长度。
String _sanitizeAiText(String text, String apiKey) {
  var result = text;
  final trimmedKey = apiKey.trim();
  if (trimmedKey.isNotEmpty) {
    result = result.replaceAll(trimmedKey, '[REDACTED]');
  }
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

ChatModelException _sanitizeAiException(
  ChatModelException error,
  String apiKey,
) => ChatModelException(
  category: error.category,
  message: _sanitizeAiText(error.message, apiKey),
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

ChatModelException _mapAiException(
  Object error, {
  required String apiKey,
  AiCancelToken? cancelToken,
}) {
  if (error is ChatModelException) {
    return _sanitizeAiException(error, apiKey);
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
  final detail = _sanitizeAiText(_readRawErrorMessage(error), apiKey);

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
}) async {
  if (!validation.isValid) {
    throw ChatModelException(
      category: ChatModelErrorCategory.invalidUrl,
      message: _sanitizeAiText(validation.error ?? '服务地址无效', apiKey),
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
  );
  try {
    final requestFuture = guard.get(
      Uri.parse(modelsUrl),
      headers: <String, String>{
        'Authorization': 'Bearer $apiKey',
        'Accept': 'application/json',
      },
    );
    final response = timeout == null
        ? await requestFuture
        : await requestFuture.timeout(timeout);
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
    throw _sanitizeAiException(error, apiKey);
  } catch (error) {
    throw _mapAiException(error, apiKey: apiKey, cancelToken: cancelToken);
  } finally {
    guard.close();
  }
}

class DartanticChatModelAdapter implements ChatModelAdapter {
  const DartanticChatModelAdapter({this.innerClientFactory});

  /// 测试可注入自定义底层客户端；生产环境使用系统默认客户端。
  final http.Client Function()? innerClientFactory;

  http.Client _createInnerClient() =>
      innerClientFactory?.call() ?? http.Client();

  @override
  Future<ModelDiscoveryResult> discoverModels({
    required AiChatConfig config,
    required String apiKey,
    AiCancelToken? cancelToken,
  }) {
    final validation = AiEndpointValidator.normalizeChatBaseUrl(
      config.baseUrl,
      allowLanHttp: config.allowLanHttp,
    );
    return fetchOpenAiCompatibleModels(
      validation: validation,
      currentModelId: config.modelId,
      apiKey: apiKey,
      innerClient:
          validation.isValid && (validation.modelsUrl?.isNotEmpty ?? false)
          ? _createInnerClient()
          : null,
      cancelToken: cancelToken,
      selectPreferredChatModel: true,
    );
  }

  @override
  Future<CapabilityProbeResult> probeCapabilities({
    required AiChatConfig config,
    required String apiKey,
    String? modelId,
    AiCancelToken? cancelToken,
  }) async {
    final validation = AiEndpointValidator.normalizeChatBaseUrl(
      config.baseUrl,
      allowLanHttp: config.allowLanHttp,
    );
    final testedAt = DateTime.now().toUtc();
    final resolvedModel = (modelId ?? config.modelId).trim();
    if (!validation.isValid) {
      return CapabilityProbeResult(
        baseUrl: config.baseUrl.trim(),
        resolvedModel: resolvedModel,
        authOk: false,
        toolsOk: false,
        visionOk: false,
        errorCategory: ChatModelErrorCategory.invalidUrl,
        errorSummary: _sanitizeText(validation.error ?? '服务地址无效', apiKey),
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

    // 步骤 A：极短鉴权 + 工具往返探测，不含任何作品内容。
    final toolProbeRequest = ChatTurnRequest(
      config: config,
      apiKey: apiKey,
      modelIdOverride: resolvedModel,
      messages: <AgentChatMessage>[
        AgentChatMessage.user(_toolProbePrompt),
      ],
      tools: const <AgentToolSpec>[_echoProbeToolSpec],
      cancelToken: cancelToken,
    );
    final firstOutcome = await _executeTurn(
      toolProbeRequest,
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
        // 模型未调用工具（或明确拒绝），不视为致命错误。
        toolsOk = false;
      } else {
        final roundTripRequest = ChatTurnRequest(
          config: config,
          apiKey: apiKey,
          modelIdOverride: resolvedModel,
          messages: <AgentChatMessage>[
            AgentChatMessage.user(_toolProbePrompt),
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
          tools: const <AgentToolSpec>[_echoProbeToolSpec],
          cancelToken: cancelToken,
        );
        final roundTripOutcome = await _executeTurn(
          roundTripRequest,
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
      // 步骤 B：发送内存合成的 4×4 PNG，验证多模态输入能力。
      final visionRequest = ChatTurnRequest(
        config: config,
        apiKey: apiKey,
        modelIdOverride: resolvedModel,
        messages: <AgentChatMessage>[
          AgentChatMessage.user(
            _visionProbePrompt,
            images: <AgentImageAttachment>[
              AgentImageAttachment(
                bytes: base64Decode(_probePngBase64),
                mimeType: 'image/png',
                label: 'probe.png',
              ),
            ],
          ),
        ],
        tools: const <AgentToolSpec>[],
        cancelToken: cancelToken,
      );
      final visionOutcome = await _executeTurn(
        visionRequest,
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
          : _sanitizeText(fatal.message, apiKey),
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

  @override
  Future<ChatTurnResult> sendTurn(ChatTurnRequest request) async {
    final outcome = await _executeTurn(request);
    if (outcome.error != null) throw outcome.error!;
    return outcome.result!;
  }

  Future<_TurnOutcome> _executeTurn(
    ChatTurnRequest request, {
    bool applyThinkingProfile = true,
  }) async {
    final cancelToken = request.cancelToken;
    if (cancelToken?.isCancelled ?? false) {
      return _TurnOutcome.failure(
        const ChatModelException(
          category: ChatModelErrorCategory.cancelled,
          message: '请求已取消',
        ),
        0,
      );
    }

    final validation = AiEndpointValidator.normalizeChatBaseUrl(
      request.config.baseUrl,
      allowLanHttp: request.config.allowLanHttp,
    );
    if (!validation.isValid) {
      return _TurnOutcome.failure(
        ChatModelException(
          category: ChatModelErrorCategory.invalidUrl,
          message: _sanitizeText(validation.error ?? '服务地址无效', request.apiKey),
        ),
        0,
      );
    }

    final overrideModel = request.modelIdOverride?.trim() ?? '';
    final modelId = overrideModel.isNotEmpty
        ? overrideModel
        : request.config.modelId.trim();
    if (modelId.isEmpty) {
      return _TurnOutcome.failure(
        const ChatModelException(
          category: ChatModelErrorCategory.modelIncompatible,
          message: '未指定模型 ID，请先发现或填写模型 ID',
        ),
        0,
      );
    }

    final baseUri = Uri.parse(validation.baseUrl);
    final profile = applyThinkingProfile
        ? request.config.profileFor(modelId)
        : null;
    GuardedAiHttpClient? guard;
    OpenAIChatModel? model;
    try {
      guard = GuardedAiHttpClient(
        allowedBaseUri: baseUri,
        inner: _createInnerClient(),
        cancelToken: cancelToken,
        thinkingProfile: profile,
      );
      final tools = request.tools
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
      model = OpenAIChatModel(
        name: modelId,
        apiKey: request.apiKey,
        tools: tools.isEmpty ? null : tools,
        baseUrl: baseUri,
        client: guard,
        defaultOptions: OpenAIChatOptions(
          temperature: request.temperature,
          maxTokens: request.maxTokens,
        ),
      );
      final messages = request.messages
          .map(_toDartanticMessage)
          .toList(growable: false);
      final aggregate = await _aggregateStream(
        model.sendStream(messages),
        cancelToken: cancelToken,
        apiKey: request.apiKey,
        onPartialText: request.onPartialText,
      );
      return _TurnOutcome.success(
        ChatTurnResult(
          text: aggregate.text,
          toolCalls: List<AgentToolCall>.unmodifiable(aggregate.toolCalls),
          usage: aggregate.usage,
          requestCount: guard.requestCount,
          modelId: modelId,
          finishReason: aggregate.finishReason,
        ),
      );
    } catch (error) {
      return _TurnOutcome.failure(
        _mapException(
          error,
          apiKey: request.apiKey,
          cancelToken: cancelToken,
        ),
        guard?.requestCount ?? 0,
      );
    } finally {
      model?.dispose();
      guard?.close();
    }
  }

  ChatMessage _toDartanticMessage(AgentChatMessage message) {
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
        return ChatMessage.model(
          message.text,
          parts: <StandardPart>[
            for (final call in message.toolCalls)
              ToolPart.call(
                callId: call.id,
                toolName: call.name,
                arguments: call.arguments,
              ),
          ],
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

  Future<_StreamAggregate> _aggregateStream(
    Stream<ChatResult<ChatMessage>> stream, {
    required AiCancelToken? cancelToken,
    required String apiKey,
    void Function(String cumulativeText)? onPartialText,
  }) {
    final completer = Completer<_StreamAggregate>();
    final aggregate = _StreamAggregate();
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
          _mapException(
            error,
            apiKey: apiKey,
            cancelToken: cancelToken,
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

  ChatModelException _mapException(
    Object error, {
    required String apiKey,
    AiCancelToken? cancelToken,
  }) => _mapAiException(error, apiKey: apiKey, cancelToken: cancelToken);

  String _sanitizeText(String text, String apiKey) =>
      _sanitizeAiText(text, apiKey);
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

class _TurnOutcome {
  const _TurnOutcome._({
    required this.result,
    required this.error,
    required this.requestCount,
  });

  factory _TurnOutcome.success(ChatTurnResult result) => _TurnOutcome._(
    result: result,
    error: null,
    requestCount: result.requestCount,
  );

  factory _TurnOutcome.failure(ChatModelException error, int requestCount) =>
      _TurnOutcome._(
        result: null,
        error: error,
        requestCount: requestCount,
      );

  final ChatTurnResult? result;
  final ChatModelException? error;
  final int requestCount;
}

class _StreamAggregate {
  final StringBuffer _textBuffer = StringBuffer();
  final Map<String, AgentToolCall> _toolCalls = <String, AgentToolCall>{};
  ChatTokenUsage usage = const ChatTokenUsage();
  String? finishReason;

  String get text => _textBuffer.toString();
  List<AgentToolCall> get toolCalls => _toolCalls.values.toList(growable: false);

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

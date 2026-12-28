import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../ai_settings.dart';
import 'chat_protocol.dart';

/// 受控 HTTP 客户端：只向已校验的同源地址发送请求，并阻断重定向扩散。
class GuardedAiHttpClient extends http.BaseClient {
  GuardedAiHttpClient({
    required this.allowedBaseUri,
    http.Client? inner,
    this.cancelToken,
    this.thinkingProfile,
    this.compat = const ChatApiCompat(),
    this.requestInterceptor,
    this.responseStreamTransformer,
    this.normalizeOpenAiSse = false,
  }) : _inner = inner ?? http.Client() {
    _onCancel = _abort;
    cancelToken?.addListener(_onCancel);
  }

  final Uri allowedBaseUri;
  final AiCancelToken? cancelToken;
  final AiModelProfile? thinkingProfile;
  final ChatApiCompat compat;
  final http.BaseRequest Function(http.BaseRequest request)? requestInterceptor;
  final Stream<List<int>> Function(Stream<List<int>> source)?
  responseStreamTransformer;

  /// 仅 OpenAI Chat Completions 驱动需要修正网关重复 tool_call id 的 SSE。
  final bool normalizeOpenAiSse;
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

    // 仅允许与已校验配置同源，禁止把鉴权信息发往第三方主机。
    final expectedOrigin = AiEndpointValidator.originOf(allowedBaseUri);
    final actualOrigin = AiEndpointValidator.originOf(request.url);
    if (actualOrigin != expectedOrigin) {
      throw const ChatModelException(
        category: ChatModelErrorCategory.invalidUrl,
        message: '已拒绝向非配置服务源的地址发送请求',
        rawCode: 'cross_origin_blocked',
      );
    }

    var outgoing = request;
    final profile = thinkingProfile;
    if (requestInterceptor != null) {
      outgoing = requestInterceptor!(outgoing);
    } else if (profile != null && profile.shouldSendThinkingParam) {
      outgoing = _applyLegacyThinkingParams(outgoing, profile);
    }
    final sanitizedCustomHeaders = ChatApiCompat.sanitizeHeaders(
      compat.customHeaders,
    );
    if (sanitizedCustomHeaders.isNotEmpty) {
      outgoing.headers.addAll(sanitizedCustomHeaders);
    }
    // 禁止底层自动跟随重定向，避免鉴权头被转发到重定向目标。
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
    Stream<List<int>> stream = response.stream;
    var transformed = false;
    if (response.statusCode >= 200 &&
        response.statusCode < 300 &&
        contentType.contains('text/event-stream') &&
        normalizeOpenAiSse) {
      stream = normalizeOpenAiSseStream(stream);
      transformed = true;
    }
    if (responseStreamTransformer != null) {
      stream = responseStreamTransformer!(stream);
      transformed = true;
    }
    if (transformed) {
      return http.StreamedResponse(
        stream,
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

  /// 兼容旧调用方的模型级 `reasoning_effort` 注入。
  static http.BaseRequest _applyLegacyThinkingParams(
    http.BaseRequest request,
    AiModelProfile profile,
  ) {
    if (request is! http.Request) return request;
    if (request.method.toUpperCase() != 'POST') return request;
    if (!request.url.path.endsWith('/chat/completions')) return request;
    final effort = profile.reasoningEffort.trim();
    if (!profile.supportsThinking || effort.isEmpty) return request;
    return rewriteJsonRequest(request, (body) {
      body['reasoning_effort'] = effort;
    });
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

/// 规范化 OpenAI 兼容网关的 SSE 流。
///
/// 部分代理会在同一个 tool_call 的后续 arguments 增量分片里重复携带相同 id，
/// 而 dartantic_ai 会把带 id 的分片当成新的 tool_call 导致半截 JSON 解析失败。
/// 这里按 `(choiceIndex, toolCallIndex)` 隔离判定重复 id，并清理空 finish_reason。
Stream<List<int>> normalizeOpenAiSseStream(Stream<List<int>> source) async* {
  final seenIdsByChoiceTool = <String, String>{};
  final seenNamesByChoiceTool = <String, String>{};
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
        for (var choiceIdx = 0; choiceIdx < choices.length; choiceIdx++) {
          final choice = choices[choiceIdx];
          if (choice is! Map<String, dynamic>) continue;
          final choiceIndex = choice['index'] is int
              ? choice['index'] as int
              : choiceIdx;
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
            final toolIdx = rawCall['index'] is int
                ? rawCall['index'] as int
                : 0;
            final pairKey = '$choiceIndex:$toolIdx';
            final id = rawCall['id'];
            final fn = rawCall['function'];
            final fnName = fn is Map<String, dynamic> && fn['name'] is String
                ? fn['name'] as String
                : null;
            if (id is String && id.isNotEmpty) {
              if (seenIdsByChoiceTool[pairKey] == id) {
                rawCall.remove('id');
                rawCall.remove('type');
                if (fn is Map<String, dynamic>) {
                  if (fnName == '' ||
                      (fnName != null && fnName == seenNamesByChoiceTool[pairKey])) {
                    fn.remove('name');
                  }
                }
                mutated = true;
              } else {
                seenIdsByChoiceTool[pairKey] = id;
                if (fnName != null && fnName.isNotEmpty) {
                  seenNamesByChoiceTool[pairKey] = fnName;
                }
              }
            } else if (fnName != null &&
                fnName.isNotEmpty &&
                !seenNamesByChoiceTool.containsKey(pairKey)) {
              seenNamesByChoiceTool[pairKey] = fnName;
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

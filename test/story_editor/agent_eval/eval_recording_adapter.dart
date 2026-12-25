import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;

import 'eval_config.dart';

/// 单次对话模型请求的完整轨迹记录。
class EvalModelRequestRecord {
  const EvalModelRequestRecord({
    required this.seq,
    required this.turnIndex,
    required this.turnRequestIndex,
    required this.startedAt,
    required this.endedAt,
    required this.durationMs,
    required this.modelId,
    required this.inputMessageCount,
    required this.inputImageCount,
    required this.inputImageLabels,
    required this.toolNames,
    required this.responseText,
    required this.toolCalls,
    this.promptTokens,
    this.completionTokens,
    this.totalTokens,
    this.finishReason,
    this.errorCategory,
    this.errorMessage,
    this.budgetExceeded = false,
  });

  final int seq;
  final int turnIndex;
  final int turnRequestIndex;
  final DateTime startedAt;
  final DateTime endedAt;
  final int durationMs;
  final String modelId;
  final int inputMessageCount;
  final int inputImageCount;
  final List<String> inputImageLabels;
  final List<String> toolNames;
  final String responseText;
  final List<AgentToolCall> toolCalls;
  final int? promptTokens;
  final int? completionTokens;
  final int? totalTokens;
  final String? finishReason;
  final String? errorCategory;
  final String? errorMessage;
  final bool budgetExceeded;

  Map<String, Object?> toJson(Iterable<String> secrets) => <String, Object?>{
    'seq': seq,
    'turnIndex': turnIndex,
    'turnRequestIndex': turnRequestIndex,
    'startedAt': startedAt.toUtc().toIso8601String(),
    'endedAt': endedAt.toUtc().toIso8601String(),
    'durationMs': durationMs,
    'modelId': modelId,
    'inputMessageCount': inputMessageCount,
    'inputImageCount': inputImageCount,
    'inputImageLabels': [
      for (final label in inputImageLabels) redactEvalSecrets(label, secrets),
    ],
    'toolNames': toolNames,
    'responseText': redactEvalSecrets(responseText, secrets),
    'toolCalls': [
      for (final call in toolCalls)
        <String, Object?>{
          'id': call.id,
          'name': call.name,
          'arguments': redactEvalJsonValue(call.arguments, secrets),
        },
    ],
    'usage': <String, Object?>{
      'promptTokens': promptTokens,
      'completionTokens': completionTokens,
      'totalTokens': totalTokens,
    },
    if (finishReason != null) 'finishReason': finishReason,
    if (errorCategory != null) 'errorCategory': errorCategory,
    if (errorMessage != null)
      'errorMessage': redactEvalSecrets(errorMessage!, secrets),
    if (budgetExceeded) 'budgetExceeded': true,
  };
}

/// 记录每次 `sendTurn` 并执行单轮/单用例请求硬预算熔断的适配器包装器。
class EvalRecordingChatModelAdapter implements ChatModelAdapter {
  EvalRecordingChatModelAdapter({
    required this.inner,
    required this.maxRequestsPerTurn,
    required this.maxRequestsPerCase,
    this.secrets = const <String>[],
    this.onRecord,
  });

  final ChatModelAdapter inner;
  final int maxRequestsPerTurn;
  final int maxRequestsPerCase;
  final List<String> secrets;
  final void Function(EvalModelRequestRecord record)? onRecord;

  final List<EvalModelRequestRecord> records = <EvalModelRequestRecord>[];
  int _turnIndex = 0;
  int _turnRequestCount = 0;
  int _caseRequestCount = 0;
  bool _budgetExceeded = false;
  String? _budgetExceededReason;

  int get turnIndex => _turnIndex;
  int get turnRequestCount => _turnRequestCount;
  int get caseRequestCount => _caseRequestCount;
  bool get budgetExceeded => _budgetExceeded;
  String? get budgetExceededReason => _budgetExceededReason;

  /// 在每一轮用户消息开始前重置单轮请求计数。
  void beginTurn(int index) {
    _turnIndex = index;
    _turnRequestCount = 0;
  }

  /// 汇总本用例已观察到的 Token 用量（服务端未返回时保持 null 或仅累加已知部分）。
  ({int prompt, int completion, int total, bool anyKnown}) summarizeUsage() {
    var prompt = 0;
    var completion = 0;
    var total = 0;
    var anyKnown = false;
    for (final record in records) {
      if (record.promptTokens != null) {
        prompt += record.promptTokens!;
        anyKnown = true;
      }
      if (record.completionTokens != null) {
        completion += record.completionTokens!;
        anyKnown = true;
      }
      if (record.totalTokens != null) {
        total += record.totalTokens!;
        anyKnown = true;
      } else if (record.promptTokens != null ||
          record.completionTokens != null) {
        total += (record.promptTokens ?? 0) + (record.completionTokens ?? 0);
      }
    }
    return (
      prompt: prompt,
      completion: completion,
      total: total,
      anyKnown: anyKnown,
    );
  }

  @override
  Future<ModelDiscoveryResult> discoverModels({
    required AiChatConfig config,
    required String apiKey,
    AiCancelToken? cancelToken,
  }) => inner.discoverModels(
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
  }) => inner.probeCapabilities(
    config: config,
    apiKey: apiKey,
    modelId: modelId,
    cancelToken: cancelToken,
  );

  @override
  Future<ChatTurnResult> sendTurn(ChatTurnRequest request) async {
    final startedAt = DateTime.now().toUtc();
    final seq = records.length + 1;
    final imageLabels = <String>[];
    for (final message in request.messages) {
      for (final imgAttachment in message.images) {
        imageLabels.add(
          imgAttachment.label ??
              imgAttachment.frameId ??
              imgAttachment.mimeType,
        );
      }
    }
    final toolNames = [for (final tool in request.tools) tool.name];
    final targetModel = (request.modelIdOverride?.trim().isNotEmpty ?? false)
        ? request.modelIdOverride!.trim()
        : request.config.modelId;

    if (_turnRequestCount >= maxRequestsPerTurn) {
      return _tripBudget(
        seq: seq,
        startedAt: startedAt,
        modelId: targetModel,
        inputMessageCount: request.messages.length,
        imageLabels: imageLabels,
        toolNames: toolNames,
        reason:
            '单轮模型请求数已达上限（$maxRequestsPerTurn），强制熔断以防止死循环烧费。',
      );
    }
    if (_caseRequestCount >= maxRequestsPerCase) {
      return _tripBudget(
        seq: seq,
        startedAt: startedAt,
        modelId: targetModel,
        inputMessageCount: request.messages.length,
        imageLabels: imageLabels,
        toolNames: toolNames,
        reason:
            '单用例模型请求总数已达上限（$maxRequestsPerCase），强制熔断以防止死循环烧费。',
      );
    }

    _turnRequestCount++;
    _caseRequestCount++;
    final currentTurnReq = _turnRequestCount;
    final sw = Stopwatch()..start();
    try {
      final result = await inner.sendTurn(request);
      sw.stop();
      final record = EvalModelRequestRecord(
        seq: seq,
        turnIndex: _turnIndex,
        turnRequestIndex: currentTurnReq,
        startedAt: startedAt,
        endedAt: DateTime.now().toUtc(),
        durationMs: sw.elapsedMilliseconds,
        modelId: result.modelId.isNotEmpty ? result.modelId : targetModel,
        inputMessageCount: request.messages.length,
        inputImageCount: imageLabels.length,
        inputImageLabels: List<String>.unmodifiable(imageLabels),
        toolNames: List<String>.unmodifiable(toolNames),
        responseText: result.text,
        toolCalls: List<AgentToolCall>.unmodifiable(result.toolCalls),
        promptTokens: result.usage.promptTokens,
        completionTokens: result.usage.completionTokens,
        totalTokens: result.usage.totalTokens,
        finishReason: result.finishReason,
      );
      records.add(record);
      onRecord?.call(record);
      return result;
    } on ChatModelException catch (error) {
      sw.stop();
      final record = EvalModelRequestRecord(
        seq: seq,
        turnIndex: _turnIndex,
        turnRequestIndex: currentTurnReq,
        startedAt: startedAt,
        endedAt: DateTime.now().toUtc(),
        durationMs: sw.elapsedMilliseconds,
        modelId: targetModel,
        inputMessageCount: request.messages.length,
        inputImageCount: imageLabels.length,
        inputImageLabels: List<String>.unmodifiable(imageLabels),
        toolNames: List<String>.unmodifiable(toolNames),
        responseText: '',
        toolCalls: const <AgentToolCall>[],
        errorCategory: error.category.name,
        errorMessage: redactEvalSecrets(error.message, secrets),
      );
      records.add(record);
      onRecord?.call(record);
      rethrow;
    } catch (error) {
      sw.stop();
      final record = EvalModelRequestRecord(
        seq: seq,
        turnIndex: _turnIndex,
        turnRequestIndex: currentTurnReq,
        startedAt: startedAt,
        endedAt: DateTime.now().toUtc(),
        durationMs: sw.elapsedMilliseconds,
        modelId: targetModel,
        inputMessageCount: request.messages.length,
        inputImageCount: imageLabels.length,
        inputImageLabels: List<String>.unmodifiable(imageLabels),
        toolNames: List<String>.unmodifiable(toolNames),
        responseText: '',
        toolCalls: const <AgentToolCall>[],
        errorCategory: 'unexpected',
        errorMessage: redactEvalSecrets(error.toString(), secrets),
      );
      records.add(record);
      onRecord?.call(record);
      rethrow;
    }
  }

  Never _tripBudget({
    required int seq,
    required DateTime startedAt,
    required String modelId,
    required int inputMessageCount,
    required List<String> imageLabels,
    required List<String> toolNames,
    required String reason,
  }) {
    _budgetExceeded = true;
    _budgetExceededReason = reason;
    final record = EvalModelRequestRecord(
      seq: seq,
      turnIndex: _turnIndex,
      turnRequestIndex: _turnRequestCount,
      startedAt: startedAt,
      endedAt: DateTime.now().toUtc(),
      durationMs: 0,
      modelId: modelId,
      inputMessageCount: inputMessageCount,
      inputImageCount: imageLabels.length,
      inputImageLabels: List<String>.unmodifiable(imageLabels),
      toolNames: List<String>.unmodifiable(toolNames),
      responseText: '',
      toolCalls: const <AgentToolCall>[],
      errorCategory: ChatModelErrorCategory.cancelled.name,
      errorMessage: reason,
      budgetExceeded: true,
    );
    records.add(record);
    onRecord?.call(record);
    throw ChatModelException(
      category: ChatModelErrorCategory.cancelled,
      message: reason,
      retryable: false,
      rawCode: 'eval_budget_exceeded',
    );
  }
}

/// Mock 生图请求的记录条目。
class EvalMockImageGenRecord {
  const EvalMockImageGenRecord({
    required this.timestamp,
    required this.mode,
    required this.url,
    required this.model,
    required this.prompt,
    required this.size,
    required this.count,
    required this.referenceCount,
  });

  final DateTime timestamp;
  final String mode;
  final String url;
  final String model;
  final String prompt;
  final String size;
  final int count;
  final int referenceCount;

  Map<String, Object?> toJson(Iterable<String> secrets) => <String, Object?>{
    'timestamp': timestamp.toUtc().toIso8601String(),
    'mode': mode,
    'url': redactEvalSecrets(url, secrets),
    'model': model,
    'prompt': redactEvalSecrets(prompt, secrets),
    'size': size,
    'count': count,
    'referenceCount': referenceCount,
  };
}

/// 拦截 OpenAI `/images/generations` 与 `/images/edits` 并现画合法 PNG 的假 HTTP 客户端。
///
/// 通过 `ImageGenService(clientFactory: () => EvalMockImageGenClient(records: ...))`
/// 注入，使生图提议 → 确认 → 生成 → 采用 → 写入作品 → 离屏试播整条链路零费用真跑通。
class EvalMockImageGenClient extends http.BaseClient {
  EvalMockImageGenClient({required this.records, this.width = 640, this.height = 360});

  final List<EvalMockImageGenRecord> records;
  final int width;
  final int height;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final path = request.url.path;
    final method = request.method.toUpperCase();
    if (method == 'POST' && path.endsWith('/images/generations')) {
      return _handleGenerations(request);
    }
    if (method == 'POST' && path.endsWith('/images/edits')) {
      return _handleEdits(request);
    }
    return _jsonResponse(
      404,
      <String, Object?>{
        'error': <String, Object?>{
          'message': 'EvalMockImageGenClient 不支持该路径：$method $path',
          'type': 'invalid_request_error',
        },
      },
    );
  }

  Future<http.StreamedResponse> _handleGenerations(
    http.BaseRequest request,
  ) async {
    String model = '';
    String prompt = '';
    String size = '${width}x$height';
    int count = 1;
    if (request is http.Request) {
      final decoded = jsonDecode(utf8.decode(request.bodyBytes));
      if (decoded is Map) {
        model = decoded['model']?.toString() ?? '';
        prompt = decoded['prompt']?.toString() ?? '';
        size = decoded['size']?.toString() ?? size;
        final rawN = decoded['n'];
        if (rawN is int && rawN > 0) count = rawN.clamp(1, 4);
      }
    }
    records.add(
      EvalMockImageGenRecord(
        timestamp: DateTime.now().toUtc(),
        mode: 'generations',
        url: request.url.toString(),
        model: model,
        prompt: prompt,
        size: size,
        count: count,
        referenceCount: 0,
      ),
    );
    return _imageDataResponse(count: count, seed: prompt.hashCode);
  }

  Future<http.StreamedResponse> _handleEdits(http.BaseRequest request) async {
    String model = '';
    String prompt = '';
    String size = '${width}x$height';
    int count = 1;
    int refCount = 0;
    if (request is http.MultipartRequest) {
      model = request.fields['model'] ?? '';
      prompt = request.fields['prompt'] ?? '';
      size = request.fields['size'] ?? size;
      final parsedN = int.tryParse(request.fields['n'] ?? '');
      if (parsedN != null && parsedN > 0) count = parsedN.clamp(1, 4);
      refCount = request.files.length;
    }
    records.add(
      EvalMockImageGenRecord(
        timestamp: DateTime.now().toUtc(),
        mode: 'edits',
        url: request.url.toString(),
        model: model,
        prompt: prompt,
        size: size,
        count: count,
        referenceCount: refCount,
      ),
    );
    return _imageDataResponse(count: count, seed: prompt.hashCode ^ refCount);
  }

  http.StreamedResponse _imageDataResponse({
    required int count,
    required int seed,
  }) {
    final data = <Map<String, String>>[];
    for (var i = 0; i < count; i++) {
      final pngBytes = buildMockGeneratedPng(
        width: width,
        height: height,
        seed: seed + i * 31,
      );
      data.add(<String, String>{'b64_json': base64Encode(pngBytes)});
    }
    return _jsonResponse(
      200,
      <String, Object?>{
        'created': DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000,
        'data': data,
      },
    );
  }

  http.StreamedResponse _jsonResponse(
    int statusCode,
    Map<String, Object?> body,
  ) {
    final bytes = utf8.encode(jsonEncode(body));
    return http.StreamedResponse(
      Stream<List<int>>.value(bytes),
      statusCode,
      headers: const <String, String>{'content-type': 'application/json'},
    );
  }

  @override
  void close() {
    // 复用记录列表，无需关闭外部资源。
  }
}

/// 用 `package:image` 生成合法、带有渐变色块与几何边框的 PNG，确保通过 MIME 与尺寸校验。
Uint8List buildMockGeneratedPng({
  int width = 640,
  int height = 360,
  int seed = 0,
}) {
  final canvas = img.Image(width: width, height: height);
  final accentShift = seed.abs() % 60;
  for (var y = 0; y < height; y++) {
    final ty = y / (height - 1);
    for (var x = 0; x < width; x++) {
      final tx = x / (width - 1);
      final r = (18 + tx * 24 + ty * 36 + accentShift * 0.4).round().clamp(
        0,
        255,
      );
      final g = (30 + (1 - ty) * 68 + tx * 28).round().clamp(0, 255);
      final b = (56 + (1 - ty) * 105 + tx * 45).round().clamp(0, 255);
      canvas.setPixelRgba(x, y, r, g, b, 255);
    }
  }
  // 外边框与内框
  final borderColor = img.ColorRgba8(92, 200, 255, 255);
  img.drawRect(
    canvas,
    x1: 8,
    y1: 8,
    x2: width - 9,
    y2: height - 9,
    color: borderColor,
    thickness: 3,
  );
  img.drawRect(
    canvas,
    x1: 20,
    y1: 20,
    x2: width - 21,
    y2: height - 21,
    color: img.ColorRgba8(245, 194, 66, 200),
    thickness: 1,
  );
  // 居中发光遗迹核心菱形
  final cx = width ~/ 2;
  final cy = height ~/ 2;
  img.fillCircle(
    canvas,
    x: cx,
    y: cy,
    radius: 68,
    color: img.ColorRgba8(70, 185, 245, 110),
  );
  img.fillCircle(
    canvas,
    x: cx,
    y: cy,
    radius: 36,
    color: img.ColorRgba8(220, 246, 255, 230),
  );
  img.drawLine(
    canvas,
    x1: cx - 120,
    y1: cy,
    x2: cx + 120,
    y2: cy,
    color: img.ColorRgba8(160, 230, 255, 180),
    thickness: 2,
  );
  img.drawLine(
    canvas,
    x1: cx,
    y1: cy - 90,
    x2: cx,
    y2: cy + 90,
    color: img.ColorRgba8(160, 230, 255, 180),
    thickness: 2,
  );
  return Uint8List.fromList(img.encodePng(canvas));
}

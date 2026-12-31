// ignore_for_file: prefer_initializing_formals
// 公开命名参数 `auth` / `adapter` 需映射到私有字段，无法使用初始化形参。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'mcp_auth.dart';
import 'mcp_host_adapter.dart';

/// 当前实现的 MCP 协议版本。
const String kMcpProtocolVersion = '2025-11-25';

/// 支持协商的 MCP 协议版本集合；受支持时原样回显客户端版本，否则回退到 [kMcpProtocolVersion]。
const List<String> kMcpSupportedProtocolVersions = [
  '2025-03-26',
  '2025-06-18',
  '2025-11-25',
];

const String kMcpServerName = 'arkarchive-mcp';
const String kMcpServerVersion = '2.0.0';
const int kMcpDefaultPort = 38471;
const String kMcpEndpointPath = '/mcp';
const int kMcpMaxRequestBytes = 8 * 1024 * 1024;
const String kMcpStoryEditingPromptName = 'arkarchive_story_editing';

/// 明确禁止通过外部 MCP 暴露或调用的内置助手专用工具。
const Set<String> kMcpForbiddenTools = {
  'image_propose',
  'attachment_usage_propose',
};

/// 生成 Streamable HTTP MCP 客户端配置 JSON 片段。
String buildMcpClientConfigJson({required String endpointUrl}) {
  final config = <String, Object?>{
    'mcpServers': <String, Object?>{
      'arkarchive': <String, Object?>{'type': 'http', 'url': endpointUrl},
    },
  };
  return const JsonEncoder.withIndent('  ').convert(config);
}

/// 本机 Streamable HTTP MCP 服务端。
///
/// 只绑定 `127.0.0.1`，并通过 Host/Origin 与会话校验保护本机编辑器，
/// 避免 DNS Rebinding 与跨站请求；本机回环访问无需额外令牌。
class McpHttpServer extends ChangeNotifier {
  McpHttpServer({
    required McpAuthManager auth,
    required McpHostAdapter adapter,
    int maxRequestBytes = kMcpMaxRequestBytes,
    Duration sseKeepAliveInterval = const Duration(seconds: 15),
  }) : _auth = auth,
       _adapter = adapter,
       _maxRequestBytes = maxRequestBytes,
       _sseKeepAliveInterval = sseKeepAliveInterval {
    _auth.addListener(_handleAuthChanged);
    _lastToolsSignature = _toolPermissionSignature();
  }

  static const List<McpToolDefinition> _hostToolDefinitions = [
    McpToolDefinition(
      name: 'story_status',
      description:
          '查看 MCP 服务状态、当前会话绑定作品、已授权作品、当前编辑回合（isEditing / activeEdit）与读写权限。'
          '写入前必须先调用 story_edit_session(action="begin") 开启编辑回合。',
      inputSchema: {
        'type': 'object',
        'properties': <String, Object?>{},
        'additionalProperties': false,
      },
    ),
    McpToolDefinition(
      name: 'story_open',
      description:
          '以只读方式打开并绑定一个已授权作品到当前 MCP 会话；省略 projectId 时自动选择当前编辑器作品或唯一已授权作品。'
          '打开不会抢占写锁，也不会开启编辑回合；需要写入时请另调用 story_edit_session(action="begin")。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'projectId': {'type': 'string', 'description': '要打开的作品 ID；省略时自动选择'},
        },
        'additionalProperties': false,
      },
    ),
    McpToolDefinition(
      name: 'story_edit_session',
      description:
          '开启或结束显式编辑回合。调用 story_patch（含 dryRun）、asset_import 或 story_undo 前必须先执行 action="begin" 获取编辑锁；'
          '编辑完成后执行 action="end" 释放编辑锁。同一作品同一时间只允许一个外部 MCP 会话编辑。'
          '若返回 EDIT_INTERRUPTED（retryable: false），表示用户已停止并接管本轮编辑，必须立即停止后续编辑并告知用户，'
          '未经用户明确同意不要再次 begin。空闲超时后回合会自动结束，再次写入会返回 EDIT_SESSION_TIMEOUT。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'action': {
            'type': 'string',
            'enum': ['begin', 'end'],
            'description': 'begin：开启编辑回合并获取写租约；end：结束当前编辑回合并释放编辑锁',
          },
          'projectId': {
            'type': 'string',
            'description': '目标作品 ID；省略时使用当前绑定作品或自动选择',
          },
          'reason': {
            'type': 'string',
            'description': '可选，简短说明本轮编辑目的（仅 action=begin 时生效），会显示在编辑器协作横幅中',
          },
        },
        'required': ['action'],
        'additionalProperties': false,
      },
    ),
    McpToolDefinition(
      name: 'story_focus',
      description: '只读定位到剧情编辑器中的指定场景、剧情节点或指令，便于人工查看；不会开启编辑回合。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'projectId': {
            'type': 'string',
            'description': '作品 ID；省略时使用当前绑定作品或自动选择',
          },
          'sceneRef': {'type': 'string', 'description': '场景引用'},
          'beatRef': {'type': 'string', 'description': '剧情节点引用'},
          'commandRef': {'type': 'string', 'description': '指令引用'},
        },
        'additionalProperties': false,
      },
    ),
    McpToolDefinition(
      name: 'story_undo',
      description:
          '撤销当前 MCP 会话在绑定作品上最近一次提交的批次修改（中间若已有其他编辑则拒绝）。'
          '调用前必须已通过 story_edit_session(action="begin") 开启活跃编辑回合；'
          '若本轮编辑已被用户停止并接管将返回 EDIT_INTERRUPTED。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'projectId': {
            'type': 'string',
            'description': '作品 ID；省略时使用当前绑定作品或自动选择',
          },
          'expectedBaseRevision': {
            'type': 'integer',
            'minimum': 0,
            'description': '期望的基线版本；不一致时拒绝撤销',
          },
        },
        'additionalProperties': false,
      },
    ),
  ];

  final McpAuthManager _auth;
  final McpHostAdapter _adapter;
  final int _maxRequestBytes;
  final Duration _sseKeepAliveInterval;

  HttpServer? _server;
  int? _boundPort;
  String? _lastError;
  bool _disposed = false;
  Future<void> _lifecycleQueue = Future<void>.value();

  final Map<String, Set<_SseConnection>> _sseBySession = {};
  final Map<String, McpCancelToken> _inflight = {};
  final Set<String> _closedSessionIds = {};
  String? _lastToolsSignature;

  bool get isRunning => _server != null;
  int? get boundPort => _boundPort;
  String? get endpointUrl => _boundPort == null
      ? null
      : 'http://127.0.0.1:$_boundPort$kMcpEndpointPath';
  String? get lastError => _lastError;

  /// 启动服务；重复调用在已运行状态下幂等返回。
  ///
  /// 指定端口被占用且 [fallbackToEphemeralPort] 为 true 时会回退到系统分配端口，
  /// 否则记录 [lastError] 并抛出原始 [SocketException]。
  Future<void> start({
    int port = kMcpDefaultPort,
    bool fallbackToEphemeralPort = false,
  }) {
    if (port < 0 || port > 65535) {
      return Future<void>.error(
        ArgumentError.value(port, 'port', '端口必须在 0..65535 之间'),
      );
    }
    return _enqueueLifecycle(() async {
      if (_disposed) {
        throw StateError('McpHttpServer 已释放');
      }
      if (_server != null) return;
      _lastError = null;
      HttpServer server;
      try {
        server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          port,
          shared: false,
        );
      } on SocketException catch (error) {
        if (fallbackToEphemeralPort && port != 0) {
          try {
            server = await HttpServer.bind(
              InternetAddress.loopbackIPv4,
              0,
              shared: false,
            );
          } on SocketException catch (fallbackError) {
            _setLastError('无法绑定本机端口 $port 或随机端口：${fallbackError.message}');
            rethrow;
          }
        } else {
          _setLastError('无法绑定本机端口 $port：${error.message}');
          rethrow;
        }
      } on Object catch (error) {
        _setLastError('启动 MCP 服务失败：$error');
        rethrow;
      }
      if (_disposed) {
        await server.close(force: true);
        return;
      }
      _server = server;
      _boundPort = server.port;
      _lastError = null;
      _lastToolsSignature = _toolPermissionSignature();
      server.listen(
        (request) => unawaited(_handleRequest(request)),
        onError: (Object error, StackTrace stackTrace) {
          if (!_disposed) {
            _lastError = 'MCP 服务监听异常：$error';
            notifyListeners();
          }
        },
      );
      if (!_disposed) notifyListeners();
    });
  }

  /// 停止服务并终止所有会话、SSE 流与在途请求；重复调用安全。
  Future<void> stop() {
    return _enqueueLifecycle(_stopInternal);
  }

  /// 取消所有在途请求并清空映射；供宿主在服务不可用或接管时调用。
  void cancelAllInflight({String reason = 'cancelled'}) {
    final tokens = _inflight.values.toList(growable: false);
    _inflight.clear();
    for (final token in tokens) {
      token.cancel(reason);
    }
  }

  /// 取消指定作品以及尚未绑定作品会话的全部在途请求。
  void cancelInflightForProject(
    String projectId, {
    String reason = 'project unavailable',
  }) {
    final normalized = projectId.trim();
    if (normalized.isEmpty) return;
    final sessionIds = <String>{
      for (final session in _auth.sessions)
        if (session.boundProjectId == normalized ||
            session.boundProjectId == null)
          session.mcpSessionId,
    };
    final keys = _inflight.keys
        .where(
          (key) => sessionIds.any(
            (id) => key.startsWith('$id${String.fromCharCode(0)}'),
          ),
        )
        .toList(growable: false);
    for (final key in keys) {
      _inflight.remove(key)?.cancel(reason);
    }
  }

  Future<void> _stopInternal() async {
    final server = _server;
    _server = null;
    _boundPort = null;

    final connections = _sseBySession.values
        .expand((set) => set)
        .toList(growable: false);
    _sseBySession.clear();
    await Future.wait(connections.map((connection) => connection.close()));

    final inflight = _inflight.values.toList(growable: false);
    _inflight.clear();
    for (final token in inflight) {
      token.cancel('server stopping');
    }

    final sessions = _auth.sessions
        .where((session) => !session.revoked)
        .toList(growable: false);
    for (final session in sessions) {
      await _terminateSession(session);
    }

    if (server != null) {
      try {
        await server.close(force: true);
      } on Object {
        // 服务已关闭或端口已释放时忽略。
      }
    }
    if (!_disposed) {
      _lastToolsSignature = _toolPermissionSignature();
      notifyListeners();
    }
  }

  Future<T> _enqueueLifecycle<T>(Future<T> Function() action) {
    final previous = _lifecycleQueue;
    final completer = Completer<T>();
    _lifecycleQueue = previous.catchError((Object _) {}).then((_) async {
      try {
        completer.complete(await action());
      } on Object catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  void _setLastError(String? message) {
    _lastError = message;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _auth.removeListener(_handleAuthChanged);
    final connections = _sseBySession.values
        .expand((set) => set)
        .toList(growable: false);
    _sseBySession.clear();
    for (final connection in connections) {
      unawaited(connection.close());
    }
    final inflight = _inflight.values.toList(growable: false);
    _inflight.clear();
    for (final token in inflight) {
      token.cancel('server disposed');
    }
    final server = _server;
    _server = null;
    _boundPort = null;
    if (server != null) {
      unawaited(server.close(force: true));
    }
    super.dispose();
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      if (_disposed) {
        await _sendHttpError(
          request,
          HttpStatus.serviceUnavailable,
          'MCP 服务已停止',
        );
        return;
      }
      if (request.uri.path != kMcpEndpointPath) {
        await _sendHttpError(request, HttpStatus.notFound, '未找到 MCP 端点');
        return;
      }
      if (!_isAllowedHost(request.headers.value(HttpHeaders.hostHeader))) {
        await _sendHttpError(request, HttpStatus.forbidden, 'Host 校验未通过');
        return;
      }
      if (!_isAllowedOrigin(request.headers.value('origin'))) {
        await _sendHttpError(request, HttpStatus.forbidden, 'Origin 校验未通过');
        return;
      }
      final method = request.method.toUpperCase();
      if (method != 'POST' &&
          method != 'GET' &&
          method != 'DELETE' &&
          method != 'OPTIONS') {
        await _sendHttpError(
          request,
          HttpStatus.methodNotAllowed,
          '不支持的 HTTP 方法：$method',
          headers: const {'Allow': 'POST, GET, DELETE, OPTIONS'},
        );
        return;
      }
      switch (method) {
        case 'OPTIONS':
          request.response.statusCode = HttpStatus.noContent;
          request.response.headers.set('Allow', 'POST, GET, DELETE, OPTIONS');
          await request.response.close();
          return;
        case 'POST':
          await _handlePost(request);
          return;
        case 'GET':
          await _handleGet(request);
          return;
        case 'DELETE':
          await _handleDelete(request);
          return;
      }
    } on Object {
      // 客户端提前断开或响应已发送时，尽力返回 500 并吞掉二次异常。
      try {
        await _sendHttpError(
          request,
          HttpStatus.internalServerError,
          '服务器内部错误',
        );
      } on Object {
        // 连接已失效，无需继续处理。
      }
    }
  }

  bool _isAllowedHost(String? hostHeader) {
    if (hostHeader == null) return false;
    final host = hostHeader.trim().toLowerCase();
    if (host.isEmpty) return false;
    final colon = host.lastIndexOf(':');
    if (colon >= 0) {
      if (host.indexOf(':') != colon) return false;
      final portPart = host.substring(colon + 1);
      final parsedPort = int.tryParse(portPart);
      if (parsedPort == null || parsedPort < 1 || parsedPort > 65535) {
        return false;
      }
      if (_boundPort != null && parsedPort != _boundPort) {
        return false;
      }
      final hostname = host.substring(0, colon);
      return hostname == '127.0.0.1' || hostname == 'localhost';
    }
    return host == '127.0.0.1' || host == 'localhost';
  }

  bool _isAllowedOrigin(String? originHeader) {
    if (originHeader == null) return true;
    final trimmed = originHeader.trim();
    if (trimmed.isEmpty) return true;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return false;
    if (!uri.hasScheme || uri.scheme.toLowerCase() != 'http') return false;
    if (uri.userInfo.isNotEmpty) return false;
    if (uri.hasQuery || uri.hasFragment) return false;
    if (uri.path.isNotEmpty && uri.path != '/') return false;
    final host = uri.host.toLowerCase();
    return host == '127.0.0.1' || host == 'localhost';
  }

  Future<McpClientSession?> _requireSession(HttpRequest request) async {
    final sessionId = request.headers.value('mcp-session-id')?.trim() ?? '';
    if (sessionId.isEmpty) {
      await _sendHttpError(
        request,
        HttpStatus.badRequest,
        '缺少 Mcp-Session-Id 请求头',
      );
      return null;
    }
    final session = _auth.session(sessionId);
    if (session == null || session.revoked) {
      await _sendHttpError(request, HttpStatus.notFound, 'MCP 会话不存在或已终止');
      return null;
    }
    return session;
  }

  Future<void> _handleGet(HttpRequest request) async {
    final session = await _requireSession(request);
    if (session == null) return;
    final accept = (request.headers.value(HttpHeaders.acceptHeader) ?? '')
        .toLowerCase();
    if (!accept.contains('text/event-stream')) {
      await _sendHttpError(
        request,
        HttpStatus.methodNotAllowed,
        'GET /mcp 仅支持 Accept: text/event-stream',
        headers: const {'Allow': 'POST, DELETE, OPTIONS'},
      );
      return;
    }
    final response = request.response;
    response.statusCode = HttpStatus.ok;
    response.headers.set(
      HttpHeaders.contentTypeHeader,
      'text/event-stream; charset=utf-8',
    );
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    response.headers.set('Mcp-Session-Id', session.mcpSessionId);
    response.bufferOutput = false;
    final connection = _SseConnection(
      sessionId: session.mcpSessionId,
      response: response,
      keepAliveInterval: _sseKeepAliveInterval,
      onClosed: _removeSseConnection,
    );
    _sseBySession
        .putIfAbsent(session.mcpSessionId, () => <_SseConnection>{})
        .add(connection);
    connection.start();
    try {
      response.write(': connected\n\n');
      await response.flush();
      final current = _auth.session(session.mcpSessionId);
      if (current == null || current.revoked) {
        await connection.close();
      }
      await connection.done;
    } on Object {
      await connection.close();
    } finally {
      _removeSseConnection(connection);
    }
  }

  Future<void> _handleDelete(HttpRequest request) async {
    final session = await _requireSession(request);
    if (session == null) return;
    await _terminateSession(session);
    request.response.statusCode = HttpStatus.noContent;
    await request.response.close();
  }

  Future<void> _handlePost(HttpRequest request) async {
    final String body;
    try {
      body = await _readBody(request);
    } on _BodyTooLargeException {
      await _sendHttpError(
        request,
        HttpStatus.requestEntityTooLarge,
        '请求体超过大小上限 $_maxRequestBytes 字节',
      );
      return;
    } on _InvalidBodyException catch (error) {
      await _sendJsonRpcError(
        request,
        HttpStatus.badRequest,
        null,
        -32700,
        error.message,
      );
      return;
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      await _sendJsonRpcError(
        request,
        HttpStatus.badRequest,
        null,
        -32700,
        'JSON 解析失败',
      );
      return;
    }
    if (decoded is! Map) {
      await _sendJsonRpcError(
        request,
        HttpStatus.badRequest,
        null,
        -32600,
        '仅支持单条 JSON-RPC 2.0 请求对象',
      );
      return;
    }
    final message = Map<String, Object?>.from(decoded);
    final jsonrpc = message['jsonrpc'];
    final method = message['method'];
    if (jsonrpc != '2.0' || method is! String || method.isEmpty) {
      final candidateId = _normalizeRequestId(message['id']);
      await _sendJsonRpcError(
        request,
        HttpStatus.badRequest,
        candidateId,
        -32600,
        '无效的 JSON-RPC 2.0 请求',
      );
      return;
    }
    final hasId = message.containsKey('id');
    final rawId = message['id'];
    final id = _normalizeRequestId(rawId);
    if (hasId && rawId != null && id == null) {
      await _sendJsonRpcError(
        request,
        HttpStatus.badRequest,
        null,
        -32600,
        '无效的请求 ID',
      );
      return;
    }
    final paramsRaw = message['params'];
    if (paramsRaw != null && paramsRaw is! Map) {
      if (hasId) {
        await _sendJsonRpcError(
          request,
          HttpStatus.badRequest,
          id,
          -32602,
          'Invalid params: params 必须是对象',
        );
      } else {
        await _sendAccepted(request);
      }
      return;
    }
    final params = paramsRaw is Map
        ? Map<String, Object?>.from(paramsRaw)
        : <String, Object?>{};

    if (method == 'initialize') {
      if (!hasId) {
        await _sendJsonRpcError(
          request,
          HttpStatus.badRequest,
          null,
          -32600,
          'initialize 必须携带请求 ID',
        );
        return;
      }
      await _handleInitialize(request, id, params);
      return;
    }

    final protocolVersionHeader = request.headers
        .value('mcp-protocol-version')
        ?.trim();
    if (protocolVersionHeader != null &&
        protocolVersionHeader.isNotEmpty &&
        !kMcpSupportedProtocolVersions.contains(protocolVersionHeader)) {
      await _sendHttpError(
        request,
        HttpStatus.badRequest,
        '不支持的 MCP-Protocol-Version：$protocolVersionHeader',
      );
      return;
    }

    final sessionId = request.headers.value('mcp-session-id')?.trim() ?? '';
    if (sessionId.isEmpty) {
      await _sendHttpError(
        request,
        HttpStatus.badRequest,
        '缺少 Mcp-Session-Id 请求头',
      );
      return;
    }
    final session = _auth.session(sessionId);
    if (session == null || session.revoked) {
      await _sendHttpError(request, HttpStatus.notFound, 'MCP 会话不存在或已终止');
      return;
    }

    if (!hasId) {
      if (method == 'notifications/cancelled') {
        _handleCancelledNotification(sessionId, params);
      }
      _auth.touchSession(sessionId);
      await _sendAccepted(request);
      return;
    }

    final token = McpCancelToken();
    final inflightKey = _inflightKey(sessionId, id);
    _inflight[inflightKey]?.cancel('duplicate request id');
    _inflight[inflightKey] = token;
    _auth.touchSession(sessionId);
    try {
      final result = await _dispatchRequest(method, params, session, token);
      if (token.isCancelled) {
        await _sendJsonRpcError(
          request,
          HttpStatus.ok,
          id,
          -32800,
          token.cancelReason ?? 'Request cancelled',
        );
      } else {
        await _sendJsonRpcSuccess(request, id, result);
      }
    } on _McpRpcException catch (error) {
      await _sendJsonRpcError(
        request,
        HttpStatus.ok,
        id,
        error.code,
        error.message,
        data: error.data,
      );
    } on McpToolError catch (error) {
      if (token.isCancelled) {
        await _sendJsonRpcError(
          request,
          HttpStatus.ok,
          id,
          -32800,
          token.cancelReason ?? 'Request cancelled',
        );
      } else {
        await _sendJsonRpcError(
          request,
          HttpStatus.ok,
          id,
          -32603,
          error.message,
          data: error.toJson(),
        );
      }
    } on Object catch (error) {
      if (token.isCancelled) {
        await _sendJsonRpcError(
          request,
          HttpStatus.ok,
          id,
          -32800,
          token.cancelReason ?? 'Request cancelled',
        );
      } else {
        await _sendJsonRpcError(
          request,
          HttpStatus.ok,
          id,
          -32603,
          'Internal error: $error',
        );
      }
    } finally {
      if (identical(_inflight[inflightKey], token)) {
        _inflight.remove(inflightKey);
      }
    }
  }

  Future<String> _readBody(HttpRequest request) async {
    if (request.contentLength > _maxRequestBytes) {
      throw const _BodyTooLargeException();
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in request) {
      builder.add(chunk);
      if (builder.length > _maxRequestBytes) {
        throw const _BodyTooLargeException();
      }
    }
    try {
      return utf8.decode(builder.takeBytes());
    } on FormatException {
      throw const _InvalidBodyException('请求体不是有效的 UTF-8 文本');
    }
  }

  /// 协商 MCP 协议版本：受支持时原样回显客户端版本，否则回退到默认版本。
  String _negotiateProtocolVersion(Object? rawVersion) {
    if (rawVersion is String) {
      final candidate = rawVersion.trim();
      if (candidate.isNotEmpty &&
          kMcpSupportedProtocolVersions.contains(candidate)) {
        return candidate;
      }
    }
    return kMcpProtocolVersion;
  }

  Future<void> _handleInitialize(
    HttpRequest request,
    Object? id,
    Map<String, Object?> params,
  ) async {
    final clientInfoRaw = params['clientInfo'];
    var clientName = 'unknown';
    var clientVersion = '';
    if (clientInfoRaw is Map) {
      final rawName = clientInfoRaw['name'];
      if (rawName is String && rawName.trim().isNotEmpty) {
        clientName = rawName.trim();
      }
      final rawVersion = clientInfoRaw['version'];
      if (rawVersion is String) {
        clientVersion = rawVersion.trim();
      }
    }
    final negotiatedVersion = _negotiateProtocolVersion(
      params['protocolVersion'],
    );
    final session = _auth.registerSession(
      clientName: clientName,
      clientVersion: clientVersion,
      protocolVersion: negotiatedVersion,
    );
    final result = <String, Object?>{
      'protocolVersion': negotiatedVersion,
      'capabilities': <String, Object?>{
        'tools': <String, Object?>{'listChanged': true},
        'prompts': <String, Object?>{'listChanged': false},
      },
      'serverInfo': <String, Object?>{
        'name': kMcpServerName,
        'version': kMcpServerVersion,
      },
      'instructions': _adapter.serverInstructions,
    };
    await _sendJsonRpcSuccess(
      request,
      id,
      result,
      headers: {'Mcp-Session-Id': session.mcpSessionId},
    );
  }

  Future<Object?> _dispatchRequest(
    String method,
    Map<String, Object?> params,
    McpClientSession session,
    McpCancelToken token,
  ) async {
    switch (method) {
      case 'ping':
        return <String, Object?>{};
      case 'prompts/list':
        return _promptsListResult();
      case 'prompts/get':
        return _promptsGetResult(params);
      case 'tools/list':
        try {
          return <String, Object?>{'tools': _buildToolList(session)};
        } on McpToolError catch (error) {
          throw _McpRpcException(-32603, error.message, data: error.toJson());
        }
      case 'tools/call':
        return _handleToolsCall(session, params, token);
      default:
        throw _McpRpcException(-32601, 'Method not found: $method');
    }
  }

  Map<String, Object?> _promptsListResult() {
    return <String, Object?>{
      'prompts': <Map<String, Object?>>[
        {
          'name': kMcpStoryEditingPromptName,
          'description': '方舟档案室剧情创作规范与 MCP 工具使用说明',
          'arguments': const <Map<String, Object?>>[],
        },
      ],
    };
  }

  Map<String, Object?> _promptsGetResult(Map<String, Object?> params) {
    final name = params['name'];
    if (name is! String || name != kMcpStoryEditingPromptName) {
      throw _McpRpcException(-32602, '未知的 prompt：$name');
    }
    final arguments = params['arguments'];
    if (arguments != null && arguments is! Map) {
      throw const _McpRpcException(-32602, 'Invalid params: arguments 必须是对象');
    }
    return <String, Object?>{
      'description': '方舟档案室剧情创作规范',
      'messages': <Map<String, Object?>>[
        {
          'role': 'user',
          'content': <String, Object?>{
            'type': 'text',
            'text': _adapter.serverInstructions,
          },
        },
      ],
    };
  }

  List<Map<String, Object?>> _buildToolList(McpClientSession session) {
    final canWrite = _sessionEffectiveCanWrite(session);
    final hasLore = _adapter.hasLore;
    final byName = <String, Map<String, Object?>>{};
    void addDefinition(McpToolDefinition definition) {
      if (kMcpForbiddenTools.contains(definition.name)) return;
      byName.putIfAbsent(definition.name, definition.toJson);
    }

    for (final hostTool in _hostToolDefinitions) {
      if (hostTool.name == 'story_undo' && !canWrite) continue;
      addDefinition(hostTool);
    }
    final shared = _adapter.listSharedTools(
      canWrite: canWrite,
      hasLore: hasLore,
    );
    for (final definition in shared) {
      addDefinition(definition);
    }
    return byName.values.toList(growable: false);
  }

  bool _sessionEffectiveCanWrite(McpClientSession session) {
    final current = _auth.session(session.mcpSessionId) ?? session;
    if (!current.canWrite) return false;
    final bound = current.boundProjectId;
    if (bound != null && _auth.canSessionWrite(current, bound)) {
      return true;
    }
    return _auth.grants.any((grant) => grant.writable);
  }

  bool _sessionAllowImages(McpClientSession session) {
    final current = _auth.session(session.mcpSessionId) ?? session;
    return !current.revoked && current.allowImageReturn;
  }

  Future<Map<String, Object?>> _handleToolsCall(
    McpClientSession session,
    Map<String, Object?> params,
    McpCancelToken cancelToken,
  ) async {
    final nameRaw = params['name'];
    if (nameRaw is! String || nameRaw.trim().isEmpty) {
      throw const _McpRpcException(-32602, 'Invalid params: name 必须是非空字符串');
    }
    final toolName = nameRaw.trim();
    final argsRaw = params['arguments'];
    if (argsRaw != null && argsRaw is! Map) {
      throw const _McpRpcException(-32602, 'Invalid params: arguments 必须是对象');
    }
    final arguments = argsRaw is Map
        ? Map<String, Object?>.from(argsRaw)
        : <String, Object?>{};
    if (kMcpForbiddenTools.contains(toolName)) {
      throw _McpRpcException(-32602, 'Unknown tool: $toolName');
    }

    try {
      final result = await _executeToolCall(
        session,
        toolName,
        arguments,
        cancelToken,
      );
      cancelToken.ensureNotCancelled();
      return _encodeToolCallResult(
        result,
        allowImages: _sessionAllowImages(session),
      );
    } on _McpRpcException {
      rethrow;
    } on McpToolError catch (error) {
      if (cancelToken.isCancelled) {
        throw _McpRpcException(
          -32800,
          cancelToken.cancelReason ?? 'Request cancelled',
        );
      }
      return _encodeToolCallResult(_toolErrorResult(error), allowImages: false);
    } on Object catch (error) {
      if (cancelToken.isCancelled) {
        throw _McpRpcException(
          -32800,
          cancelToken.cancelReason ?? 'Request cancelled',
        );
      }
      return _encodeToolCallResult(
        _toolErrorResult(
          McpToolError(
            code: 'INTERNAL_ERROR',
            message: error.toString(),
            retryable: true,
          ),
        ),
        allowImages: false,
      );
    }
  }

  Future<McpToolCallResult> _executeToolCall(
    McpClientSession session,
    String toolName,
    Map<String, Object?> arguments,
    McpCancelToken cancelToken,
  ) async {
    switch (toolName) {
      case 'story_status':
        return _handleStoryStatus(session, cancelToken);
      case 'story_open':
        return _handleStoryOpen(session, arguments, cancelToken);
      case 'story_edit_session':
        return _handleStoryEditSession(session, arguments, cancelToken);
      case 'story_focus':
        return _handleStoryFocus(session, arguments, cancelToken);
      case 'story_undo':
        return _handleStoryUndo(session, arguments, cancelToken);
      case 'asset_import':
        return _handleAssetImport(session, arguments, cancelToken);
      case 'story_patch':
        return _handleSharedWriteTool(
          session,
          toolName,
          arguments,
          cancelToken,
        );
      default:
        return _handleSharedReadOrLoreTool(
          session,
          toolName,
          arguments,
          cancelToken,
        );
    }
  }

  Future<McpToolCallResult> _handleStoryStatus(
    McpClientSession session,
    McpCancelToken cancelToken,
  ) async {
    final current = _auth.session(session.mcpSessionId) ?? session;
    _auth.pruneExpiredEditSessions();
    final boundBefore = current.boundProjectId;
    if (boundBefore != null && boundBefore.isNotEmpty) {
      _touchActiveEditForSession(current, boundBefore);
    }
    final summaries = await _adapter.listProjects();
    cancelToken.ensureNotCancelled();
    final byId = <String, McpProjectSummary>{
      for (final summary in summaries) summary.id: summary,
    };
    final projects = <Map<String, Object?>>[];
    for (final grant in _auth.grants) {
      final summary = byId[grant.projectId];
      final isEditing = _isSessionEditingProject(current, grant.projectId);
      projects.add({
        'id': grant.projectId,
        'projectId': grant.projectId,
        'title': grant.projectTitle.isNotEmpty
            ? grant.projectTitle
            : (summary?.title ?? ''),
        'canWrite': _auth.canSessionWrite(current, grant.projectId),
        'isEditing': isEditing,
        'activeEdit': _activeEditSummaryForProject(grant.projectId),
        'granted': true,
        'isCurrentlyOpenInEditor':
            summary?.isCurrentlyOpenInEditor ??
            (current.boundProjectId == grant.projectId),
        'sceneCount': summary?.sceneCount,
        'beatCount': summary?.beatCount,
        'updatedAt': summary?.updatedAt.toIso8601String(),
      });
    }
    final boundId = current.boundProjectId;
    final isEditingBound =
        boundId != null && _isSessionEditingProject(current, boundId);
    final activeEdit = isEditingBound
        ? _auth
              .activeEditForSession(current.mcpSessionId, boundId)
              ?.toSummaryJson()
        : null;
    final payload = <String, Object?>{
      'running': isRunning,
      'server': {'name': kMcpServerName, 'version': kMcpServerVersion},
      'protocolVersion': current.protocolVersion.isEmpty
          ? kMcpProtocolVersion
          : current.protocolVersion,
      'endpointUrl': endpointUrl,
      'activeEditorProjectId': _adapter.activeEditorProjectId,
      'boundProjectId': boundId,
      'canWrite': boundId != null && _auth.canSessionWrite(current, boundId),
      'anyWritableProject': _sessionEffectiveCanWrite(current),
      'isEditing': isEditingBound,
      'activeEdit': activeEdit,
      'editIdleTimeoutSeconds': _auth.editIdleTimeout.inSeconds,
      'allowImageReturn': current.allowImageReturn,
      'writeCount': current.writeCount,
      'client': {'name': current.clientName, 'version': current.clientVersion},
      'session': current.toPublicJson(),
      'projects': projects,
    };
    return McpToolCallResult(payload: payload);
  }

  Future<McpToolCallResult> _handleStoryOpen(
    McpClientSession session,
    Map<String, Object?> arguments,
    McpCancelToken cancelToken,
  ) async {
    final explicit = _optionalProjectIdArgument(arguments);
    final projectId = _chooseProjectForOpen(session, explicit);
    final opened = await _openAndBindProject(
      session,
      projectId,
      cancelToken: cancelToken,
    );
    cancelToken.ensureNotCancelled();
    final current = _auth.session(session.mcpSessionId) ?? session;
    final sanitized = Map<String, Object?>.of(opened)
      ..remove('leaseToken')
      ..remove('workspaceSessionId');
    _touchActiveEditForSession(current, projectId);
    final isEditing = _isSessionEditingProject(current, projectId);
    final activeEdit = isEditing
        ? _auth
              .activeEditForSession(current.mcpSessionId, projectId)
              ?.toSummaryJson()
        : null;
    return McpToolCallResult(
      payload: <String, Object?>{
        ...sanitized,
        'projectId': projectId,
        'boundProjectId': projectId,
        'canWrite': _auth.canSessionWrite(current, projectId),
        'isEditing': isEditing,
        'activeEdit': activeEdit,
        'readOnly': !isEditing,
      },
    );
  }

  Future<McpToolCallResult> _handleStoryEditSession(
    McpClientSession session,
    Map<String, Object?> arguments,
    McpCancelToken cancelToken,
  ) async {
    final rawAction = arguments['action'];
    if (rawAction is! String || rawAction.trim().isEmpty) {
      throw const McpToolError(
        code: 'INVALID_ARGUMENT',
        message: 'story_edit_session 需要非空字符串参数 action（begin 或 end）',
        hint: '请传入 action="begin" 或 action="end"',
      );
    }
    final action = rawAction.trim().toLowerCase();
    if (action != 'begin' && action != 'end') {
      throw McpToolError(
        code: 'INVALID_ARGUMENT',
        message: '不支持的编辑回合操作：$rawAction',
        hint: 'action 只支持 begin 或 end',
      );
    }
    final projectId = await _resolveProjectForTool(
      session,
      arguments,
      cancelToken,
    );
    cancelToken.ensureNotCancelled();
    final current = _auth.session(session.mcpSessionId) ?? session;
    if (!current.canWrite || !_auth.isAuthorized(projectId)) {
      throw McpToolError(
        code: 'NOT_AUTHORIZED',
        message: '作品 $projectId 未获得 MCP 访问授权或会话已失效',
        hint: '请在方舟档案室的 MCP 面板中授权该作品后再试',
      );
    }
    _auth.pruneExpiredEditSessions();
    if (action == 'begin') {
      final editReason = _optionalStringArgument(arguments, 'reason') ?? '';
      return _beginEditSession(
        current,
        projectId,
        cancelToken,
        editReason: editReason,
      );
    }
    return _endEditSession(current, projectId, cancelToken);
  }

  Future<McpToolCallResult> _beginEditSession(
    McpClientSession session,
    String projectId,
    McpCancelToken cancelToken, {
    String editReason = '',
  }) async {
    final current = _auth.session(session.mcpSessionId) ?? session;
    _ensureBuiltinAgentNotRunning(projectId);
    cancelToken.ensureNotCancelled();
    final priorTermination = _auth.editTerminationFor(
      current.mcpSessionId,
      projectId,
    );
    final existing = _auth.activeEditForSession(
      current.mcpSessionId,
      projectId,
    );
    final alreadyActive =
        existing != null && !_auth.isEditSessionExpired(existing);
    final previousOther = _auth.activeEditOfSession(current.mcpSessionId);
    if (previousOther != null && previousOther.projectId != projectId) {
      try {
        await _adapter.endEditSession(
          projectId: previousOther.projectId,
          session: current,
          edit: previousOther,
        );
      } on Object {
        // 旧作品的编辑回合清理失败不应阻断开启新回合。
      }
      _auth.endEditSession(current.mcpSessionId, previousOther.projectId);
    }
    final otherProject = _auth.activeEditForProject(projectId);
    if (otherProject != null &&
        otherProject.sessionId != current.mcpSessionId) {
      if (_auth.isEditSessionExpired(otherProject)) {
        _auth.pruneExpiredEditSessions();
      } else {
        throw const McpToolError(
          code: 'WRITER_BUSY',
          message: '该作品正在由其他外部 MCP 会话编辑',
          hint: '请等待对方调用 story_edit_session(action="end") 或空闲超时后再试',
          retryable: true,
        );
      }
    }
    McpEditSession edit;
    try {
      edit = _auth.beginEditSession(
        mcpSessionId: current.mcpSessionId,
        projectId: projectId,
        editReason: editReason,
      );
    } on StateError catch (error) {
      throw McpToolError(
        code: 'WRITER_BUSY',
        message: error.message.toString(),
        hint: '请等待占用结束后再调用 story_edit_session(action="begin")',
        retryable: true,
      );
    }
    Map<String, Object?> opened;
    try {
      opened = await _adapter.beginEditSession(
        projectId: projectId,
        session: current,
        edit: edit,
      );
    } on Object {
      if (!alreadyActive) {
        _auth.endEditSession(current.mcpSessionId, projectId);
      }
      rethrow;
    }
    if (cancelToken.isCancelled ||
        _auth.activeEditForSession(current.mcpSessionId, projectId)?.editId !=
            edit.editId) {
      try {
        await _adapter.endEditSession(
          projectId: projectId,
          session: current,
          edit: edit,
        );
      } on Object {
        // 回合已作废，释放租约失败不改变中断结果。
      }
      _auth.endEditSession(current.mcpSessionId, projectId);
      if (_auth.editTerminationFor(current.mcpSessionId, projectId)?.kind ==
          McpEditTerminationKind.interrupted) {
        throw _editInterruptedError();
      }
      cancelToken.ensureNotCancelled();
    }
    final workspaceSessionId = opened['workspaceSessionId'];
    final leaseToken = opened['leaseToken'];
    if (workspaceSessionId is String || leaseToken is String) {
      _auth.bindSessionProject(
        current.mcpSessionId,
        projectId,
        workspaceSessionId: workspaceSessionId is String
            ? workspaceSessionId
            : null,
        leaseToken: leaseToken is String ? leaseToken : null,
      );
    }
    _touchActiveEditForSession(current, projectId);
    final reason = alreadyActive
        ? 'already_active'
        : switch (priorTermination?.kind) {
            McpEditTerminationKind.interrupted =>
              'restarted_after_interruption',
            McpEditTerminationKind.idleTimeout => 'restarted_after_timeout',
            null => null,
          };
    return McpToolCallResult(
      payload: <String, Object?>{
        'ok': true,
        'action': 'begin',
        'active': true,
        'editId': edit.editId,
        'projectId': projectId,
        'revision': opened['revision'] ?? 0,
        'alreadyActive': alreadyActive,
        'idleTimeoutSeconds': edit.idleTimeoutSeconds,
        'startedAt': edit.startedAt.toIso8601String(),
        'lastActivityAt': edit.lastActivityAt.toIso8601String(),
        'canWrite': true,
        'isEditing': true,
        'activeEdit': edit.toSummaryJson(),
        if (edit.editReason.isNotEmpty) 'editReason': edit.editReason,
        'reason': ?reason,
      },
    );
  }

  Future<McpToolCallResult> _endEditSession(
    McpClientSession session,
    String projectId,
    McpCancelToken cancelToken,
  ) async {
    final current = _auth.session(session.mcpSessionId) ?? session;
    final termination = _auth.editTerminationFor(
      current.mcpSessionId,
      projectId,
    );
    if (termination?.kind == McpEditTerminationKind.interrupted) {
      throw _editInterruptedError();
    }
    final edit = _auth.activeEditForSession(current.mcpSessionId, projectId);
    if (edit == null || _auth.isEditSessionExpired(edit)) {
      if (edit != null) _auth.pruneExpiredEditSessions();
      return McpToolCallResult(
        payload: <String, Object?>{
          'ok': true,
          'action': 'end',
          'active': false,
          'ended': false,
          'projectId': projectId,
          if (termination?.kind == McpEditTerminationKind.idleTimeout)
            'reason': 'idle_timeout',
        },
      );
    }
    Map<String, Object?> ended;
    try {
      ended = await _adapter.endEditSession(
        projectId: projectId,
        session: current,
        edit: edit,
      );
    } finally {
      _auth.endEditSession(current.mcpSessionId, projectId);
    }
    cancelToken.ensureNotCancelled();
    return McpToolCallResult(
      payload: <String, Object?>{
        'ok': true,
        'action': 'end',
        'active': false,
        'ended': true,
        'editId': edit.editId,
        'projectId': projectId,
        'writeCount': current.writeCount,
        if (ended['revision'] != null) 'revision': ended['revision'],
      },
    );
  }

  String _chooseProjectForOpen(
    McpClientSession session,
    String? explicitProjectId,
  ) {
    final current = _auth.session(session.mcpSessionId) ?? session;
    if (explicitProjectId != null) {
      if (!_auth.isAuthorized(explicitProjectId)) {
        throw McpToolError(
          code: 'NOT_AUTHORIZED',
          message: '作品 $explicitProjectId 未获得 MCP 访问授权',
          hint: '请在方舟档案室的 MCP 面板中授权该作品',
        );
      }
      return explicitProjectId;
    }
    final bound = current.boundProjectId;
    if (bound != null && bound.isNotEmpty && _auth.isAuthorized(bound)) {
      return bound;
    }
    final active = _adapter.activeEditorProjectId;
    if (active != null && active.isNotEmpty && _auth.isAuthorized(active)) {
      return active;
    }
    final grants = _auth.grants;
    if (grants.length == 1) return grants.first.projectId;
    if (grants.isEmpty) {
      throw const McpToolError(
        code: 'NOT_AUTHORIZED',
        message: '当前没有已授权给 MCP 的作品',
        hint: '请在方舟档案室的 MCP 面板中授权作品后再试',
      );
    }
    throw const McpToolError(
      code: 'INVALID_ARGUMENT',
      message: '存在多个已授权作品，请指定 projectId',
      hint: '可先调用 story_status 查看作品列表，再调用 story_open',
    );
  }

  Future<Map<String, Object?>> _openAndBindProject(
    McpClientSession session,
    String projectId, {
    McpCancelToken? cancelToken,
  }) async {
    cancelToken?.ensureNotCancelled();
    final current = _auth.session(session.mcpSessionId) ?? session;
    final previousProjectId = current.boundProjectId;
    if (previousProjectId != null &&
        previousProjectId.isNotEmpty &&
        previousProjectId != projectId) {
      final previousEdit = _auth.activeEditForSession(
        current.mcpSessionId,
        previousProjectId,
      );
      if (previousEdit != null) {
        try {
          await _adapter.endEditSession(
            projectId: previousProjectId,
            session: current,
            edit: previousEdit,
          );
        } on Object {
          // 结束旧作品编辑回合失败不阻断切换到新作品。
        }
        _auth.endEditSession(current.mcpSessionId, previousProjectId);
      }
      try {
        await _adapter.releaseProjectSession(
          projectId: previousProjectId,
          session: current,
        );
      } on Object {
        // 旧作品释放失败不阻断切换到新作品。
      }
      cancelToken?.ensureNotCancelled();
      current.workspaceSessionId = null;
      current.leaseToken = null;
    }
    final opened = await _adapter.openProjectSession(
      projectId: projectId,
      session: current,
      canWrite: false,
    );
    cancelToken?.ensureNotCancelled();
    final workspaceSessionId = opened['workspaceSessionId'];
    final leaseToken = opened['leaseToken'];
    _auth.bindSessionProject(
      current.mcpSessionId,
      projectId,
      workspaceSessionId: workspaceSessionId is String
          ? workspaceSessionId
          : null,
      leaseToken: leaseToken is String ? leaseToken : null,
    );
    return opened;
  }

  Future<McpToolCallResult> _handleStoryFocus(
    McpClientSession session,
    Map<String, Object?> arguments,
    McpCancelToken cancelToken,
  ) async {
    final sceneRef = _optionalStringArgument(arguments, 'sceneRef');
    final beatRef = _optionalStringArgument(arguments, 'beatRef');
    final commandRef = _optionalStringArgument(arguments, 'commandRef');
    final projectId = await _resolveProjectForTool(
      session,
      arguments,
      cancelToken,
    );
    cancelToken.ensureNotCancelled();
    final result = await _adapter.focusTarget(
      projectId: projectId,
      sceneRef: sceneRef,
      beatRef: beatRef,
      commandRef: commandRef,
    );
    cancelToken.ensureNotCancelled();
    return McpToolCallResult(payload: result);
  }

  Future<McpToolCallResult> _handleStoryUndo(
    McpClientSession session,
    Map<String, Object?> arguments,
    McpCancelToken cancelToken,
  ) async {
    final expectedBaseRevision = _optionalIntArgument(
      arguments,
      'expectedBaseRevision',
    );
    final projectId = await _resolveProjectForTool(
      session,
      arguments,
      cancelToken,
    );
    _ensureCanWrite(session, projectId);
    _ensureBuiltinAgentNotRunning(projectId);
    cancelToken.ensureNotCancelled();
    final result = await _adapter.undoLastBatch(
      projectId: projectId,
      session: session,
      expectedBaseRevision: expectedBaseRevision,
    );
    cancelToken.ensureNotCancelled();
    if (!result.isError) {
      _auth.recordSessionWrite(session.mcpSessionId);
    }
    return result;
  }

  Future<McpToolCallResult> _handleAssetImport(
    McpClientSession session,
    Map<String, Object?> arguments,
    McpCancelToken cancelToken,
  ) async {
    final rawFilePath = arguments['filePath'];
    if (rawFilePath is! String || rawFilePath.trim().isEmpty) {
      throw const McpToolError(
        code: 'INVALID_ARGUMENT',
        message: 'asset_import 需要非空字符串参数 filePath',
      );
    }
    final projectId = await _resolveProjectForTool(
      session,
      arguments,
      cancelToken,
    );
    _ensureCanWrite(session, projectId);
    _ensureBuiltinAgentNotRunning(projectId);
    cancelToken.ensureNotCancelled();

    final rawDisplayName = arguments['displayName'] ?? arguments['name'];
    String? displayName;
    if (rawDisplayName != null) {
      if (rawDisplayName is! String) {
        throw const McpToolError(
          code: 'INVALID_ARGUMENT',
          message: 'displayName 必须是字符串',
        );
      }
      final trimmed = rawDisplayName.trim();
      if (trimmed.isNotEmpty) displayName = trimmed;
    }

    final verifiedFile = _auth.validateImportFilePath(rawFilePath);
    cancelToken.ensureNotCancelled();
    final result = await _adapter.importAuthorizedFile(
      projectId: projectId,
      session: session,
      verifiedFile: verifiedFile,
      displayName: displayName,
    );
    cancelToken.ensureNotCancelled();
    if (!result.isError) {
      _auth.recordSessionWrite(session.mcpSessionId);
    }
    return result;
  }

  Future<McpToolCallResult> _handleSharedWriteTool(
    McpClientSession session,
    String toolName,
    Map<String, Object?> arguments,
    McpCancelToken cancelToken,
  ) async {
    final projectId = await _resolveProjectForTool(
      session,
      arguments,
      cancelToken,
    );
    _ensureCanWrite(session, projectId);
    _ensureBuiltinAgentNotRunning(projectId);
    cancelToken.ensureNotCancelled();
    final forwardedArguments = Map<String, Object?>.of(arguments)
      ..remove('projectId');
    final result = await _adapter.executeSharedTool(
      projectId: projectId,
      session: session,
      toolName: toolName,
      arguments: forwardedArguments,
      allowImages: _sessionAllowImages(session),
      cancelToken: cancelToken,
    );
    cancelToken.ensureNotCancelled();
    if (!result.isError && !_isDryRun(arguments, result)) {
      _auth.recordSessionWrite(session.mcpSessionId);
    }
    return result;
  }

  Future<McpToolCallResult> _handleSharedReadOrLoreTool(
    McpClientSession session,
    String toolName,
    Map<String, Object?> arguments,
    McpCancelToken cancelToken,
  ) async {
    final current = _auth.session(session.mcpSessionId) ?? session;
    final isLoreTool = toolName == 'lore_search' || toolName == 'lore_read';
    final hasProjectId =
        arguments.containsKey('projectId') && arguments['projectId'] != null;
    if (isLoreTool && current.boundProjectId == null && !hasProjectId) {
      final result = await _adapter.executeGlobalLoreTool(
        toolName: toolName,
        arguments: arguments,
        cancelToken: cancelToken,
      );
      cancelToken.ensureNotCancelled();
      return result;
    }
    final projectId = await _resolveProjectForTool(
      session,
      arguments,
      cancelToken,
    );
    cancelToken.ensureNotCancelled();
    final forwardedArguments = Map<String, Object?>.of(arguments)
      ..remove('projectId');
    final result = await _adapter.executeSharedTool(
      projectId: projectId,
      session: current,
      toolName: toolName,
      arguments: forwardedArguments,
      allowImages: _sessionAllowImages(session),
      cancelToken: cancelToken,
    );
    cancelToken.ensureNotCancelled();
    return result;
  }

  Future<String> _resolveProjectForTool(
    McpClientSession session,
    Map<String, Object?> arguments,
    McpCancelToken cancelToken,
  ) async {
    final explicit = _optionalProjectIdArgument(arguments);
    final current = _auth.session(session.mcpSessionId) ?? session;
    if (explicit != null) {
      if (!_auth.isAuthorized(explicit)) {
        throw McpToolError(
          code: 'NOT_AUTHORIZED',
          message: '作品 $explicit 未获得 MCP 访问授权',
          hint: '请在方舟档案室的 MCP 面板中授权该作品',
        );
      }
      if (current.boundProjectId != explicit) {
        await _openAndBindProject(current, explicit, cancelToken: cancelToken);
        cancelToken.ensureNotCancelled();
      }
      _touchActiveEditForSession(current, explicit);
      return explicit;
    }
    final bound = current.boundProjectId;
    if (bound != null && bound.isNotEmpty) {
      if (_auth.isAuthorized(bound)) {
        _touchActiveEditForSession(current, bound);
        return bound;
      }
      _auth.clearSessionBinding(current.mcpSessionId);
    }
    final active = _adapter.activeEditorProjectId;
    if (active != null && active.isNotEmpty && _auth.isAuthorized(active)) {
      await _openAndBindProject(current, active, cancelToken: cancelToken);
      cancelToken.ensureNotCancelled();
      _touchActiveEditForSession(current, active);
      return active;
    }
    final grants = _auth.grants;
    if (grants.length == 1) {
      final onlyProjectId = grants.first.projectId;
      await _openAndBindProject(
        current,
        onlyProjectId,
        cancelToken: cancelToken,
      );
      cancelToken.ensureNotCancelled();
      _touchActiveEditForSession(current, onlyProjectId);
      return onlyProjectId;
    }
    if (grants.isEmpty) {
      throw const McpToolError(
        code: 'NOT_AUTHORIZED',
        message: '当前没有已授权给 MCP 的作品',
        hint: '请在方舟档案室的 MCP 面板中授权作品后再试',
      );
    }
    throw const McpToolError(
      code: 'INVALID_ARGUMENT',
      message: '存在多个已授权作品，无法自动确定目标作品',
      hint: '请传入 projectId，或先调用 story_open 绑定作品',
    );
  }

  McpToolError _editRequiredError() => const McpToolError(
    code: 'EDIT_SESSION_REQUIRED',
    message: kMcpEditRequiredMessage,
    hint: '请先调用 story_edit_session(action="begin") 开启编辑回合，完成后再调用 story_edit_session(action="end") 结束',
  );

  McpToolError _editTimeoutError() => const McpToolError(
    code: 'EDIT_SESSION_TIMEOUT',
    message: kMcpEditTimeoutMessage,
    hint: '请重新调用 story_edit_session(action="begin") 开启新回合后再写入',
    retryable: true,
  );

  McpToolError _editInterruptedError() => const McpToolError(
    code: 'EDIT_INTERRUPTED',
    message: kMcpEditInterruptedMessage,
    hint: kMcpEditInterruptedHint,
    retryable: false,
  );

  void _ensureCanWrite(McpClientSession session, String projectId) {
    final current = _auth.session(session.mcpSessionId) ?? session;
    if (!current.canWrite || !_auth.isAuthorized(projectId)) {
      throw McpToolError(
        code: 'NOT_AUTHORIZED',
        message: '作品 $projectId 未获得 MCP 访问授权或会话已失效',
        hint: '请在方舟档案室的 MCP 面板中授权该作品后再试',
      );
    }
    _auth.pruneExpiredEditSessions();
    final termination = _auth.editTerminationFor(
      current.mcpSessionId,
      projectId,
    );
    if (termination?.kind == McpEditTerminationKind.interrupted) {
      throw _editInterruptedError();
    }
    if (termination?.kind == McpEditTerminationKind.idleTimeout) {
      throw _editTimeoutError();
    }
    final edit = _auth.activeEditForSession(current.mcpSessionId, projectId);
    if (edit == null) {
      throw _editRequiredError();
    }
    if (_auth.isEditSessionExpired(edit)) {
      _auth.pruneExpiredEditSessions();
      throw _editTimeoutError();
    }
    _auth.touchActiveEditForSession(current.mcpSessionId, projectId);
  }

  void _touchActiveEditForSession(McpClientSession session, String projectId) {
    _auth.touchActiveEditForSession(session.mcpSessionId, projectId);
  }

  Map<String, Object?>? _activeEditSummaryForProject(String projectId) {
    final edit = _auth.activeEditForProject(projectId);
    if (edit == null || _auth.isEditSessionExpired(edit)) return null;
    return edit.toSummaryJson();
  }

  bool _isSessionEditingProject(McpClientSession session, String projectId) {
    final current = _auth.session(session.mcpSessionId) ?? session;
    return _auth.isSessionEditingProject(current.mcpSessionId, projectId);
  }

  void _ensureBuiltinAgentNotRunning(String projectId) {
    if (_adapter.isBuiltinAgentRunning(projectId)) {
      throw const McpToolError(
        code: 'WRITER_BUSY',
        message: '内置剧情助手正在运行，外部 MCP 写入暂不可用',
        hint: '请等待内置剧情助手完成或由用户停止后重试',
        retryable: true,
      );
    }
  }

  McpToolCallResult _toolErrorResult(McpToolError error) {
    final payload = error.toJson();
    return McpToolCallResult(
      payload: payload,
      text: jsonEncode(payload),
      isError: true,
    );
  }

  Map<String, Object?> _encodeToolCallResult(
    McpToolCallResult result, {
    required bool allowImages,
  }) {
    final content = <Map<String, Object?>>[];
    final text = result.text;
    content.add({
      'type': 'text',
      'text': text != null && text.isNotEmpty
          ? text
          : jsonEncode(result.payload),
    });
    if (allowImages) {
      for (final image in result.images) {
        content.add({
          'type': 'image',
          'data': base64Encode(image.bytes),
          'mimeType': image.mimeType,
        });
      }
    }
    return <String, Object?>{
      'content': content,
      if (result.isError) 'isError': true,
    };
  }

  bool _isDryRun(Map<String, Object?> arguments, McpToolCallResult result) {
    if (arguments['dryRun'] == true) return true;
    if (result.payload['dryRun'] == true) return true;
    if (result.payload['applied'] == false) return true;
    return false;
  }

  String? _optionalProjectIdArgument(Map<String, Object?> arguments) {
    if (!arguments.containsKey('projectId') || arguments['projectId'] == null) {
      return null;
    }
    final raw = arguments['projectId'];
    if (raw is! String) {
      throw const McpToolError(
        code: 'INVALID_ARGUMENT',
        message: 'projectId 必须是字符串',
      );
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const McpToolError(
        code: 'INVALID_ARGUMENT',
        message: 'projectId 不能为空',
      );
    }
    return trimmed;
  }

  String? _optionalStringArgument(Map<String, Object?> arguments, String key) {
    final raw = arguments[key];
    if (raw == null) return null;
    if (raw is! String) {
      throw McpToolError(code: 'INVALID_ARGUMENT', message: '参数 $key 必须是字符串');
    }
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  int? _optionalIntArgument(Map<String, Object?> arguments, String key) {
    final raw = arguments[key];
    if (raw == null) return null;
    if (raw is! int || raw < 0) {
      throw McpToolError(code: 'INVALID_ARGUMENT', message: '参数 $key 必须是非负整数');
    }
    return raw;
  }

  void _handleCancelledNotification(
    String sessionId,
    Map<String, Object?> params,
  ) {
    final requestId = params['requestId'];
    if (requestId is! String && requestId is! num) return;
    final key = _inflightKey(sessionId, requestId);
    final token = _inflight.remove(key);
    if (token == null) return;
    final reason = params['reason'];
    token.cancel(
      reason is String && reason.trim().isNotEmpty
          ? reason.trim()
          : 'request cancelled',
    );
  }

  String _inflightKey(String sessionId, Object? id) =>
      '$sessionId\u0000${jsonEncode(id)}';

  Object? _normalizeRequestId(Object? rawId) {
    if (rawId == null) return null;
    if (rawId is String || rawId is num) return rawId;
    return null;
  }

  Future<void> _terminateSession(McpClientSession session) async {
    final id = session.mcpSessionId;
    final firstTime = _closedSessionIds.add(id);
    _cancelInflightForSession(id);
    await _closeSseForSession(id);
    if (!firstTime) {
      _auth.revokeSession(id);
      return;
    }
    final boundProjectId = session.boundProjectId;
    if (boundProjectId != null) {
      try {
        await _adapter.releaseProjectSession(
          projectId: boundProjectId,
          session: session,
        );
      } on Object {
        // 释放失败不应阻止会话终止。
      }
    }
    _auth.revokeSession(id);
  }

  /// 取消指定会话在途的所有 MCP 请求；供宿主停止并接管或会话清理时调用。
  void cancelInflightForSession(
    String sessionId, {
    String reason = 'session terminated',
  }) {
    final prefix = '$sessionId\u0000';
    final keys = _inflight.keys
        .where((key) => key.startsWith(prefix))
        .toList(growable: false);
    for (final key in keys) {
      _inflight.remove(key)?.cancel(reason);
    }
  }

  void _cancelInflightForSession(String sessionId) {
    cancelInflightForSession(sessionId);
  }

  Future<void> _closeSseForSession(String sessionId) async {
    final connections = _sseBySession.remove(sessionId);
    if (connections == null) return;
    await Future.wait(connections.map((connection) => connection.close()));
  }

  void _removeSseConnection(_SseConnection connection) {
    final connections = _sseBySession[connection.sessionId];
    if (connections == null) return;
    connections.remove(connection);
    if (connections.isEmpty) {
      _sseBySession.remove(connection.sessionId);
    }
  }

  void _handleAuthChanged() {
    if (_disposed) return;
    for (final session in _auth.sessions) {
      if (session.revoked && _closedSessionIds.add(session.mcpSessionId)) {
        unawaited(_handleExternallyRevokedSession(session));
      }
    }
    final signature = _toolPermissionSignature();
    final previous = _lastToolsSignature;
    _lastToolsSignature = signature;
    if (previous != null && previous != signature) {
      _broadcastToolsListChanged();
    }
  }

  Future<void> _handleExternallyRevokedSession(McpClientSession session) async {
    final id = session.mcpSessionId;
    _cancelInflightForSession(id);
    await _closeSseForSession(id);
    final boundProjectId = session.boundProjectId;
    if (boundProjectId == null) return;
    try {
      await _adapter.releaseProjectSession(
        projectId: boundProjectId,
        session: session,
      );
    } on Object {
      // 会话已吊销，释放失败不影响后续清理。
    }
  }

  String _toolPermissionSignature() {
    final grants = _auth.grants
        .map((grant) => '${grant.projectId}:${grant.writable}')
        .join(',');
    return '$grants|${_safeHasLore()}';
  }

  bool _safeHasLore() {
    try {
      return _adapter.hasLore;
    } on Object {
      return false;
    }
  }

  void _broadcastToolsListChanged() {
    final message = <String, Object?>{
      'jsonrpc': '2.0',
      'method': 'notifications/tools/list_changed',
    };
    for (final connections in _sseBySession.values.toList(growable: false)) {
      for (final connection in connections.toList(growable: false)) {
        unawaited(connection.sendJsonRpc(message));
      }
    }
  }

  Future<void> _sendAccepted(HttpRequest request) async {
    request.response.statusCode = HttpStatus.accepted;
    await request.response.close();
  }

  Future<void> _sendJson(
    HttpRequest request,
    int status,
    Map<String, Object?> body, {
    Map<String, String>? headers,
  }) async {
    final response = request.response;
    response.statusCode = status;
    response.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/json; charset=utf-8',
    );
    headers?.forEach(response.headers.set);
    response.write(jsonEncode(body));
    await response.close();
  }

  Future<void> _sendJsonRpcSuccess(
    HttpRequest request,
    Object? id,
    Object? result, {
    Map<String, String>? headers,
  }) {
    return _sendJson(request, HttpStatus.ok, <String, Object?>{
      'jsonrpc': '2.0',
      'id': id,
      'result': result,
    }, headers: headers);
  }

  Future<void> _sendJsonRpcError(
    HttpRequest request,
    int httpStatus,
    Object? id,
    int code,
    String message, {
    Object? data,
  }) {
    return _sendJson(request, httpStatus, <String, Object?>{
      'jsonrpc': '2.0',
      'id': id,
      'error': <String, Object?>{
        'code': code,
        'message': message,
        'data': ?data,
      },
    });
  }

  Future<void> _sendHttpError(
    HttpRequest request,
    int status,
    String message, {
    Map<String, String>? headers,
  }) async {
    final response = request.response;
    response.statusCode = status;
    response.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/json; charset=utf-8',
    );
    headers?.forEach(response.headers.set);
    response.write(
      jsonEncode(<String, Object?>{
        'error': _httpReason(status),
        'status': status,
        'message': message,
      }),
    );
    await response.close();
  }

  static String _httpReason(int status) {
    switch (status) {
      case HttpStatus.badRequest:
        return 'bad_request';
      case HttpStatus.unauthorized:
        return 'unauthorized';
      case HttpStatus.forbidden:
        return 'forbidden';
      case HttpStatus.notFound:
        return 'not_found';
      case HttpStatus.methodNotAllowed:
        return 'method_not_allowed';
      case HttpStatus.requestEntityTooLarge:
        return 'payload_too_large';
      case HttpStatus.internalServerError:
        return 'internal_error';
      case HttpStatus.serviceUnavailable:
        return 'service_unavailable';
      default:
        return 'http_error';
    }
  }
}

class _McpRpcException implements Exception {
  const _McpRpcException(this.code, this.message, {this.data});

  final int code;
  final String message;
  final Object? data;
}

class _BodyTooLargeException implements Exception {
  const _BodyTooLargeException();
}

class _InvalidBodyException implements Exception {
  const _InvalidBodyException(this.message);

  final String message;
}

class _SseConnection {
  _SseConnection({
    required this.sessionId,
    required this.response,
    required this.keepAliveInterval,
    required this.onClosed,
  });

  final String sessionId;
  final HttpResponse response;
  final Duration keepAliveInterval;
  final void Function(_SseConnection connection) onClosed;

  final Completer<void> _done = Completer<void>();
  Timer? _keepAliveTimer;
  bool _closed = false;

  Future<void> get done => _done.future;

  void start() {
    _keepAliveTimer = Timer.periodic(keepAliveInterval, (_) {
      if (_closed) return;
      unawaited(_sendKeepAlive());
    });
    unawaited(
      response.done
          .then<void>((_) {}, onError: (Object _, StackTrace _) {})
          .whenComplete(() {
            if (!_closed) {
              unawaited(close(closeResponse: false));
            } else {
              _completeDone();
            }
          }),
    );
  }

  Future<void> _sendKeepAlive() async {
    if (_closed) return;
    try {
      response.write(': keepalive\n\n');
      await response.flush();
    } on Object {
      await close();
    }
  }

  Future<void> sendJsonRpc(Map<String, Object?> message) async {
    if (_closed) return;
    try {
      response.write('event: message\ndata: ${jsonEncode(message)}\n\n');
      await response.flush();
    } on Object {
      await close();
    }
  }

  Future<void> close({bool closeResponse = true}) async {
    if (_closed) {
      await done;
      return;
    }
    _closed = true;
    _keepAliveTimer?.cancel();
    _keepAliveTimer = null;
    onClosed(this);
    if (closeResponse) {
      try {
        await response.close();
      } on Object {
        // 客户端已先行断开时关闭响应可能抛错，忽略即可。
      }
    }
    _completeDone();
  }

  void _completeDone() {
    if (!_done.isCompleted) _done.complete();
  }
}

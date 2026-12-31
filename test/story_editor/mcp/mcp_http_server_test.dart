import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/mcp/mcp_auth.dart';
import 'package:arknights_story_player/story_editor/mcp/mcp_host_adapter.dart';
import 'package:arknights_story_player/story_editor/mcp/mcp_http_server.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeHostAdapter implements McpHostAdapter {
  @override
  String get serverInstructions => '方舟档案室测试创作规范';

  List<McpProjectSummary> projects = [
    McpProjectSummary(
      id: 'p1',
      title: '作品一',
      updatedAt: DateTime.utc(2026, 1, 2, 3, 4, 5),
      sceneCount: 2,
      beatCount: 5,
    ),
  ];

  @override
  String? activeEditorProjectId;

  @override
  bool hasLore = true;

  final Set<String> builtinRunning = <String>{};

  bool? lastListCanWrite;
  bool? lastListHasLore;
  String? lastExecuteProjectId;
  String? lastExecuteToolName;
  Map<String, Object?>? lastExecuteArguments;
  bool? lastExecuteAllowImages;
  McpClientSession? lastExecuteSession;
  McpCancelToken? lastCancelToken;
  bool? lastOpenCanWrite;
  final List<String> calls = <String>[];
  final List<Map<String, Object?>> executedCalls = <Map<String, Object?>>[];
  Completer<void>? slowStarted;
  int slowProbeStarted = 0;
  int globalSlowStarted = 0;
  final Map<String, McpCancelToken> lastTokensBySession = {};
  McpCancelToken? lastGlobalCancelToken;
  Map<String, Object?>? lastFocus;
  String? lastImportPath;
  String? lastImportDisplayName;
  int? lastImportProjectId;
  String? lastUndoProjectId;
  int? lastUndoBaseRevision;

  McpToolDefinition _definition(String name) => McpToolDefinition(
    name: name,
    description: '测试工具 $name',
    inputSchema: const <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{},
      'additionalProperties': true,
    },
  );

  @override
  List<McpToolDefinition> listSharedTools({
    required bool canWrite,
    required bool hasLore,
  }) {
    lastListCanWrite = canWrite;
    lastListHasLore = hasLore;
    return [
      _definition('story_read'),
      _definition('story_patch'),
      _definition('lore_search'),
      _definition('lore_read'),
      _definition('asset_search'),
      _definition('slow_probe'),
      _definition('image_tool'),
      if (!canWrite) _definition('readonly_probe'),
      _definition('image_propose'),
      _definition('attachment_usage_propose'),
    ];
  }

  @override
  Future<List<McpProjectSummary>> listProjects() async => projects;

  @override
  bool isBuiltinAgentRunning(String projectId) =>
      builtinRunning.contains(projectId);

  @override
  Future<McpToolCallResult> executeSharedTool({
    required String projectId,
    required McpClientSession session,
    required String toolName,
    required Map<String, Object?> arguments,
    required bool allowImages,
    required McpCancelToken cancelToken,
  }) async {
    calls.add('shared:$toolName');
    lastExecuteProjectId = projectId;
    lastExecuteToolName = toolName;
    lastExecuteArguments = Map<String, Object?>.of(arguments);
    lastExecuteAllowImages = allowImages;
    lastExecuteSession = session;
    lastCancelToken = cancelToken;
    lastTokensBySession[session.mcpSessionId] = cancelToken;
    executedCalls.add({
      'projectId': projectId,
      'sessionId': session.mcpSessionId,
      'toolName': toolName,
      'arguments': Map<String, Object?>.of(arguments),
      'allowImages': allowImages,
    });

    if (toolName == 'slow_probe') {
      slowProbeStarted++;
      final started = slowStarted;
      if (started != null && !started.isCompleted) started.complete();
      await cancelToken.whenCancelled;
      return const McpToolCallResult(payload: {'cancelled': true});
    }

    if (toolName == 'image_tool') {
      return McpToolCallResult(
        payload: const {'ok': true},
        text: '图文结果',
        images: [
          McpImageContent(
            bytes: Uint8List.fromList([1, 2, 3]),
            mimeType: 'image/png',
            label: '预览图',
          ),
        ],
      );
    }

    return McpToolCallResult(
      payload: {
        'projectId': projectId,
        'toolName': toolName,
        'arguments': Map<String, Object?>.of(arguments),
        'applied': true,
      },
    );
  }

  @override
  Future<McpToolCallResult> executeGlobalLoreTool({
    required String toolName,
    required Map<String, Object?> arguments,
    required McpCancelToken cancelToken,
  }) async {
    calls.add('global:$toolName');
    lastExecuteToolName = toolName;
    lastExecuteArguments = Map<String, Object?>.of(arguments);
    lastCancelToken = cancelToken;
    lastGlobalCancelToken = cancelToken;
    if (arguments['slow'] == true) {
      globalSlowStarted++;
      await cancelToken.whenCancelled;
      return const McpToolCallResult(payload: {'cancelled': true});
    }
    return McpToolCallResult(
      payload: {
        'globalLore': true,
        'toolName': toolName,
        'arguments': Map<String, Object?>.of(arguments),
      },
    );
  }

  @override
  Future<Map<String, Object?>> openProjectSession({
    required String projectId,
    required McpClientSession session,
    required bool canWrite,
  }) async {
    calls.add('open:$projectId');
    lastOpenCanWrite = canWrite;
    return <String, Object?>{
      'revision': 12,
      'workspaceSessionId': 'workspace-$projectId',
      'leaseToken': 'lease-${session.mcpSessionId}-$projectId',
      'summary': <String, Object?>{
        'id': projectId,
        'title': 'Project $projectId',
      },
    };
  }

  @override
  Future<void> releaseProjectSession({
    required String projectId,
    required McpClientSession session,
  }) async {
    calls.add('release:$projectId');
  }

  @override
  Future<Map<String, Object?>> beginEditSession({
    required String projectId,
    required McpClientSession session,
    required McpEditSession edit,
  }) async {
    calls.add('begin:$projectId');
    return <String, Object?>{'revision': 12};
  }

  @override
  Future<Map<String, Object?>> endEditSession({
    required String projectId,
    required McpClientSession session,
    required McpEditSession edit,
  }) async {
    calls.add('end:$projectId');
    return <String, Object?>{'revision': 12};
  }

  @override
  Future<McpToolCallResult> importAuthorizedFile({
    required String projectId,
    required McpClientSession session,
    required File verifiedFile,
    String? displayName,
  }) async {
    calls.add('import:$projectId');
    lastImportPath = verifiedFile.path;
    lastImportDisplayName = displayName;
    lastImportProjectId = int.tryParse(projectId.replaceFirst('p', ''));
    return McpToolCallResult(
      payload: {
        'imported': true,
        'path': verifiedFile.path,
        'displayName': displayName,
      },
    );
  }

  @override
  Future<McpToolCallResult> undoLastBatch({
    required String projectId,
    required McpClientSession session,
    int? expectedBaseRevision,
  }) async {
    calls.add('undo:$projectId');
    lastUndoProjectId = projectId;
    lastUndoBaseRevision = expectedBaseRevision;
    return McpToolCallResult(
      payload: {'undone': true, 'expectedBaseRevision': expectedBaseRevision},
    );
  }

  @override
  Future<Map<String, Object?>> focusTarget({
    required String projectId,
    String? sceneRef,
    String? beatRef,
    String? commandRef,
  }) async {
    calls.add('focus:$projectId');
    lastFocus = {
      'projectId': projectId,
      'sceneRef': sceneRef,
      'beatRef': beatRef,
      'commandRef': commandRef,
    };
    return <String, Object?>{
      'focused': true,
      'projectId': projectId,
      'sceneRef': sceneRef,
      'beatRef': beatRef,
      'commandRef': commandRef,
    };
  }
}

class _Response {
  _Response(this.status, this.headers, this.body);

  final int status;
  final Map<String, String> headers;
  final String body;

  Map<String, Object?> get json =>
      (jsonDecode(body) as Map).cast<String, Object?>();

  Map<String, Object?>? get error {
    final raw = json['error'];
    return raw is Map ? raw.cast<String, Object?>() : null;
  }
}

class _TestClient {
  _TestClient(this.port);

  final int port;
  final HttpClient _http = HttpClient();
  Uri get baseUri => Uri.parse('http://127.0.0.1:$port/');
  Uri get endpointUri => Uri.parse('http://127.0.0.1:$port/mcp');

  Future<_Response> send(
    String method, {
    String path = '/mcp',
    Map<String, String>? headers,
    Object? body,
    String? rawBody,
    String? origin,
  }) async {
    final request = await _http.openUrl(method, baseUri.resolve(path));
    headers?.forEach(request.headers.set);
    if (origin != null) {
      request.headers.set('origin', origin);
    }
    if (body != null || rawBody != null) {
      request.headers.contentType = ContentType.json;
      final bytes = utf8.encode(rawBody ?? jsonEncode(body));
      request.contentLength = bytes.length;
      request.add(bytes);
    }
    final response = await request.close();
    final text = await utf8.decoder.bind(response).join();
    final responseHeaders = <String, String>{};
    response.headers.forEach((name, values) {
      responseHeaders[name.toLowerCase()] = values.join(',');
    });
    return _Response(response.statusCode, responseHeaders, text);
  }

  Future<_Response> postRpc({
    String? sessionId,
    required Map<String, Object?> body,
  }) {
    return send(
      'POST',
      headers: {
        if (sessionId != null && sessionId.isNotEmpty)
          'mcp-session-id': sessionId,
      },
      body: body,
    );
  }

  void close() => _http.close(force: true);
}

class _McpSession {
  _McpSession(this.client, this.sessionId);

  final _TestClient client;
  final String sessionId;
  int _nextId = 100;

  Future<_Response> raw(
    String method, [
    Map<String, Object?> params = const <String, Object?>{},
    int? requestId,
  ]) {
    return client.postRpc(
      sessionId: sessionId,
      body: {
        'jsonrpc': '2.0',
        'id': requestId ?? _nextId++,
        'method': method,
        'params': params,
      },
    );
  }

  Future<_Response> notify(
    String method, [
    Map<String, Object?> params = const <String, Object?>{},
  ]) {
    return client.postRpc(
      sessionId: sessionId,
      body: {'jsonrpc': '2.0', 'method': method, 'params': params},
    );
  }

  Future<Map<String, Object?>> request(
    String method, [
    Map<String, Object?> params = const <String, Object?>{},
  ]) async {
    final response = await raw(method, params);
    expect(response.status, 200, reason: response.body);
    final payload = response.json;
    expect(payload['error'], isNull, reason: '${payload['error']}');
    return (payload['result'] as Map).cast<String, Object?>();
  }

  Future<_Response> callToolResponse(
    String name, [
    Map<String, Object?> arguments = const <String, Object?>{},
  ]) {
    return raw('tools/call', {'name': name, 'arguments': arguments});
  }

  Future<Map<String, Object?>> callTool(
    String name, [
    Map<String, Object?> arguments = const <String, Object?>{},
  ]) async {
    final response = await callToolResponse(name, arguments);
    expect(response.status, 200, reason: response.body);
    final payload = response.json;
    expect(payload['error'], isNull, reason: '${payload['error']}');
    return (payload['result'] as Map).cast<String, Object?>();
  }
}

class _InitSession {
  _InitSession(this.session, this.response);

  final _McpSession session;
  final _Response response;
}

Future<_InitSession> _initializeSession(
  _TestClient client, {
  String clientName = 'test-client',
  String? protocolVersion = '2025-11-25',
}) async {
  final response = await client.postRpc(
    body: {
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
      'params': {
        'protocolVersion': ?protocolVersion,
        'capabilities': <String, Object?>{},
        'clientInfo': {'name': clientName, 'version': '1.2.3'},
      },
    },
  );
  expect(response.status, 200, reason: response.body);
  final sessionId = response.headers['mcp-session-id'];
  expect(sessionId, isNotNull);
  final session = _McpSession(client, sessionId!);
  final initialized = await session.notify('notifications/initialized');
  expect(initialized.status, 202);
  return _InitSession(session, response);
}

Map<String, Object?> _toolPayload(Map<String, Object?> result) {
  expect(result['isError'], isNot(isTrue), reason: '$result');
  final content = result['content'] as List;
  final first = content.first as Map;
  expect(first['type'], 'text');
  return (jsonDecode(first['text'] as String) as Map).cast<String, Object?>();
}

Map<String, Object?> _toolErrorPayload(Map<String, Object?> result) {
  expect(result['isError'], isTrue, reason: '$result');
  final content = result['content'] as List;
  final first = content.first as Map;
  expect(first['type'], 'text');
  return (jsonDecode(first['text'] as String) as Map).cast<String, Object?>();
}

Future<int> _rawStatus(int port, String rawRequest) async {
  final socket = await Socket.connect(
    InternetAddress.loopbackIPv4,
    port,
    timeout: const Duration(seconds: 5),
  );
  final buffer = StringBuffer();
  final firstLine = Completer<String>();
  final subscription = socket.cast<List<int>>().transform(utf8.decoder).listen((
    chunk,
  ) {
    buffer.write(chunk);
    final text = buffer.toString();
    if (!firstLine.isCompleted && text.contains('\r\n')) {
      firstLine.complete(text.split('\r\n').first);
    }
  });
  socket.write(rawRequest);
  await socket.flush();
  try {
    final line = await firstLine.future.timeout(const Duration(seconds: 5));
    final parts = line.split(' ');
    expect(parts.length, greaterThanOrEqualTo(2), reason: line);
    return int.parse(parts[1]);
  } finally {
    await subscription.cancel();
    socket.destroy();
  }
}

class _SseStream {
  _SseStream(this.lines, this.done, this._subscription, this._http);

  final List<String> lines;
  final Future<void> done;
  final StreamSubscription<String> _subscription;
  final HttpClient _http;

  Future<void> close() async {
    await _subscription.cancel();
    _http.close(force: true);
  }
}

Future<_SseStream> _openSse(_TestClient client, String sessionId) async {
  final http = HttpClient();
  final request = await http.getUrl(client.endpointUri);
  request.headers.set('mcp-session-id', sessionId);
  request.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
  final response = await request.close();
  expect(response.statusCode, 200);
  expect(response.headers.contentType?.mimeType, 'text/event-stream');
  final lines = <String>[];
  final completer = Completer<void>();
  final subscription = response
      .cast<List<int>>()
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen(
        lines.add,
        onDone: () {
          if (!completer.isCompleted) completer.complete();
        },
        onError: (Object _) {
          if (!completer.isCompleted) completer.complete();
        },
      );
  return _SseStream(lines, completer.future, subscription, http);
}

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('等待条件超时');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late McpAuthManager auth;
  late _FakeHostAdapter adapter;
  late McpHttpServer server;
  late _TestClient client;
  late int port;

  setUp(() async {
    auth = McpAuthManager();
    adapter = _FakeHostAdapter();
    server = McpHttpServer(
      auth: auth,
      adapter: adapter,
      sseKeepAliveInterval: const Duration(seconds: 30),
    );
    await server.start(port: 0);
    port = server.boundPort!;
    client = _TestClient(port);
  });

  tearDown(() async {
    client.close();
    await server.stop();
    server.dispose();
    auth.dispose();
  });

  group('HTTP 安全防线', () {
    test('无 Authorization 头可直接访问本机回环端点', () async {
      final options = await client.send('OPTIONS');
      expect(options.status, 204);
      expect(options.headers['allow'], contains('POST'));

      final init = await _initializeSession(client);
      expect(init.response.status, 200);
      final pong = await init.session.request('ping');
      expect(pong, isEmpty);
    });
    test('Host 与 Origin 校验防御 DNS Rebinding 与跨站请求', () async {
      final evilHost = await _rawStatus(
        port,
        'OPTIONS /mcp HTTP/1.1\r\n'
        'Host: evil.example\r\n'
        'Connection: close\r\n\r\n',
      );
      expect(evilHost, 403);

      final evilHostWithPort = await _rawStatus(
        port,
        'OPTIONS /mcp HTTP/1.1\r\n'
        'Host: 127.0.0.1.evil.example:$port\r\n'
        'Connection: close\r\n\r\n',
      );
      expect(evilHostWithPort, 403);

      final localhostHost = await _rawStatus(
        port,
        'OPTIONS /mcp HTTP/1.1\r\n'
        'Host: localhost:$port\r\n'
        'Connection: close\r\n\r\n',
      );
      expect(localhostHost, 204);

      final evilOrigin = await client.send(
        'OPTIONS',
        origin: 'https://evil.example',
      );
      expect(evilOrigin.status, 403);

      final sneakyOrigin = await client.send(
        'OPTIONS',
        origin: 'http://127.0.0.1.evil.example',
      );
      expect(sneakyOrigin.status, 403);

      for (final origin in [
        'http://127.0.0.1',
        'http://127.0.0.1:$port',
        'http://localhost:3000',
        '',
      ]) {
        final allowed = await client.send('OPTIONS', origin: origin);
        expect(allowed.status, 204, reason: 'Origin=$origin');
      }
    });

    test('路径、方法与请求体上限校验', () async {
      final notFound = await client.send('GET', path: '/other');
      expect(notFound.status, 404);

      final methodNotAllowed = await client.send('PUT', body: const {});
      expect(methodNotAllowed.status, 405);
      expect(methodNotAllowed.headers['allow'], contains('POST'));

      final options = await client.send('OPTIONS');
      expect(options.status, 204);

      final smallAuth = McpAuthManager();
      final smallAdapter = _FakeHostAdapter();
      final smallServer = McpHttpServer(
        auth: smallAuth,
        adapter: smallAdapter,
        maxRequestBytes: 64,
      );
      await smallServer.start(port: 0);
      final smallClient = _TestClient(smallServer.boundPort!);
      addTearDown(() async {
        smallClient.close();
        await smallServer.stop();
        smallServer.dispose();
        smallAuth.dispose();
      });

      final tooLarge = await smallClient.send(
        'POST',
        body: {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'ping',
          'params': {'padding': 'x' * 200},
        },
      );
      expect(tooLarge.status, 413);
    });
  });

  group('Streamable HTTP 协议', () {
    test('initialize 协商受支持的协议版本并回退默认版本', () async {
      final init = await _initializeSession(
        client,
        clientName: 'claude-desktop',
      );
      final result = (init.response.json['result'] as Map)
          .cast<String, Object?>();
      expect(result['protocolVersion'], kMcpProtocolVersion);
      expect(result['serverInfo'], {
        'name': 'arkarchive-mcp',
        'version': '2.0.0',
      });
      expect(result['instructions'], '方舟档案室测试创作规范');
      final capabilities = (result['capabilities'] as Map)
          .cast<String, Object?>();
      expect((capabilities['tools'] as Map)['listChanged'], isTrue);
      expect((capabilities['prompts'] as Map)['listChanged'], isFalse);

      final session = auth.session(init.session.sessionId);
      expect(session, isNotNull);
      expect(session!.clientName, 'claude-desktop');
      expect(session.clientVersion, '1.2.3');
      expect(session.protocolVersion, kMcpProtocolVersion);

      for (final version in kMcpSupportedProtocolVersions) {
        final negotiated = await _initializeSession(
          client,
          protocolVersion: version,
        );
        final negotiatedResult = (negotiated.response.json['result'] as Map)
            .cast<String, Object?>();
        expect(
          negotiatedResult['protocolVersion'],
          version,
          reason: '请求版本 $version 应原样回显',
        );
        expect(
          auth.session(negotiated.session.sessionId)!.protocolVersion,
          version,
        );
      }

      final unsupported = await _initializeSession(
        client,
        protocolVersion: '2099-01-01',
      );
      final unsupportedResult = (unsupported.response.json['result'] as Map)
          .cast<String, Object?>();
      expect(unsupportedResult['protocolVersion'], kMcpProtocolVersion);

      final omitted = await _initializeSession(client, protocolVersion: null);
      final omittedResult = (omitted.response.json['result'] as Map)
          .cast<String, Object?>();
      expect(omittedResult['protocolVersion'], kMcpProtocolVersion);
    });

    test('缺少或未知会话返回明确错误且 ping 可用', () async {
      final missingSession = await client.postRpc(
        body: {
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/list',
          'params': <String, Object?>{},
        },
      );
      expect(missingSession.status, 400);

      final unknownSession = await client.postRpc(
        sessionId: 'mcp_unknown',
        body: {
          'jsonrpc': '2.0',
          'id': 3,
          'method': 'tools/list',
          'params': <String, Object?>{},
        },
      );
      expect(unknownSession.status, 404);

      final init = await _initializeSession(client);
      final pong = await init.session.request('ping');
      expect(pong, isEmpty);
    });

    test('prompts/list 与 prompts/get 暴露创作规范', () async {
      final init = await _initializeSession(client);
      final list = await init.session.request('prompts/list');
      final prompts = list['prompts'] as List;
      expect(prompts, hasLength(1));
      expect((prompts.first as Map)['name'], 'arkarchive_story_editing');

      final prompt = await init.session.request('prompts/get', {
        'name': 'arkarchive_story_editing',
        'arguments': <String, Object?>{},
      });
      final messages = prompt['messages'] as List;
      final content = (messages.first as Map)['content'] as Map;
      expect(content['type'], 'text');
      expect(content['text'], '方舟档案室测试创作规范');

      final response = await init.session.raw('prompts/get', {
        'name': 'unknown_prompt',
      });
      expect(response.json['error'], isNotNull);
    });

    test('DELETE 终止会话并释放作品', () async {
      auth.authorizeProject('p1', title: '作品一');
      final init = await _initializeSession(client);
      await init.session.callTool('story_open', {'projectId': 'p1'});
      expect(adapter.calls, contains('open:p1'));

      final delete = await client.send(
        'DELETE',
        headers: {'mcp-session-id': init.session.sessionId},
      );
      expect(delete.status, 204);
      expect(adapter.calls, contains('release:p1'));
      expect(auth.session(init.session.sessionId)!.revoked, isTrue);

      final after = await init.session.raw('tools/list');
      expect(after.status, 404);

      final again = await client.send(
        'DELETE',
        headers: {'mcp-session-id': init.session.sessionId},
      );
      expect(again.status, 404);
    });

    test('notifications/cancelled 取消在途请求', () async {
      auth.authorizeProject('p1');
      final init = await _initializeSession(client);
      await init.session.callTool('story_open', {'projectId': 'p1'});
      adapter.slowStarted = Completer<void>();

      final cancelPending = init.session.raw('tools/call', {
        'name': 'slow_probe',
        'arguments': <String, Object?>{},
      }, 77);
      await adapter.slowStarted!.future.timeout(const Duration(seconds: 5));

      final cancelResponse = await init.session.notify(
        'notifications/cancelled',
        {'requestId': 77, 'reason': '用户取消'},
      );
      expect(cancelResponse.status, 202);

      final original = await cancelPending.timeout(const Duration(seconds: 5));
      expect(original.status, 200);
      final error = original.error;
      expect(error, isNotNull);
      expect(error!['code'], -32800);
      expect(adapter.lastCancelToken!.isCancelled, isTrue);
    });

    test('cancelAllInflight 取消所有在途请求并返回 -32800', () async {
      auth.authorizeProject('p1');
      auth.authorizeProject('p2');
      final first = await _initializeSession(client);
      final second = await _initializeSession(client);
      await first.session.callTool('story_open', {'projectId': 'p1'});
      await second.session.callTool('story_open', {'projectId': 'p2'});
      adapter.slowStarted = Completer<void>();

      final pendingFirst = first.session.callToolResponse('slow_probe');
      final pendingSecond = second.session.callToolResponse('slow_probe');
      await adapter.slowStarted!.future.timeout(const Duration(seconds: 5));
      await _waitUntil(() => adapter.slowProbeStarted == 2);

      server.cancelAllInflight(reason: '服务接管');

      for (final response in await Future.wait([pendingFirst, pendingSecond])) {
        expect(response.status, 200);
        expect(response.error?['code'], -32800);
        expect(response.error?['message'], '服务接管');
      }
    });

    test('cancelInflightForProject 仅取消目标作品与未绑定会话的在途请求', () async {
      auth.authorizeProject('p1');
      auth.authorizeProject('p2');
      final onP1 = await _initializeSession(client);
      final onP2 = await _initializeSession(client);
      final unbound = await _initializeSession(client);
      await onP1.session.callTool('story_open', {'projectId': 'p1'});
      await onP2.session.callTool('story_open', {'projectId': 'p2'});
      adapter.slowStarted = Completer<void>();

      final pendingP1 = onP1.session.callToolResponse('slow_probe');
      final pendingP2 = onP2.session.callToolResponse('slow_probe');
      final pendingUnbound = unbound.session.callToolResponse('lore_search', {
        'query': '源石',
        'slow': true,
      });
      await adapter.slowStarted!.future.timeout(const Duration(seconds: 5));
      await _waitUntil(
        () => adapter.slowProbeStarted == 2 && adapter.globalSlowStarted == 1,
      );

      server.cancelInflightForProject('p1', reason: '作品已关闭');

      final p1Response = await pendingP1.timeout(const Duration(seconds: 5));
      expect(p1Response.status, 200);
      expect(p1Response.error?['code'], -32800);
      expect(p1Response.error?['message'], '作品已关闭');

      final p2Token = adapter.lastTokensBySession[onP2.session.sessionId]!;
      expect(p2Token.isCancelled, isFalse);

      final unboundResponse = await pendingUnbound.timeout(
        const Duration(seconds: 5),
      );
      expect(unboundResponse.status, 200);
      expect(unboundResponse.error?['code'], -32800);
      expect(unboundResponse.error?['message'], '作品已关闭');
      expect(adapter.lastGlobalCancelToken!.isCancelled, isTrue);

      server.cancelAllInflight(reason: '测试清理');
      final p2Response = await pendingP2.timeout(const Duration(seconds: 5));
      expect(p2Response.error?['code'], -32800);
      expect(p2Response.error?['message'], '测试清理');
    });

    test('SSE 通道接收权限变更通知并在会话吊销时关闭', () async {
      final init = await _initializeSession(client);
      final sse = await _openSse(client, init.session.sessionId);
      addTearDown(sse.close);
      await _waitUntil(
        () => sse.lines.any((line) => line.startsWith(': connected')),
      );

      auth.authorizeProject('p1', title: '作品一');
      await _waitUntil(
        () => sse.lines.any(
          (line) => line.contains('notifications/tools/list_changed'),
        ),
      );

      auth.revokeSession(init.session.sessionId);
      await sse.done.timeout(const Duration(seconds: 5));
    });
  });

  group('工具列表与调用', () {
    test('tools/list 合并宿主与共享工具并排除禁止工具', () async {
      auth.authorizeProject('p1', title: '作品一');
      final init = await _initializeSession(client);
      final result = await init.session.request('tools/list');
      final names = (result['tools'] as List)
          .map((tool) => (tool as Map)['name'] as String)
          .toList();

      expect(
        names,
        containsAll([
          'story_status',
          'story_open',
          'story_edit_session',
          'story_focus',
          'story_undo',
        ]),
      );
      expect(
        names,
        containsAll(['story_read', 'story_patch', 'lore_search', 'lore_read']),
      );
      expect(names, isNot(contains('image_propose')));
      expect(names, isNot(contains('attachment_usage_propose')));
      expect(names, isNot(contains('readonly_probe')));
      expect(adapter.lastListCanWrite, isTrue);
      expect(adapter.lastListHasLore, isTrue);

      adapter.hasLore = false;
      final second = await init.session.request('tools/list');
      expect(second['tools'], isA<List>());
      expect(adapter.lastListHasLore, isFalse);
    });

    test('停止并接管只打断当前编辑回合，重新 begin 后恢复写入', () async {
      auth.authorizeProject('p1', title: '作品一');
      final init = await _initializeSession(client);
      await init.session.callTool('story_open', {'projectId': 'p1'});
      final begun = _toolPayload(
        await init.session.callTool('story_edit_session', {
          'action': 'begin',
          'projectId': 'p1',
        }),
      );
      expect(begun['active'], isTrue);
      expect(begun['editId'], isA<String>());

      final writableList = await init.session.request('tools/list');
      final writableNames = (writableList['tools'] as List)
          .map((tool) => (tool as Map)['name'] as String)
          .toList();
      expect(writableNames, contains('story_undo'));
      expect(writableNames, contains('story_edit_session'));
      expect(adapter.lastListCanWrite, isTrue);

      auth.stopAndTakeOverProject('p1');
      expect(auth.activeEditForProject('p1'), isNull);
      final takeoverDenied = await init.session.callTool('story_patch', {
        'projectId': 'p1',
        'patch': 'value',
      });
      final takeoverError = _toolErrorPayload(takeoverDenied);
      expect(takeoverError['code'], 'EDIT_INTERRUPTED');
      expect(takeoverError['retryable'], isFalse);
      expect(takeoverError['message'], contains('停止并接管'));
      expect(
        adapter.calls.where((call) => call == 'shared:story_patch'),
        isEmpty,
      );

      final ended = await init.session.callTool('story_edit_session', {
        'action': 'end',
        'projectId': 'p1',
      });
      expect(_toolErrorPayload(ended)['code'], 'EDIT_INTERRUPTED');

      final restarted = _toolPayload(
        await init.session.callTool('story_edit_session', {
          'action': 'begin',
          'projectId': 'p1',
        }),
      );
      expect(restarted['active'], isTrue);
      expect(restarted['editId'], isNot(begun['editId']));

      final patched = await init.session.callTool('story_patch', {
        'projectId': 'p1',
        'patch': 'value',
      });
      expect(_toolPayload(patched)['applied'], isTrue);
    });

    test('story_open 只读绑定，写入必须显式 begin/end 编辑回合', () async {
      auth.authorizeProject('p1', title: '作品一');
      final init = await _initializeSession(client);

      final opened = _toolPayload(
        await init.session.callTool('story_open', {'projectId': 'p1'}),
      );
      expect(opened['projectId'], 'p1');
      expect(opened['boundProjectId'], 'p1');
      expect(opened['canWrite'], isTrue);
      expect(opened['isEditing'], isFalse);
      expect(opened['readOnly'], isTrue);
      expect(opened['revision'], 12);
      expect(adapter.lastOpenCanWrite, isFalse);
      final session = auth.session(init.session.sessionId)!;
      expect(session.boundProjectId, 'p1');
      expect(session.workspaceSessionId, 'workspace-p1');
      expect(session.leaseToken, startsWith('lease-${session.mcpSessionId}-'));

      final status = _toolPayload(await init.session.callTool('story_status'));
      expect(status['boundProjectId'], 'p1');
      expect(status['canWrite'], isTrue);
      expect(status['isEditing'], isFalse);
      expect(status['activeEdit'], isNull);
      expect(status['activeEditorProjectId'], isNull);
      expect(status.containsKey('writeRevoked'), isFalse);
      final projects = status['projects'] as List;
      expect(projects, hasLength(1));
      final project = projects.first as Map;
      expect(project['id'], 'p1');
      expect(project['title'], '作品一');
      expect(project['canWrite'], isTrue);
      expect(project['isEditing'], isFalse);
      expect(project['activeEdit'], isNull);

      final undoDenied = await init.session.callTool('story_undo', {
        'expectedBaseRevision': 12,
      });
      expect(_toolErrorPayload(undoDenied)['code'], 'EDIT_SESSION_REQUIRED');

      final begun = _toolPayload(
        await init.session.callTool('story_edit_session', {
          'action': 'begin',
          'projectId': 'p1',
        }),
      );
      expect(begun['ok'], isTrue);
      expect(begun['action'], 'begin');
      expect(begun['active'], isTrue);
      expect(begun['alreadyActive'], isFalse);
      expect(begun['projectId'], 'p1');
      expect(begun['idleTimeoutSeconds'], 300);
      expect(begun['editId'], isA<String>());

      final editingStatus = _toolPayload(
        await init.session.callTool('story_status'),
      );
      expect(editingStatus['isEditing'], isTrue);
      expect(editingStatus['activeEdit'], isA<Map>());
      final editingProjects = editingStatus['projects'] as List;
      expect((editingProjects.first as Map)['isEditing'], isTrue);
      expect((editingProjects.first as Map)['activeEdit'], isA<Map>());

      final undo = await init.session.callTool('story_undo', {
        'expectedBaseRevision': 12,
      });
      expect(_toolPayload(undo)['undone'], isTrue);
      expect(adapter.lastUndoBaseRevision, 12);
      final afterUndo = _toolPayload(
        await init.session.callTool('story_status'),
      );
      expect(afterUndo['writeCount'], 1);

      final ended = _toolPayload(
        await init.session.callTool('story_edit_session', {
          'action': 'end',
          'projectId': 'p1',
        }),
      );
      expect(ended['ok'], isTrue);
      expect(ended['action'], 'end');
      expect(ended['active'], isFalse);
      expect(ended['ended'], isTrue);
      expect(ended['editId'], begun['editId']);
      expect(ended['writeCount'], 1);

      final endedAgain = _toolPayload(
        await init.session.callTool('story_edit_session', {
          'action': 'end',
          'projectId': 'p1',
        }),
      );
      expect(endedAgain['ended'], isFalse);
      expect(endedAgain['active'], isFalse);
    });

    test('隐式绑定当前编辑器已授权作品并复用绑定', () async {
      auth.authorizeProject('p1', title: '作品一');
      auth.authorizeProject('p2', title: '作品二');
      adapter.activeEditorProjectId = 'p2';
      final init = await _initializeSession(client);

      final first = _toolPayload(
        await init.session.callTool('story_read', {'sceneId': 's1'}),
      );
      expect(first['projectId'], 'p2');
      expect(adapter.lastExecuteProjectId, 'p2');
      expect(adapter.lastExecuteArguments, {'sceneId': 's1'});
      expect(adapter.calls.where((call) => call == 'open:p2'), hasLength(1));
      expect(auth.session(init.session.sessionId)!.boundProjectId, 'p2');

      final second = _toolPayload(await init.session.callTool('story_read'));
      expect(second['projectId'], 'p2');
      expect(adapter.calls.where((call) => call == 'open:p2'), hasLength(1));

      final explicit = _toolPayload(
        await init.session.callTool('story_read', {
          'projectId': 'p1',
          'sceneId': 's2',
        }),
      );
      expect(explicit['projectId'], 'p1');
      expect(adapter.lastExecuteProjectId, 'p1');
      expect(adapter.lastExecuteArguments, {'sceneId': 's2'});
      expect(adapter.calls.where((call) => call == 'open:p1'), hasLength(1));
      expect(auth.session(init.session.sessionId)!.boundProjectId, 'p1');
    });

    test('唯一已授权作品自动绑定，多个作品或未授权作品返回明确错误', () async {
      auth.authorizeProject('p1', title: '作品一');
      final init = await _initializeSession(client);
      expect(adapter.activeEditorProjectId, isNull);

      final auto = _toolPayload(await init.session.callTool('story_read'));
      expect(auto['projectId'], 'p1');
      expect(auth.session(init.session.sessionId)!.boundProjectId, 'p1');

      auth.authorizeProject('p2', title: '作品二');
      auth.clearSessionBinding(init.session.sessionId);
      final ambiguous = await init.session.callTool('story_read');
      final ambiguousError = _toolErrorPayload(ambiguous);
      expect(ambiguousError['code'], 'INVALID_ARGUMENT');

      final unauthorized = await init.session.callTool('story_read', {
        'projectId': 'p3',
      });
      expect(_toolErrorPayload(unauthorized)['code'], 'NOT_AUTHORIZED');
    });

    test('未绑定作品时 lore 工具走全局只读查询', () async {
      final init = await _initializeSession(client);
      final searched = _toolPayload(
        await init.session.callTool('lore_search', {'query': '源石'}),
      );
      expect(searched['globalLore'], isTrue);
      expect(adapter.calls, contains('global:lore_search'));
      expect(
        adapter.calls.where((call) => call.startsWith('shared:')),
        isEmpty,
      );

      final read = _toolPayload(
        await init.session.callTool('lore_read', {'id': 'entry-1'}),
      );
      expect(read['globalLore'], isTrue);
      expect(adapter.calls, contains('global:lore_read'));

      final noGrant = await init.session.callTool('story_read');
      expect(_toolErrorPayload(noGrant)['code'], 'NOT_AUTHORIZED');
    });
    test(
      '未 begin 编辑回合时拒绝 story_patch(含 dryRun)、asset_import 与 story_undo',
      () async {
        auth.authorizeProject('p1', title: '作品一');
        final init = await _initializeSession(client);
        await init.session.callTool('story_open', {'projectId': 'p1'});

        final socket = await Directory.systemTemp.createTemp(
          'arkarchive_mcp_required_',
        );
        addTearDown(() async {
          if (socket.existsSync()) await socket.delete(recursive: true);
        });
        final file = File('${socket.path}${Platform.pathSeparator}a.png')
          ..writeAsBytesSync([1, 2, 3]);
        auth.addAllowedImportDir(socket.path);

        for (final call in <MapEntry<String, Map<String, Object?>>>[
          MapEntry('story_patch', {
            'projectId': 'p1',
            'dryRun': true,
            'span': {'sceneId': 's1'},
          }),
          MapEntry('story_patch', {
            'projectId': 'p1',
            'span': {'sceneId': 's1'},
          }),
          MapEntry('asset_import', {'projectId': 'p1', 'filePath': file.path}),
          MapEntry('story_undo', {'projectId': 'p1'}),
        ]) {
          final result = await init.session.callTool(call.key, call.value);
          final error = _toolErrorPayload(result);
          expect(error['code'], 'EDIT_SESSION_REQUIRED', reason: call.key);
          expect(
            error['message'],
            contains('story_edit_session(action="begin")'),
          );
        }
        expect(
          adapter.calls.where((call) => call == 'shared:story_patch'),
          isEmpty,
        );
        expect(adapter.calls.where((call) => call == 'import:p1'), isEmpty);
        expect(adapter.calls.where((call) => call == 'undo:p1'), isEmpty);
      },
    );

    test('story_patch 默认写入并转发参数，内置助手运行时返回 WRITER_BUSY', () async {
      auth.authorizeProject('p1', title: '作品一');
      final init = await _initializeSession(client);
      final begun = _toolPayload(
        await init.session.callTool('story_edit_session', {
          'action': 'begin',
          'projectId': 'p1',
        }),
      );
      expect(begun['active'], isTrue);

      final patched = _toolPayload(
        await init.session.callTool('story_patch', {
          'projectId': 'p1',
          'sceneId': 's1',
          'operations': [
            {'op': 'set', 'value': '新台词'},
          ],
        }),
      );
      expect(patched['applied'], isTrue);
      expect(patched['projectId'], 'p1');
      expect(adapter.lastExecuteArguments, {
        'sceneId': 's1',
        'operations': [
          {'op': 'set', 'value': '新台词'},
        ],
      });
      expect(auth.session(init.session.sessionId)!.writeCount, 1);

      adapter.builtinRunning.add('p1');
      final busy = await init.session.callTool('story_patch', {
        'projectId': 'p1',
        'sceneId': 's1',
      });
      final busyError = _toolErrorPayload(busy);
      expect(busyError['code'], 'WRITER_BUSY');
      expect(busyError['retryable'], isTrue);
      expect(
        adapter.calls.where((call) => call == 'shared:story_patch'),
        hasLength(1),
      );
      expect(auth.session(init.session.sessionId)!.writeCount, 1);
    });

    test('story_focus 委托宿主定位场景、节点与指令', () async {
      auth.authorizeProject('p1');
      final init = await _initializeSession(client);
      final result = _toolPayload(
        await init.session.callTool('story_focus', {
          'sceneRef': 'S001',
          'beatRef': 'B002',
          'commandRef': 'C003',
        }),
      );
      expect(result['focused'], isTrue);
      expect(adapter.lastFocus, {
        'projectId': 'p1',
        'sceneRef': 'S001',
        'beatRef': 'B002',
        'commandRef': 'C003',
      });
    });

    test('asset_import 仅允许白名单目录内的真实普通文件', () async {
      final root = await Directory.systemTemp.createTemp(
        'arkarchive_mcp_http_',
      );
      addTearDown(() async {
        if (root.existsSync()) await root.delete(recursive: true);
      });
      final allowedDir = Directory(
        '${root.path}${Platform.pathSeparator}assets',
      )..createSync(recursive: true);
      final allowedFile = File(
        '${allowedDir.path}${Platform.pathSeparator}bg.png',
      )..writeAsBytesSync([1, 2, 3]);
      final outsideFile = File(
        '${root.path}${Platform.pathSeparator}outside.png',
      )..writeAsBytesSync([4, 5, 6]);
      auth.addAllowedImportDir(allowedDir.path);
      auth.authorizeProject('p1');
      final init = await _initializeSession(client);
      final begun = _toolPayload(
        await init.session.callTool('story_edit_session', {
          'action': 'begin',
          'projectId': 'p1',
        }),
      );
      expect(begun['active'], isTrue);

      final imported = _toolPayload(
        await init.session.callTool('asset_import', {
          'projectId': 'p1',
          'filePath': allowedFile.path,
          'displayName': '背景图',
        }),
      );
      expect(imported['imported'], isTrue);
      expect(imported['path'], allowedFile.resolveSymbolicLinksSync());
      expect(imported['displayName'], '背景图');
      expect(adapter.lastImportPath, allowedFile.resolveSymbolicLinksSync());
      expect(adapter.lastImportDisplayName, '背景图');
      expect(auth.session(init.session.sessionId)!.writeCount, 1);

      final denied = await init.session.callTool('asset_import', {
        'projectId': 'p1',
        'filePath': outsideFile.path,
      });
      expect(_toolErrorPayload(denied)['code'], 'NOT_AUTHORIZED');
      expect(adapter.calls.where((call) => call == 'import:p1'), hasLength(1));

      final traversal = await init.session.callTool('asset_import', {
        'projectId': 'p1',
        'filePath':
            '${allowedDir.path}${Platform.pathSeparator}..${Platform.pathSeparator}outside.png',
      });
      expect(_toolErrorPayload(traversal)['code'], 'INVALID_ARGUMENT');
      expect(adapter.calls.where((call) => call == 'import:p1'), hasLength(1));
    });

    test('禁止工具无法通过 tools/call 调用', () async {
      auth.authorizeProject('p1');
      final init = await _initializeSession(client);
      for (final name in ['image_propose', 'attachment_usage_propose']) {
        final response = await init.session.callToolResponse(name);
        expect(response.status, 200);
        final error = response.error;
        expect(error, isNotNull, reason: name);
        expect(error!['code'], -32602, reason: name);
      }
      expect(
        adapter.calls.where((call) => call == 'shared:image_propose'),
        isEmpty,
      );
    });

    test('工具结果始终返回文本和图片内容块', () async {
      auth.authorizeProject('p1');
      final init = await _initializeSession(client);

      final withImages = await init.session.callTool('image_tool');
      expect(adapter.lastExecuteAllowImages, isTrue);
      final content = withImages['content'] as List;
      expect(content, hasLength(2));
      expect((content[0] as Map)['type'], 'text');
      expect((content[0] as Map)['text'], '图文结果');
      expect((content[1] as Map)['type'], 'image');
      expect((content[1] as Map)['data'], base64Encode([1, 2, 3]));
      expect((content[1] as Map)['mimeType'], 'image/png');
      expect(withImages['isError'], isNull);
    });

    test('停止并接管会话后只打断编辑回合，读取仍可用且可重新 begin', () async {
      auth.authorizeProject('p1');
      final init = await _initializeSession(client);
      await init.session.callTool('story_open', {'projectId': 'p1'});
      final begun = _toolPayload(
        await init.session.callTool('story_edit_session', {
          'action': 'begin',
          'projectId': 'p1',
        }),
      );
      expect(begun['active'], isTrue);

      auth.stopAndTakeOverSession(init.session.sessionId);
      final tools = await init.session.request('tools/list');
      final names = (tools['tools'] as List)
          .map((tool) => (tool as Map)['name'] as String)
          .toList();
      expect(names, contains('story_undo'));
      expect(adapter.lastListCanWrite, isTrue);

      final write = await init.session.callTool('story_patch', {
        'projectId': 'p1',
      });
      expect(_toolErrorPayload(write)['code'], 'EDIT_INTERRUPTED');

      final read = _toolPayload(await init.session.callTool('story_read'));
      expect(read['projectId'], 'p1');

      final restarted = _toolPayload(
        await init.session.callTool('story_edit_session', {
          'action': 'begin',
          'projectId': 'p1',
        }),
      );
      expect(restarted['active'], isTrue);
      expect(
        _toolPayload(
          await init.session.callTool('story_patch', {'projectId': 'p1'}),
        )['applied'],
        isTrue,
      );
    });
  });

  group('服务端生命周期与配置辅助', () {
    test('start 与 stop 幂等，端口冲突可回退到系统分配端口', () async {
      final blocker = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(blocker.close);
      final otherAuth = McpAuthManager();
      final otherAdapter = _FakeHostAdapter();
      final otherServer = McpHttpServer(auth: otherAuth, adapter: otherAdapter);
      addTearDown(() async {
        await otherServer.stop();
        otherServer.dispose();
        otherAuth.dispose();
      });

      await expectLater(
        otherServer.start(port: blocker.port),
        throwsA(isA<SocketException>()),
      );
      expect(otherServer.isRunning, isFalse);
      expect(otherServer.lastError, isNotNull);

      await otherServer.start(
        port: blocker.port,
        fallbackToEphemeralPort: true,
      );
      expect(otherServer.isRunning, isTrue);
      expect(otherServer.boundPort, isNot(blocker.port));
      final boundPort = otherServer.boundPort;
      expect(otherServer.endpointUrl, 'http://127.0.0.1:$boundPort/mcp');

      await otherServer.start(
        port: blocker.port,
        fallbackToEphemeralPort: true,
      );
      expect(otherServer.boundPort, boundPort);

      await otherServer.stop();
      expect(otherServer.isRunning, isFalse);
      expect(otherServer.boundPort, isNull);
      await otherServer.stop();
      expect(otherServer.isRunning, isFalse);
    });

    test('buildMcpClientConfigJson 生成无鉴权头的标准 Streamable HTTP 配置片段', () {
      final json = buildMcpClientConfigJson(
        endpointUrl: 'http://127.0.0.1:38471/mcp',
      );
      final decoded = (jsonDecode(json) as Map).cast<String, Object?>();
      final servers = (decoded['mcpServers'] as Map).cast<String, Object?>();
      final arkarchive = (servers['arkarchive'] as Map).cast<String, Object?>();
      expect(arkarchive, {'type': 'http', 'url': 'http://127.0.0.1:38471/mcp'});
      expect(json.contains('headers'), isFalse);
      expect(json.contains('Authorization'), isFalse);
    });
  });
}

/// arkarchive-mcp 的自包含端到端测试（不依赖 package:test，可离线运行）。
///
/// 运行：`dart run test/mcp_stdio_server_test.dart`
///
/// 覆盖：路径解析与实例发现、CLI 参数、MCP 握手与 tools/list、未运行应用的
/// `APP_NOT_RUNNING`、版本不匹配、真实 AF_UNIX 宿主联调（中文透传、结构化结果、
/// 1×1 PNG ImageContent、长任务与撤销）、断线不重放、超时、取消与 JSON-RPC 错误。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:arkarchive_mcp/ipc_client.dart';
import 'package:arkarchive_mcp/ipc_protocol.dart';
import 'package:arkarchive_mcp/mcp_stdio_server.dart';

import '../bin/arkarchive_mcp.dart' as cli;

/// 1×1 透明 PNG（68 字节），用于验证授权图片以标准 ImageContent 外发。
const String kTinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

const List<int> _pngSignature = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

const List<String> kExpectedToolNames = <String>[
  'story_status',
  'story_open',
  'story_read',
  'command_catalog',
  'asset_search',
  'asset_preview',
  'asset_import',
  'story_patch',
  'story_validate',
  'story_preview',
  'evidence_read',
  'story_job',
  'story_undo',
  'story_focus',
];

final RegExp _cjkPattern = RegExp(r'[\u4e00-\u9fff]');

final List<String> _failures = <String>[];

void expectTrue(bool condition, String message) {
  if (!condition) throw AssertionError(message);
}

void expectEqual(Object? actual, Object? expected, String message) {
  if (!_deepEquals(actual, expected)) {
    throw AssertionError('$message（期望：$expected，实际：$actual）');
  }
}

bool _deepEquals(Object? left, Object? right) {
  if (identical(left, right) || left == right) return true;
  if (left is List && right is List) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      if (!_deepEquals(left[index], right[index])) return false;
    }
    return true;
  }
  if (left is Map && right is Map) {
    if (left.length != right.length) return false;
    for (final entry in left.entries) {
      if (!right.containsKey(entry.key)) return false;
      if (!_deepEquals(entry.value, right[entry.key])) return false;
    }
    return true;
  }
  if (left is Set && right is Set) {
    if (left.length != right.length) return false;
    for (final item in left) {
      if (!right.any((candidate) => _deepEquals(item, candidate))) return false;
    }
    return true;
  }
  return false;
}

Map<String, dynamic> asMap(Object? value, String message) {
  expectTrue(value is Map, '$message（实际：$value）');
  return Map<String, dynamic>.from(value as Map);
}

List<dynamic> asList(Object? value, String message) {
  expectTrue(value is List, '$message（实际：$value）');
  return value as List;
}

/// 校验 MCP 工具调用返回的业务错误结果，并返回 structuredContent。
Map<String, dynamic> requireToolError(Map<String, dynamic> response, String code) {
  final result = asMap(response['result'], '工具调用应返回 result 对象');
  expectEqual(result['isError'], true, '业务错误应置 isError=true');
  final structured = asMap(result['structuredContent'], '错误结果应携带 structuredContent');
  expectEqual(structured['errorCode'], code, '结构化错误码');
  expectTrue(
    structured['message'] is String && (structured['message'] as String).isNotEmpty,
    '错误结果应包含说明',
  );
  expectTrue(
    structured['suggestedAction'] is String &&
        (structured['suggestedAction'] as String).isNotEmpty,
    '错误结果应包含建议动作',
  );
  final content = asList(result['content'], '错误结果应包含 content');
  expectTrue(content.isNotEmpty, 'content 不能为空');
  final first = asMap(content.first, '首项应为文本内容');
  expectEqual(first['type'], 'text', '首项类型');
  expectTrue(
    (first['text'] as String).contains(code),
    '文本摘要应包含错误码 $code',
  );
  return structured;
}

Map<String, dynamic> requireRpcError(Map<String, dynamic> response, int code) {
  final error = asMap(response['error'], '应返回 JSON-RPC error');
  expectEqual(error['code'], code, 'JSON-RPC 错误码');
  return error;
}

Future<void> runTest(String name, Future<void> Function() body) async {
  final stopwatch = Stopwatch()..start();
  try {
    await body();
    stdout.writeln('  PASS  ${stopwatch.elapsedMilliseconds}ms  $name');
  } on Object catch (error, stackTrace) {
    _failures.add(name);
    stderr.writeln('  FAIL  $name');
    stderr.writeln('        $error');
    stderr.writeln(stackTrace.toString().split('\n').take(12).join('\n'));
  }
}

Future<void> main() async {
  stdout.writeln('arkarchive_mcp 自包含端到端测试');
  await runTest('默认 socket 路径按平台解析', testDefaultSocketPaths);
  await runTest('endpoint.json 与命令行/环境变量优先级', testSocketOverrides);
  await runTest('CLI 参数与版本信息', testCliOptions);
  await runTest('未运行应用：握手、工具清单与 APP_NOT_RUNNING', testAppNotRunning);
  await runTest('tools/list 工具清单与 Schema 约束', testToolsList);
  await runTest('帧格式与 JSON-RPC 错误处理', testFramingAndRpcErrors);
  await runTest('运行中的宿主：只读工具与中文透传', testReadOnlyToolsChinese);
  await runTest('授权图片 ImageContent 与未授权图片过滤', testImageContent);
  await runTest('story_patch 幂等、版本冲突与 story_undo', testPatchAndUndo);
  await runTest('story_preview / story_job / evidence_read 长任务', testJobsAndEvidence);
  await runTest('版本不匹配仅允许诊断', testVersionMismatch);
  await runTest('未授权握手不泄露令牌', testUnauthorizedHandshake);
  await runTest('断线不自动重放并能重新握手', testDisconnectNoReplay);
  await runTest('请求超时返回 HOST_TIMEOUT 并通知宿主取消', testRequestTimeout);
  await runTest('notifications/cancelled 中止在途请求', testCancellationNotification);
  await runTest('宿主自定义错误码原样透传', testCustomErrorPassthrough);

  stdout.writeln('');
  if (_failures.isEmpty) {
    stdout.writeln('全部测试通过');
    return;
  }
  stderr.writeln('失败 ${_failures.length} 项：${_failures.join('、')}');
  exitCode = 1;
}

// ---------------------------------------------------------------------------
// 路径解析
// ---------------------------------------------------------------------------

Future<void> testDefaultSocketPaths() async {
  expectEqual(
    resolveArkarchiveSocketPath(
      platform: 'windows',
      home: r'C:\Users\demo',
      environment: <String, String>{
        'APPDATA': r'C:\Users\demo\AppData\Roaming',
        'USERPROFILE': r'C:\Users\demo',
      },
    ),
    r'C:\Users\demo\AppData\Roaming\arknights_story_player\arkarchive-mcp.sock',
    'Windows 默认路径',
  );
  expectEqual(
    resolveArkarchiveSocketPath(
      platform: 'windows',
      home: r'C:\Users\demo',
      environment: <String, String>{'USERPROFILE': r'C:\Users\demo'},
    ),
    r'C:\Users\demo\AppData\Roaming\arknights_story_player\arkarchive-mcp.sock',
    'Windows 缺少 APPDATA 时回退 USERPROFILE',
  );
  expectEqual(
    resolveArkarchiveSocketPath(
      platform: 'macos',
      home: '/Users/demo',
      environment: const <String, String>{},
    ),
    '/Users/demo/Library/Application Support/arknights_story_player/arkarchive-mcp.sock',
    'macOS 默认路径',
  );
  expectEqual(
    resolveArkarchiveSocketPath(
      platform: 'linux',
      home: '/home/demo',
      environment: const <String, String>{},
    ),
    '/home/demo/.local/share/arknights_story_player/arkarchive-mcp.sock',
    'Linux 默认路径',
  );
  expectEqual(
    resolveArkarchiveSocketPath(
      platform: 'linux',
      home: '/home/demo',
      environment: const <String, String>{'XDG_DATA_HOME': '/data/xdg'},
    ),
    '/data/xdg/arknights_story_player/arkarchive-mcp.sock',
    'Linux 遵循 XDG_DATA_HOME',
  );
}

Future<void> testSocketOverrides() async {
  const environment = <String, String>{'ARKARCHIVE_MCP_SOCKET': '/run/user/1000/ark.sock'};
  expectEqual(
    resolveArkarchiveSocketPathForCli(
      socketOption: '/tmp/explicit.sock',
      environment: environment,
      platform: 'linux',
      home: '/home/demo',
    ),
    '/tmp/explicit.sock',
    '--socket 优先于环境变量',
  );
  expectEqual(
    resolveArkarchiveSocketPathForCli(
      environment: environment,
      platform: 'linux',
      home: '/home/demo',
    ),
    '/run/user/1000/ark.sock',
    '环境变量优先于默认路径',
  );

  final env = TestEnv();
  try {
    final defaultPath = resolveArkarchiveSocketPath(
      platform: 'linux',
      home: env.dir.path,
      environment: const <String, String>{},
    );
    final endpointDirectory = Directory(defaultPath.replaceAll(RegExp(r'/[^/]+$'), ''));
    endpointDirectory.createSync(recursive: true);
    final endpointFile = File('${endpointDirectory.path}/arkarchive-mcp.endpoint.json');
    endpointFile.writeAsStringSync(
      jsonEncode(<String, Object>{
        'socketPath': '/resolved/from/endpoint.sock',
        'apiVersion': '1.0.0',
        'pid': 4321,
      }),
    );
    expectEqual(
      resolveArkarchiveSocketPathForCli(
        environment: const <String, String>{},
        platform: 'linux',
        home: env.dir.path,
      ),
      '/resolved/from/endpoint.sock',
      'endpoint.json 中的 socketPath 应被采用',
    );

    endpointFile.writeAsStringSync('{broken json');
    expectEqual(
      resolveArkarchiveSocketPathForCli(
        environment: const <String, String>{},
        platform: 'linux',
        home: env.dir.path,
      ),
      defaultPath,
      'endpoint.json 损坏时回退默认路径',
    );

    endpointFile.deleteSync();
    expectEqual(
      resolveArkarchiveSocketPathForCli(
        environment: const <String, String>{},
        platform: 'linux',
        home: env.dir.path,
      ),
      defaultPath,
      'endpoint.json 缺失时回退默认路径',
    );
  } finally {
    await env.dispose();
  }
}

Future<void> testCliOptions() async {
  final parsed = cli.describeCliArguments(<String>[
    '--socket',
    'C:/tmp/ark.sock',
    '--token',
    'pair-token',
    '--client-name',
    'Claude Desktop',
    '--version',
  ]);
  expectEqual(parsed['socket'], 'C:/tmp/ark.sock', '--socket 解析');
  expectEqual(parsed['token'], 'pair-token', '--token 解析');
  expectEqual(parsed['clientName'], 'Claude Desktop', '--client-name 解析');
  expectEqual(parsed['showVersion'], true, '--version 解析');
  expectTrue(parsed['error'] == null, '不应有参数错误');

  final inline = cli.describeCliArguments(<String>['--socket=C:/tmp/b.sock']);
  expectEqual(inline['socket'], 'C:/tmp/b.sock', '--socket=value 形式');

  final missing = cli.describeCliArguments(<String>['--socket']);
  expectTrue(missing['error'] is String, '缺少参数值应报错');

  final unknown = cli.describeCliArguments(<String>['--nope']);
  expectTrue(unknown['error'] is String, '未知参数应报错');

  final configuration = jsonDecode(
    cli.describeRuntimeConfiguration(
      environment: const <String, String>{},
      platform: 'linux',
      home: '/home/demo',
      socketOption: '/tmp/custom.sock',
    ),
  ) as Map<String, dynamic>;
  expectEqual(configuration['socketPath'], '/tmp/custom.sock', '运行时 socket 覆盖');
  expectEqual(configuration['serverName'], 'arkarchive-mcp', '服务名');
  expectEqual(configuration['serverVersion'], '1.0.0', '服务版本');
  expectEqual(configuration['mcpProtocolVersion'], '2025-11-25', 'MCP 协议版本');
  expectEqual(configuration['apiVersion'], '1.0.0', '本机接口版本');
}

// ---------------------------------------------------------------------------
// 应用未运行
// ---------------------------------------------------------------------------

Future<void> testAppNotRunning() async {
  final env = TestEnv();
  final stack = startMcp(env, env.socketPath);
  try {
    final initialize = await stack.harness.request(
      'initialize',
      params: <String, dynamic>{
        'protocolVersion': kMcpProtocolVersion,
        'capabilities': <String, dynamic>{},
        'clientInfo': <String, dynamic>{'name': 'self-test', 'version': '0.1.0'},
      },
    );
    expectEqual(initialize['jsonrpc'], '2.0', 'initialize 响应协议版本');
    final initResult = asMap(initialize['result'], 'initialize result');
    expectEqual(initResult['protocolVersion'], kMcpProtocolVersion, 'MCP 协议版本');
    final capabilities = asMap(initResult['capabilities'], 'capabilities');
    expectEqual(
      asMap(capabilities['tools'], 'tools 能力')['listChanged'],
      false,
      'tools.listChanged',
    );
    final serverInfo = asMap(initResult['serverInfo'], 'serverInfo');
    expectEqual(serverInfo['name'], 'arkarchive-mcp', 'serverInfo.name');
    expectEqual(serverInfo['version'], '1.0.0', 'serverInfo.version');

    final frameCountBeforeNotification = stack.harness.frames.length;
    await stack.harness.notify('notifications/initialized');
    expectEqual(
      stack.harness.frames.length,
      frameCountBeforeNotification,
      'notifications/initialized 不应回包',
    );

    final ping = await stack.harness.request('ping');
    expectEqual(asMap(ping['result'], 'ping result').isEmpty, true, 'ping 返回空对象');

    final listResponse = await stack.harness.request('tools/list');
    final listResult = asMap(listResponse['result'], 'tools/list result');
    expectEqual(
      asList(listResult['tools'], 'tools').length,
      kExpectedToolNames.length,
      '应用未运行时也要返回完整工具定义',
    );

    final status = await stack.harness.callTool('story_status');
    final statusError = requireToolError(status, ArkErrorCode.appNotRunning);
    expectEqual(statusError['retryable'], true, '连接失败可重试');
    expectEqual(statusError['running'], null, '未运行时不宣称应用正在运行');
    final details = asMap(statusError['details'], 'APP_NOT_RUNNING 详情');
    expectEqual(details['socketPath'], env.socketPath, '应报告尝试连接的 socket 路径');

    final read = await stack.harness.callTool('story_read', <String, dynamic>{
      'sessionId': 'session-1',
    });
    requireToolError(read, ArkErrorCode.appNotRunning);

    final patch = await stack.harness.callTool('story_patch', <String, dynamic>{
      'sessionId': 'session-1',
      'baseRevision': 0,
      'requestId': 'req-1',
      'operations': <Map<String, dynamic>>[
        <String, dynamic>{'op': 'insert_beat'},
      ],
    });
    requireToolError(patch, ArkErrorCode.appNotRunning);

    final pingAfterErrors = await stack.harness.request('ping');
    expectEqual(asMap(pingAfterErrors['result'], 'ping result').isEmpty, true, '错误后仍可 ping');

    for (final frame in stack.harness.frames) {
      expectEqual(frame['jsonrpc'], '2.0', 'stdout 只能出现 JSON-RPC 消息');
      expectTrue(frame.containsKey('result') || frame.containsKey('error'), 'JSON-RPC 消息形状');
    }
  } finally {
    await stack.harness.close();
    await env.dispose();
  }
}

Future<void> testToolsList() async {
  final env = TestEnv();
  final stack = startMcp(env, env.socketPath);
  try {
    final response = await stack.harness.request('tools/list');
    final result = asMap(response['result'], 'tools/list result');
    final tools = asList(result['tools'], 'tools')
        .map((tool) => asMap(tool, '工具定义'))
        .toList(growable: false);
    final names = tools.map((tool) => tool['name'] as String).toList(growable: false);
    expectEqual(names.toSet(), kExpectedToolNames.toSet(), '工具名称集合');

    const forbidden = <String>[
      'image_propose',
      'image_generate',
      'credential_read',
      'credential_write',
      'config_update',
      'shell_exec',
      'file_read',
      'file_write',
      'disk_read',
      'disk_write',
    ];
    for (final name in forbidden) {
      expectTrue(!names.contains(name), '严禁暴露工具 $name');
    }

    for (final tool in tools) {
      final name = tool['name'] as String;
      final description = tool['description'];
      expectTrue(
        description is String && _cjkPattern.hasMatch(description),
        '$name 的描述应为中文',
      );
      final schema = asMap(tool['inputSchema'], '$name inputSchema');
      expectEqual(schema['type'], 'object', '$name inputSchema 类型');
      final properties = asMap(schema['properties'], '$name properties');
      for (final pathKey in <String>[
        'path',
        'filePath',
        'diskPath',
        'absolutePath',
        'workingDirectory',
      ]) {
        expectTrue(!properties.containsKey(pathKey), '$name 不得接受任意磁盘路径参数 $pathKey');
      }
      final annotations = tool['annotations'];
      expectTrue(annotations is Map, '$name 应提供 annotations');
    }

    final patch = tools.firstWhere((tool) => tool['name'] == 'story_patch');
    final patchSchema = asMap(patch['inputSchema'], 'story_patch inputSchema');
    expectEqual(
      (asList(patchSchema['required'], 'story_patch required')).toSet(),
      <String>{'sessionId', 'baseRevision', 'requestId', 'operations'},
      'story_patch 必填字段',
    );
    final patchProperties = asMap(patchSchema['properties'], 'story_patch properties');
    final operationsSchema = asMap(
      patchProperties['operations'],
      'story_patch operations schema',
    );
    final operationItem = asMap(operationsSchema['items'], 'operations items');
    final operationProperties = asMap(operationItem['properties'], 'operations properties');
    final opEnum = asList(
      asMap(operationProperties['op'], 'op schema')['enum'],
      'op 枚举',
    ).cast<String>();
    const expectedOps = <String>[
      'set_metadata',
      'insert_scene',
      'insert_beat',
      'move',
      'duplicate',
      'remove',
      'set_marker',
      'insert_commands',
      'update_args',
      'replace_command',
      'replace_raw',
      'import_script',
      'insert_dialogues',
      'attach_asset',
      'replace_asset',
      'rename_asset',
    ];
    for (final op in expectedOps) {
      expectTrue(opEnum.contains(op), 'story_patch 应支持操作 $op');
    }

    final undo = tools.firstWhere((tool) => tool['name'] == 'story_undo');
    expectEqual(
      (asList(asMap(undo['inputSchema'], 'story_undo schema')['required'], 'story_undo required'))
          .toSet(),
      <String>{'sessionId', 'baseRevision', 'requestId'},
      'story_undo 必填字段',
    );

    final assetImport = tools.firstWhere((tool) => tool['name'] == 'asset_import');
    final importOneOf = asList(
      asMap(assetImport['inputSchema'], 'asset_import schema')['oneOf'],
      'asset_import oneOf',
    );
    final importSources = importOneOf
        .map((entry) => asList(asMap(entry, 'oneOf 项')['required'], 'oneOf required').single)
        .toSet();
    expectEqual(
      importSources,
      <String>{'attachmentRef', 'importEntryRef', 'generatedRef'},
      'asset_import 只接受三类已授权来源',
    );

    final assetPreview = tools.firstWhere((tool) => tool['name'] == 'asset_preview');
    final previewAnyOf = asList(
      asMap(assetPreview['inputSchema'], 'asset_preview schema')['anyOf'],
      'asset_preview anyOf',
    );
    final previewKeys = previewAnyOf
        .map((entry) => asList(asMap(entry, 'anyOf 项')['required'], 'anyOf required').single)
        .toSet();
    expectEqual(previewKeys, <String>{'assetRef', 'assetKey'}, 'asset_preview 引用方式');
  } finally {
    await stack.harness.close();
    await env.dispose();
  }
}

// ---------------------------------------------------------------------------
// 帧格式与 JSON-RPC 错误
// ---------------------------------------------------------------------------

Future<void> testFramingAndRpcErrors() async {
  final env = TestEnv();
  final stack = startMcp(env, env.socketPath);
  final harness = stack.harness;
  try {
    final crlfLine = '${jsonEncode(<String, Object>{'jsonrpc': '2.0', 'id': 501, 'method': 'ping'})}\r\n';
    final crlfResponse = await harness.sendRawAndWait(utf8.encode(crlfLine));
    expectEqual(crlfResponse['id'], 501, 'CRLF 行帧应被识别');
    expectEqual(asMap(crlfResponse['result'], 'CRLF ping result').isEmpty, true, 'CRLF ping 结果');

    final body = utf8.encode(
      jsonEncode(<String, Object>{
        'jsonrpc': '2.0',
        'id': 502,
        'method': 'initialize',
        'params': <String, Object>{
          'protocolVersion': kMcpProtocolVersion,
          'capabilities': <String, Object>{},
        },
      }),
    );
    final header = utf8.encode('Content-Length: ${body.length}\r\n\r\n');
    final frameBytes = <int>[...header, ...body];
    final before = harness.frames.length;
    harness.writeRaw(frameBytes.sublist(0, 9));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    harness.writeRaw(frameBytes.sublist(9));
    final contentLengthResponse = await harness.waitForFrameAfter(before);
    expectEqual(contentLengthResponse['id'], 502, 'Content-Length 帧应被识别');
    expectEqual(
      asMap(contentLengthResponse['result'], 'initialize result')['protocolVersion'],
      kMcpProtocolVersion,
      'Content-Length 帧内容',
    );

    final lowerBody = utf8.encode(
      jsonEncode(<String, Object>{'jsonrpc': '2.0', 'id': 503, 'method': 'ping'}),
    );
    final lowerFrame = <int>[
      ...utf8.encode('content-length: ${lowerBody.length}\n\n'),
      ...lowerBody,
    ];
    final lowerResponse = await harness.sendRawAndWait(lowerFrame);
    expectEqual(lowerResponse['id'], 503, '小写 content-length 帧头应被识别');

    final malformed = await harness.sendRawAndWait(utf8.encode('{broken json\n'));
    expectEqual(malformed['id'], null, '解析失败时 id 为 null');
    expectEqual(requireRpcError(malformed, -32700)['message'] is String, true, 'Parse error 说明');

    final afterMalformed = await harness.request('ping');
    expectEqual(asMap(afterMalformed['result'], 'ping result').isEmpty, true, '畸形帧后仍可继续');

    final unknownMethod = await harness.request('resources/list');
    requireRpcError(unknownMethod, -32601);

    final unknownTool = await harness.callTool('file_read', <String, dynamic>{
      'path': 'C:/secret.txt',
    });
    expectEqual(requireRpcError(unknownTool, -32602)['code'], -32602, '未知工具');

    final missingName = await harness.request('tools/call', params: <String, dynamic>{});
    requireRpcError(missingName, -32602);

    final badArguments = await harness.request(
      'tools/call',
      params: <String, dynamic>{'name': 'story_status', 'arguments': <dynamic>[]},
    );
    requireRpcError(badArguments, -32602);

    final nonStringMethod = await harness.sendAndAwaitId(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 601,
      'method': 123,
    });
    requireRpcError(nonStringMethod, -32600);

    final wrongJsonRpc = await harness.sendAndAwaitId(<String, dynamic>{
      'jsonrpc': '1.0',
      'id': 602,
      'method': 'ping',
    });
    requireRpcError(wrongJsonRpc, -32600);

    final framesBeforeUnknownNotification = harness.frames.length;
    await harness.notify('notifications/whatever', params: <String, dynamic>{'value': '中文'});
    expectEqual(
      harness.frames.length,
      framesBeforeUnknownNotification,
      '未知通知不应回包',
    );

    for (final frame in harness.frames) {
      expectEqual(frame['jsonrpc'], '2.0', 'stdout 帧协议版本');
    }
  } finally {
    await harness.close();
    await env.dispose();
  }
}

// ---------------------------------------------------------------------------
// 运行中的宿主：只读工具与中文透传
// ---------------------------------------------------------------------------

Future<void> testReadOnlyToolsChinese() async {
  final app = FakeDesktopApp();
  await withHost((env, host, harness, client) async {
    final status = await harness.callTool('story_status');
    final statusResult = asMap(status['result'], 'story_status result');
    expectEqual(statusResult['isError'], false, 'story_status 不应报错');
    final statusStructured = asMap(statusResult['structuredContent'], 'story_status structured');
    expectEqual(statusStructured['running'], true, '应用应在运行');
    expectEqual(statusStructured['writable'], true, '创作会话可写');
    expectTrue(
      _cjkPattern.hasMatch(asMap(asList(statusResult['content'], 'status content').first, 'status text')['text'] as String),
      'story_status 文本应为中文',
    );

    final open = await harness.callTool('story_open', <String, dynamic>{
      'mode': 'new',
      'title': '测试副本：中文标题',
    });
    final openStructured = asMap(
      asMap(open['result'], 'story_open result')['structuredContent'],
      'story_open structured',
    );
    expectEqual(openStructured['sessionId'], FakeDesktopApp.sessionId, '会话标识');
    expectEqual(openStructured['title'], '测试副本：中文标题', '中文标题应原样透传');
    expectEqual(openStructured['writable'], true, '返回可写范围');
    final openParams = host.receivedRequests.last['params'] as Map;
    expectEqual(openParams['title'], '测试副本：中文标题', '宿主应收到中文参数');

    final read = await harness.callTool('story_read', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
      'view': 'detail',
      'range': <String, dynamic>{'sceneRef': '第一幕·序幕'},
    });
    final readResult = asMap(read['result'], 'story_read result');
    expectEqual(readResult['isError'], false, 'story_read 不应报错');
    final readText = asMap(asList(readResult['content'], 'read content').first, 'read text')['text'] as String;
    expectTrue(readText.contains('第一幕·序幕'), '文本摘要应包含中文场景引用');
    final readStructured = asMap(readResult['structuredContent'], 'story_read structured');
    expectEqual(readStructured['view'], 'detail', '读取视图');
    expectEqual(
      asMap(readStructured['range'], 'read range')['sceneRef'],
      '第一幕·序幕',
      '中文引用应原样透传',
    );
    final beats = asList(readStructured['beats'], 'read beats');
    final firstBeat = asMap(beats.first, 'first beat');
    expectEqual(firstBeat['title'], '开场白', '分镜标题');
    expectEqual(
      asList(firstBeat['lines'], 'beat lines').last,
      '阿米娅：请多指教。',
      '中文台词透传',
    );
    final readParams = host.receivedRequests.last['params'] as Map;
    expectEqual(readParams['view'], 'detail', '宿主收到 view');
    expectEqual(
      (readParams['range'] as Map)['sceneRef'],
      '第一幕·序幕',
      '宿主收到中文引用',
    );

    final catalog = await harness.callTool('command_catalog', <String, dynamic>{
      'keyword': '对白',
      'includeExamples': true,
    });
    final catalogStructured = asMap(
      asMap(catalog['result'], 'catalog result')['structuredContent'],
      'catalog structured',
    );
    final catalogItems = asList(catalogStructured['items'], 'catalog items');
    expectEqual(catalogItems.length, 1, '关键词过滤结果');
    final catalogItem = asMap(catalogItems.first, 'catalog item');
    expectEqual(catalogItem['command'], 'dialog', '指令名');
    expectTrue(
      _cjkPattern.hasMatch(catalogItem['name'] as String),
      '指令名称应为中文',
    );
    expectTrue(
      asList(catalogItem['examples'], 'examples').first.toString().contains('阿米娅'),
      '示例应包含中文对白',
    );

    final search = await harness.callTool('asset_search', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
      'keyword': '阿米娅',
      'types': <String>['portrait'],
    });
    final searchStructured = asMap(
      asMap(search['result'], 'search result')['structuredContent'],
      'search structured',
    );
    final searchItems = asList(searchStructured['items'], 'search items');
    expectEqual(searchItems.length, 1, '素材搜索过滤');
    expectEqual(
      asMap(searchItems.first, 'search item')['name'],
      '阿米娅 默认立绘',
      '素材中文名',
    );

    final import = await harness.callTool('asset_import', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
      'attachmentRef': 'attachment-1',
      'usage': 'portrait',
      'displayName': '凯尔希 立绘',
    });
    final importStructured = asMap(
      asMap(import['result'], 'import result')['structuredContent'],
      'import structured',
    );
    expectEqual(importStructured['usage'], 'portrait', '素材用途');
    expectEqual(importStructured['displayName'], '凯尔希 立绘', '中文显示名');
    expectEqual(
      asMap(importStructured['quota'], 'quota')['limit'],
      100,
      '导入配额',
    );

    final validate = await harness.callTool('story_validate', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
      'targetFormat': 'export',
      'route': <String>['选择阿米娅', '选择凯尔希'],
    });
    final validateStructured = asMap(
      asMap(validate['result'], 'validate result')['structuredContent'],
      'validate structured',
    );
    expectEqual(validateStructured['targetFormat'], 'export', '预检目标格式');
    expectEqual(
      asMap(validateStructured['summary'], 'validate summary')['errors'],
      0,
      '预检错误数',
    );
    expectEqual(
      asMap(asList(validateStructured['issues'], 'validate issues').first, 'issue')['severity'],
      'info',
      '问题分级',
    );

    final focus = await harness.callTool('story_focus', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
      'beatRef': 'beat-1',
      'commandRef': 'command-1',
    });
    final focusStructured = asMap(
      asMap(focus['result'], 'focus result')['structuredContent'],
      'focus structured',
    );
    expectEqual(focusStructured['focused'], false, '后台时不抢焦点');
    expectEqual(focusStructured['reason'], 'app_in_background', '定位状态');
    expectEqual(focusStructured['commandRef'], 'command-1', '定位引用');

    expectTrue(client.isConnected, '工具调用后仍保持连接');
    expectTrue(host.receivedHellos.length == 1, '同一 MCP 会话只握手一次');
  }, handler: app.handle);
}

Future<void> testImageContent() async {
  final app = FakeDesktopApp();
  await withHost((env, host, harness, client) async {
    final preview = await harness.callTool('asset_preview', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
      'assetRef': 'asset-ref-portrait-1',
      'size': 1,
    });
    final result = asMap(preview['result'], 'asset_preview result');
    expectEqual(result['isError'], false, 'asset_preview 不应报错');
    final content = asList(result['content'], 'asset_preview content');
    expectEqual(content.length, 2, '应包含文本与图片两项');
    final textItem = asMap(content.first, 'text item');
    expectEqual(textItem['type'], 'text', '首项类型');
    expectTrue((textItem['text'] as String).contains('阿米娅'), '图片文字说明');
    final imageItem = asMap(content.last, 'image item');
    expectEqual(imageItem['type'], 'image', '图片内容类型');
    expectEqual(imageItem['mimeType'], 'image/png', '图片 MIME');
    expectEqual(imageItem['data'], kTinyPngBase64, '图片 base64 应原样透传');
    final bytes = base64Decode(imageItem['data'] as String);
    expectTrue(bytes.length > 8, 'PNG 字节长度');
    for (var index = 0; index < _pngSignature.length; index++) {
      expectEqual(bytes[index], _pngSignature[index], 'PNG 签名第 $index 字节');
    }
    final structured = asMap(result['structuredContent'], 'asset_preview structured');
    expectEqual(structured['imageApproved'], true, '图片已获准外发');
    expectEqual(structured['width'], 1, '缩略图宽度');
    expectEqual(structured['decodeStatus'], 'ok', '解码状态');
  }, handler: app.handle);

  final filteringHandler = (String method, Map<String, dynamic> params) async {
    return <String, dynamic>{
      'text': '素材预览：未获准外发图片，仅返回文字。',
      'structured': <String, dynamic>{'imageApproved': false, 'decodeStatus': 'ok'},
      'isError': false,
      'images': <Map<String, dynamic>>[
        <String, dynamic>{'data': kTinyPngBase64, 'mimeType': 'application/octet-stream'},
        <String, dynamic>{'data': '', 'mimeType': 'image/png'},
        <String, dynamic>{'data': kTinyPngBase64, 'mimeType': 'image/jpeg'},
      ],
    };
  };
  await withHost((env, host, harness, client) async {
    final preview = await harness.callTool('asset_preview', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
      'assetKey': r'char_002_amiya#1',
    });
    final result = asMap(preview['result'], 'filtered result');
    final content = asList(result['content'], 'filtered content');
    expectEqual(content.length, 1, '非图片 MIME 与空数据必须被过滤');
    expectEqual(asMap(content.first, 'filtered text')['type'], 'text', '仅保留文本');
    expectEqual(
      asMap(result['structuredContent'], 'filtered structured')['imageApproved'],
      false,
      '未获准外发时结构化标记',
    );
  }, handler: filteringHandler);
}

// ---------------------------------------------------------------------------
// story_patch / story_undo
// ---------------------------------------------------------------------------

Future<void> testPatchAndUndo() async {
  final app = FakeDesktopApp();
  final operations = <Map<String, dynamic>>[
    <String, dynamic>{
      'op': 'insert_commands',
      'beatRef': 'beat-1',
      'after': 'beat-1',
      'commands': <Map<String, dynamic>>[
        <String, dynamic>{
          'tag': 'dialog',
          'args': <String, String>{'speaker': '阿米娅', 'text': '博士，早上好。'},
        },
      ],
    },
  ];

  await withHost((env, host, harness, client) async {
    final dryRun = await harness.callTool('story_patch', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
      'baseRevision': 0,
      'requestId': 'patch-dry-1',
      'dryRun': true,
      'operations': operations,
    });
    final dryStructured = asMap(
      asMap(dryRun['result'], 'dry run result')['structuredContent'],
      'dry run structured',
    );
    expectEqual(dryStructured['dryRun'], true, '预演标记');
    expectEqual(dryStructured['revision'], 0, '预演不推进版本');
    expectEqual(app.revision, 0, '宿主版本不变');
    final dryText = asMap(
      asList(asMap(dryRun['result'], 'dry run result')['content'], 'dry content').first,
      'dry text',
    )['text'] as String;
    expectTrue(dryText.contains('预演通过'), '预演文本');

    final applied = await harness.callTool('story_patch', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
      'baseRevision': 0,
      'requestId': 'patch-apply-1',
      'operations': operations,
    });
    final appliedResult = asMap(applied['result'], 'applied result');
    expectEqual(appliedResult['isError'], false, '应用修改不应报错');
    final appliedStructured = asMap(
      appliedResult['structuredContent'],
      'applied structured',
    );
    expectEqual(appliedStructured['revision'], 1, '应用后版本推进');
    expectEqual(appliedStructured['requestId'], 'patch-apply-1', '请求标识');
    expectEqual(app.revision, 1, '宿主版本推进');
    final appliedText = asMap(
      asList(appliedResult['content'], 'applied content').first,
      'applied text',
    )['text'] as String;
    expectTrue(appliedText.contains('已应用'), '应用文本');

    final retried = await harness.callTool('story_patch', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
      'baseRevision': 0,
      'requestId': 'patch-apply-1',
      'operations': operations,
    });
    final retriedStructured = asMap(
      asMap(retried['result'], 'retried result')['structuredContent'],
      'retried structured',
    );
    expectEqual(retriedStructured['revision'], 1, '同号同内容重发返回原结果');
    expectEqual(app.revision, 1, '重发不应再次推进版本');
    expectEqual(app.appliedBatches.length, 1, '重发不应产生第二个批次');
    final patchRequestCount = host.receivedRequests
        .where((frame) => frame['method'] == 'story_patch')
        .length;
    expectEqual(patchRequestCount, 3, '宿主应收到 3 次 story_patch 请求');

    final conflictingPayload = <Map<String, dynamic>>[
      <String, dynamic>{'op': 'remove', 'beatRef': 'beat-1'},
    ];
    final mismatch = await harness.callTool('story_patch', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
      'baseRevision': 0,
      'requestId': 'patch-apply-1',
      'operations': conflictingPayload,
    });
    final mismatchStructured = requireToolError(mismatch, 'IDEMPOTENCY_CONFLICT');
    expectTrue(
      (mismatchStructured['suggestedAction'] as String).contains('requestId'),
      '建议动作应提示生成新 requestId',
    );
    expectEqual(app.revision, 1, '冲突不应推进版本');

    final stale = await harness.callTool('story_patch', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
      'baseRevision': 0,
      'requestId': 'patch-stale-1',
      'operations': <Map<String, dynamic>>[
        <String, dynamic>{'op': 'set_marker', 'beatRef': 'beat-1', 'note': '中文标记'},
      ],
    });
    final staleStructured = requireToolError(stale, ArkErrorCode.revisionConflict);
    final staleDetails = asMap(staleStructured['details'], 'version conflict details');
    expectEqual(staleDetails['currentRevision'], 1, '冲突详情应包含当前版本');
    expectEqual(staleDetails['baseRevision'], 0, '冲突详情应包含请求版本');
    expectEqual(
      staleStructured['suggestedAction'],
      '请先用 story_read 读取最新版本，再重新规划修改。',
      '宿主建议动作优先',
    );

    final diff = await harness.callTool('story_read', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
      'view': 'diff',
      'compareRevision': 0,
    });
    final diffStructured = asMap(
      asMap(diff['result'], 'diff result')['structuredContent'],
      'diff structured',
    );
    expectEqual(diffStructured['view'], 'diff', '差异视图');
    expectEqual(diffStructured['compareRevision'], 0, '对比版本');

    final undo = await harness.callTool('story_undo', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
      'baseRevision': 1,
      'requestId': 'undo-1',
      'targetRequestId': 'patch-apply-1',
    });
    final undoResult = asMap(undo['result'], 'undo result');
    expectEqual(undoResult['isError'], false, '撤销不应报错');
    final undoStructured = asMap(undoResult['structuredContent'], 'undo structured');
    expectEqual(undoStructured['revision'], 2, '撤销推进版本');
    expectEqual(undoStructured['undoneRequestId'], 'patch-apply-1', '撤销目标批次');
    expectEqual(app.revision, 2, '宿主版本推进');
    expectEqual(app.appliedBatches.length, 0, '批次已撤销');
    final undoText = asMap(
      asList(undoResult['content'], 'undo content').first,
      'undo text',
    )['text'] as String;
    expectTrue(undoText.contains('已撤销'), '撤销文本');

    final staleUndo = await harness.callTool('story_undo', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
      'baseRevision': 1,
      'requestId': 'undo-2',
    });
    requireToolError(staleUndo, ArkErrorCode.revisionConflict);

    final nothingToUndo = await harness.callTool('story_undo', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
      'baseRevision': 2,
      'requestId': 'undo-3',
    });
    requireToolError(nothingToUndo, 'UNDO_UNAVAILABLE');
    expectEqual(app.revision, 2, '失败的撤销不推进版本');
  }, handler: app.handle);
}

// ---------------------------------------------------------------------------
// 长任务与证据
// ---------------------------------------------------------------------------

Future<void> testJobsAndEvidence() async {
  final app = FakeDesktopApp();
  await withHost((env, host, harness, client) async {
    final preview = await harness.callTool('story_preview', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
      'revision': 0,
      'profile': 'playback',
      'samples': <Map<String, dynamic>>[
        <String, dynamic>{'commandRef': 'beat-1', 'offsetMs': <int>[0, 500, -120]},
      ],
      'evidence': <String>['trace', 'contactSheet', 'audioEvents'],
    });
    final previewResult = asMap(preview['result'], 'preview result');
    expectEqual(previewResult['isError'], false, '创建试播任务不应报错');
    final previewStructured = asMap(
      previewResult['structuredContent'],
      'preview structured',
    );
    expectEqual(previewStructured['jobId'], 'job-1', '任务标识');
    expectEqual(previewStructured['status'], 'queued', '初始状态');
    final previewParams = host.receivedRequests.last['params'] as Map;
    expectEqual(
      ((previewParams['samples'] as List).first as Map)['offsetMs'],
      <int>[0, 500, -120],
      '取样参数应原样转发',
    );
    final previewText = asMap(
      asList(previewResult['content'], 'preview content').first,
      'preview text',
    )['text'] as String;
    expectTrue(previewText.contains('job-1'), '任务文本应包含任务号');

    final running = await harness.callTool('story_job', <String, dynamic>{
      'jobId': 'job-1',
    });
    final runningStructured = asMap(
      asMap(running['result'], 'running result')['structuredContent'],
      'running structured',
    );
    expectEqual(runningStructured['status'], 'running', '第一次查询仍在运行');
    expectEqual(
      asMap(runningStructured['progress'], 'running progress')['percent'],
      50,
      '进度百分比',
    );

    final done = await harness.callTool('story_job', <String, dynamic>{
      'jobId': 'job-1',
      'action': 'status',
      'waitMs': 0,
    });
    final doneStructured = asMap(
      asMap(done['result'], 'done result')['structuredContent'],
      'done structured',
    );
    expectEqual(doneStructured['status'], 'done', '任务完成');
    expectEqual(doneStructured['reportId'], 'report-job-1', '报告号');
    expectTrue(
      _cjkPattern.hasMatch(doneStructured['message'] as String),
      '完成摘要应为中文',
    );

    final evidence = await harness.callTool('evidence_read', <String, dynamic>{
      'reportId': 'report-job-1',
      'includeImage': true,
      'timeRange': <String, dynamic>{'fromMs': 0, 'toMs': 600},
    });
    final evidenceResult = asMap(evidence['result'], 'evidence result');
    expectEqual(evidenceResult['isError'], false, '读取证据不应报错');
    final evidenceContent = asList(evidenceResult['content'], 'evidence content');
    expectEqual(evidenceContent.length, 2, '证据应包含文本与原尺寸帧');
    final frameItem = asMap(evidenceContent.last, 'evidence image');
    expectEqual(frameItem['type'], 'image', '原尺寸帧类型');
    expectEqual(frameItem['mimeType'], 'image/png', '原尺寸帧 MIME');
    final evidenceStructured = asMap(
      evidenceResult['structuredContent'],
      'evidence structured',
    );
    expectEqual(evidenceStructured['stale'], false, '报告仍有效');
    expectEqual(
      asMap(asList(evidenceStructured['trace'], 'trace').first, 'trace item')['detail'],
      '中文轨迹：开场对白',
      '轨迹中文详情',
    );

    final staleReport = await harness.callTool('evidence_read', <String, dynamic>{
      'reportId': 'report-stale',
    });
    final staleStructured = requireToolError(staleReport, ArkErrorCode.reportStale);
    expectTrue(
      (staleStructured['suggestedAction'] as String).contains('story_preview'),
      '过期报告应建议重新试播',
    );

    final secondPreview = await harness.callTool('story_preview', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
    });
    final secondStructured = asMap(
      asMap(secondPreview['result'], 'second preview result')['structuredContent'],
      'second preview structured',
    );
    expectEqual(secondStructured['jobId'], 'job-2', '第二个任务号');

    final cancelled = await harness.callTool('story_job', <String, dynamic>{
      'jobId': 'job-2',
      'action': 'cancel',
    });
    final cancelledStructured = asMap(
      asMap(cancelled['result'], 'cancel result')['structuredContent'],
      'cancel structured',
    );
    expectEqual(cancelledStructured['status'], 'cancelled', '任务已取消');
    expectTrue(
      (cancelledStructured['message'] as String).contains('取消'),
      '取消说明应为中文',
    );

    final unknownJob = await harness.callTool('story_job', <String, dynamic>{
      'jobId': 'job-does-not-exist',
    });
    requireToolError(unknownJob, ArkErrorCode.jobNotFound);
  }, handler: app.handle);
}

// ---------------------------------------------------------------------------
// 版本、授权与传输故障
// ---------------------------------------------------------------------------

Future<void> testVersionMismatch() async {
  final app = FakeDesktopApp();
  await withHost((env, host, harness, client) async {
    final status = await harness.callTool('story_status');
    final structured = requireToolError(status, ArkErrorCode.versionMismatch);
    expectEqual(structured['hostApiVersion'], '2.3.0', '宿主接口版本');
    expectEqual(structured['clientApiVersion'], kIpcApiVersion, '客户端接口版本');
    expectEqual(structured['versionCompatible'], false, '版本不兼容标记');
    expectEqual(structured['running'], true, '仅诊断时仍报告应用在运行');
    expectEqual(structured['clientVersion'], '1.0.0', '客户端版本');
    expectTrue(
      (structured['suggestedAction'] as String).contains('匹配版本'),
      '版本不匹配建议',
    );

    final read = await harness.callTool('story_read', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
    });
    final readStructured = requireToolError(read, ArkErrorCode.versionMismatch);
    expectTrue(
      (readStructured['suggestedAction'] as String).contains('story_status'),
      '非诊断工具应提示仅允许 story_status',
    );

    final patch = await harness.callTool('story_patch', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
      'baseRevision': 0,
      'requestId': 'blocked-1',
      'operations': <Map<String, dynamic>>[
        <String, dynamic>{'op': 'insert_beat'},
      ],
    });
    requireToolError(patch, ArkErrorCode.versionMismatch);

    expectEqual(host.receivedRequests.length, 0, '版本不匹配时不得转发任何工具请求');
    expectEqual(host.receivedHellos.length, 1, '只握手一次');
    expectEqual(app.revision, 0, '宿主版本未变化');
  }, handler: app.handle, apiVersion: '2.3.0');

  final refusingHost = FakeDesktopApp();
  await withHost((env, host, harness, client) async {
      final status = await harness.callTool('story_status');
      final structured = requireToolError(status, ArkErrorCode.versionMismatch);
      expectEqual(structured['hostApiVersion'], '0.9.0', '旧版本宿主');
      expectEqual(structured['suggestedAction'], '请更新桌面应用后重试。', '宿主建议动作优先');
      expectEqual(host.receivedRequests.length, 0, '不得转发工具请求');
    },
    handler: refusingHost.handle,
    helloOk: false,
    apiVersion: '0.9.0',
    helloError: <String, dynamic>{
      'code': ArkErrorCode.versionMismatch,
      'message': '宿主接口版本过旧',
      'hint': '请更新桌面应用后重试。',
    },
  );
}

Future<void> testUnauthorizedHandshake() async {
  final app = FakeDesktopApp();
  const token = 'secret-pairing-token';
  await withHost((env, host, harness, client) async {
      final status = await harness.callTool('story_status');
      final structured = requireToolError(status, ArkErrorCode.unauthorized);
      expectEqual(structured['suggestedAction'], '请在桌面应用中重新授权本客户端。', '授权建议');
      expectTrue(
        (structured['message'] as String).contains('配对令牌无效'),
        '授权失败说明',
      );
      expectEqual(host.receivedRequests.length, 0, '未授权时不得转发工具请求');
      expectEqual(host.receivedHellos.length, 1, '已尝试握手一次');
      final hello = host.receivedHellos.first;
      expectEqual(hello['token'], token, '握手应携带配对令牌');
      expectEqual(hello['clientName'], '测试客户端', '握手应报告客户端名称');
      expectEqual(hello['protocol'], kIpcProtocolName, '握手协议名');
      expectEqual(hello['apiVersion'], kIpcApiVersion, '握手接口版本');
      for (final log in env.clientLogs) {
        expectTrue(!log.contains(token), '诊断日志不得包含令牌');
      }
      for (final log in harness.logs) {
        expectTrue(!log.contains(token), 'MCP 日志不得包含令牌');
      }
    },
    handler: app.handle,
    helloOk: false,
    token: token,
    helloError: <String, dynamic>{
      'code': ArkErrorCode.unauthorized,
      'message': '配对令牌无效',
      'hint': '请在桌面应用中重新授权本客户端。',
    },
  );
}

Future<void> testDisconnectNoReplay() async {
  final app = FakeDesktopApp();
  await withHost((env, host, harness, client) async {
      final operations = <Map<String, dynamic>>[
        <String, dynamic>{'op': 'insert_beat', 'sceneRef': 'scene-1'},
      ];
      final failed = await harness.callTool('story_patch', <String, dynamic>{
        'sessionId': FakeDesktopApp.sessionId,
        'baseRevision': 0,
        'requestId': 'patch-drop-1',
        'operations': operations,
      });
      final structured = requireToolError(failed, ArkErrorCode.hostDisconnected);
      expectTrue(
        (structured['suggestedAction'] as String).contains('不会自动重放'),
        '断线建议应说明不自动重放',
      );
      expectTrue(
        (structured['suggestedAction'] as String).contains('story_read'),
        '断线建议应提示先读取最新版本',
      );
      final patchCalls = host.receivedRequests
          .where((frame) => frame['method'] == 'story_patch')
          .length;
      expectEqual(patchCalls, 1, '断线后不得自动重发写操作');
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expectEqual(
        host.receivedRequests.where((frame) => frame['method'] == 'story_patch').length,
        1,
        '等待后仍不应出现重放',
      );
      expectEqual(app.revision, 0, '宿主未应用任何修改');

      final status = await harness.callTool('story_status');
      final statusResult = asMap(status['result'], 'reconnected status');
      expectEqual(statusResult['isError'], false, '重新握手后诊断可用');
      expectTrue(host.connectionCount >= 2, '应建立新的本机连接');
      expectTrue(host.receivedHellos.length >= 2, '应重新握手');

      await host.stop();
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (client.isConnected && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final offline = await harness.callTool('story_status');
      final offlineStructured = requireToolError(offline, ArkErrorCode.appNotRunning);
      expectEqual(offlineStructured['retryable'], true, '应用退出后可重试');
    },
    handler: app.handle,
    dropOnMethods: <String>{'story_patch'},
  );
}

Future<void> testRequestTimeout() async {
  final app = FakeDesktopApp();
  await withHost((env, host, harness, client) async {
      final response = await harness.callTool('story_read', <String, dynamic>{
        'sessionId': FakeDesktopApp.sessionId,
      });
      final structured = requireToolError(response, ArkErrorCode.hostTimeout);
      expectTrue(
        (structured['suggestedAction'] as String).contains('不要自动重放'),
        '超时建议应说明不要自动重放',
      );
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (host.receivedCancels.isEmpty && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expectTrue(host.receivedCancels.isNotEmpty, '超时后应向宿主发送取消帧');
      final readCalls = host.receivedRequests
          .where((frame) => frame['method'] == 'story_read')
          .length;
      expectEqual(readCalls, 1, '超时后不得自动重发请求');
    },
    handler: app.handle,
    neverRespondOnMethods: <String>{'story_read'},
    requestTimeout: const Duration(milliseconds: 250),
  );
}

Future<void> testCancellationNotification() async {
  final app = FakeDesktopApp();
  await withHost((env, host, harness, client) async {
      const mcpRequestId = 42;
      harness.sendFrame(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': mcpRequestId,
        'method': 'tools/call',
        'params': <String, dynamic>{
          'name': 'story_preview',
          'arguments': <String, dynamic>{'sessionId': FakeDesktopApp.sessionId},
        },
      });
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (!host.receivedRequests.any((frame) => frame['method'] == 'story_preview') &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expectTrue(
        host.receivedRequests.any((frame) => frame['method'] == 'story_preview'),
        '宿主应收到 story_preview 请求',
      );
      final previewRequest = host.receivedRequests.last;

      await harness.notify(
        'notifications/cancelled',
        params: <String, dynamic>{'requestId': mcpRequestId, 'reason': '测试取消'},
      );
      final cancelDeadline = DateTime.now().add(const Duration(seconds: 2));
      while (!host.receivedCancels.contains(previewRequest['id']) &&
          DateTime.now().isBefore(cancelDeadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expectTrue(
        host.receivedCancels.contains(previewRequest['id']),
        '宿主应收到对应的取消帧',
      );

      await Future<void>.delayed(const Duration(milliseconds: 200));
      expectTrue(
        !harness.frames.any((frame) => frame['id'] == mcpRequestId),
        '被取消的请求不应再返回响应',
      );

      final ping = await harness.request('ping');
      expectEqual(asMap(ping['result'], 'ping result').isEmpty, true, '取消后服务仍可用');
      expectEqual(client.isConnected, true, '取消不应断开连接');
    },
    handler: app.handle,
    neverRespondOnMethods: <String>{'story_preview'},
  );
}

Future<void> testCustomErrorPassthrough() async {
  Future<Map<String, dynamic>> customHandler(
    String method,
    Map<String, dynamic> params,
  ) async {
    throw const IpcException(
      'HOST_CUSTOM_ERROR',
      '宿主自定义错误：素材索引正在重建',
      hint: '请稍后重试，或先在应用内完成素材重建。',
      retryable: true,
      details: <String, dynamic>{'stage': 'rebuilding', 'attempt': 2},
    );
  }

  await withHost((env, host, harness, client) async {
    final response = await harness.callTool('asset_search', <String, dynamic>{
      'sessionId': FakeDesktopApp.sessionId,
      'keyword': '阿米娅',
    });
    final structured = requireToolError(response, 'HOST_CUSTOM_ERROR');
    expectEqual(structured['retryable'], true, '自定义错误可重试标记');
    expectEqual(structured['suggestedAction'], '请稍后重试，或先在应用内完成素材重建。', '自定义建议动作');
    final details = asMap(structured['details'], '自定义错误详情');
    expectEqual(details['stage'], 'rebuilding', '错误详情字段');
    expectEqual(details['attempt'], 2, '错误详情数值');
  }, handler: customHandler);
}

// ---------------------------------------------------------------------------
// 测试基础设施
// ---------------------------------------------------------------------------

class TestEnv {
  TestEnv() : dir = Directory.systemTemp.createTempSync('arkarchive-mcp-test-');

  final Directory dir;
  final List<String> clientLogs = <String>[];

  String get socketPath => '${dir.path}${Platform.pathSeparator}mock-host.sock';

  Future<void> dispose() async {
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } on FileSystemException {
      // 临时目录清理失败不影响测试结论。
    }
  }
}

typedef HostRequestHandler =
    Future<Map<String, dynamic>> Function(String method, Map<String, dynamic> params);

class MockIpcHost {
  MockIpcHost(
    this.socketPath, {
    this.apiVersion = kIpcApiVersion,
    this.hostVersion = '2.0.0',
    this.hostName = '方舟档案室（测试宿主）',
    this.helloOk = true,
    this.helloError,
    this.closeOnHello = false,
    this.handler,
    Set<String>? dropOnMethods,
    Set<String>? neverRespondOnMethods,
  }) : dropOnMethods = dropOnMethods ?? <String>{},
       neverRespondOnMethods = neverRespondOnMethods ?? <String>{};

  final String socketPath;
  final String apiVersion;
  final String hostVersion;
  final String hostName;
  final bool helloOk;
  final Map<String, dynamic>? helloError;
  final bool closeOnHello;
  final HostRequestHandler? handler;
  final Set<String> dropOnMethods;
  final Set<String> neverRespondOnMethods;

  ServerSocket? _server;
  final List<Socket> _sockets = <Socket>[];
  final List<Map<String, dynamic>> receivedHellos = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> receivedRequests = <Map<String, dynamic>>[];
  final List<Object?> receivedCancels = <Object?>[];
  final List<String> malformedFrames = <String>[];
  int connectionCount = 0;

  Future<void> start() async {
    final existing = File(socketPath);
    if (existing.existsSync()) {
      try {
        existing.deleteSync();
      } on FileSystemException {
        // 残留 socket 文件会在绑定失败时暴露为测试错误。
      }
    }
    final server = await ServerSocket.bind(
      InternetAddress(socketPath, type: InternetAddressType.unix),
      0,
    );
    _server = server;
    server.listen(
      _handleConnection,
      onError: (Object error) => malformedFrames.add('server error: $error'),
      cancelOnError: false,
    );
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    for (final socket in _sockets.toList(growable: false)) {
      socket.destroy();
    }
    _sockets.clear();
    await server?.close();
    final socketFile = File(socketPath);
    try {
      if (socketFile.existsSync()) socketFile.deleteSync();
    } on FileSystemException {
      // Windows 上 socket 文件可能仍被内核占用，交给临时目录清理。
    }
  }

  void _handleConnection(Socket socket) {
    connectionCount += 1;
    _sockets.add(socket);
    final decoder = JsonFrameDecoder();
    socket.listen(
      (data) {
        for (final event in decoder.add(data)) {
          if (event is JsonFrameMessage) {
            _handleFrame(socket, event.message);
          } else if (event is JsonFrameMalformed) {
            malformedFrames.add(event.error);
          }
        }
      },
      onError: (Object error) => malformedFrames.add('socket error: $error'),
      onDone: () {
        _sockets.remove(socket);
        socket.destroy();
      },
      cancelOnError: false,
    );
  }

  void _handleFrame(Socket socket, Map<String, dynamic> frame) {
    final type = frame['type'];
    if (type == 'hello') {
      receivedHellos.add(frame);
      if (closeOnHello) {
        _sockets.remove(socket);
        socket.destroy();
        return;
      }
      final ack = <String, dynamic>{
        'type': 'hello_ack',
        'id': frame['id'],
        'ok': helloOk,
        'apiVersion': apiVersion,
      };
      if (helloOk) {
        ack['hostVersion'] = hostVersion;
        ack['hostName'] = hostName;
        ack['sessionId'] = 'host-session-1';
        ack['capabilities'] = <String, dynamic>{
          'tools': true,
          'read': true,
          'write': true,
          'images': true,
        };
      } else {
        ack['error'] =
            helloError ??
            <String, dynamic>{
              'code': ArkErrorCode.unauthorized,
              'message': '测试宿主拒绝握手',
              'hint': '请在应用内重新授权本客户端。',
            };
      }
      _send(socket, ack);
      return;
    }
    if (type == 'request') {
      receivedRequests.add(frame);
      final method = frame['method'];
      final id = frame['id'];
      if (method is! String || id is! String) return;
      final params = frame['params'] is Map
          ? Map<String, dynamic>.from(frame['params'] as Map)
          : <String, dynamic>{};
      if (dropOnMethods.contains(method)) {
        _sockets.remove(socket);
        socket.destroy();
        return;
      }
      if (neverRespondOnMethods.contains(method)) return;
      unawaited(() async {
        try {
          final result = await (handler ?? _fallbackHandler)(method, params);
          _send(socket, <String, dynamic>{
            'type': 'response',
            'id': id,
            'ok': true,
            'result': result,
          });
        } on IpcException catch (error) {
          _send(socket, <String, dynamic>{
            'type': 'response',
            'id': id,
            'ok': false,
            'error': <String, dynamic>{
              'code': error.code,
              'message': error.message,
              if (error.hint != null) 'hint': error.hint,
              'retryable': error.retryable,
              if (error.details != null) 'details': error.details,
            },
          });
        } on Object catch (error) {
          _send(socket, <String, dynamic>{
            'type': 'response',
            'id': id,
            'ok': false,
            'error': <String, dynamic>{
              'code': ArkErrorCode.internalError,
              'message': '测试宿主内部异常：$error',
              'retryable': false,
            },
          });
        }
      }());
      return;
    }
    if (type == 'cancel') {
      receivedCancels.add(frame['id']);
    }
  }

  Future<Map<String, dynamic>> _fallbackHandler(
    String method,
    Map<String, dynamic> params,
  ) async {
    throw IpcException(
      ArkErrorCode.invalidArgument,
      '测试宿主未实现方法：$method',
      hint: '请使用测试宿主支持的 MCP 工具。',
    );
  }

  void _send(Socket socket, Map<String, dynamic> frame) {
    try {
      socket.add(encodeNdjsonFrame(frame));
    } on Object catch (error) {
      malformedFrames.add('send failed: $error');
    }
  }
}

Future<void> withHost(
  Future<void> Function(
    TestEnv env,
    MockIpcHost host,
    McpHarness harness,
    ArkarchiveIpcClient client,
  )
  body, {
  HostRequestHandler? handler,
  String apiVersion = kIpcApiVersion,
  bool helloOk = true,
  Map<String, dynamic>? helloError,
  bool closeOnHello = false,
  Set<String>? dropOnMethods,
  Set<String>? neverRespondOnMethods,
  Duration requestTimeout = const Duration(seconds: 5),
  String? token,
  String clientName = '测试客户端',
}) async {
  final env = TestEnv();
  final host = MockIpcHost(
    env.socketPath,
    apiVersion: apiVersion,
    helloOk: helloOk,
    helloError: helloError,
    closeOnHello: closeOnHello,
    handler: handler,
    dropOnMethods: dropOnMethods,
    neverRespondOnMethods: neverRespondOnMethods,
  );
  final client = ArkarchiveIpcClient(
    socketPath: env.socketPath,
    token: token,
    clientName: clientName,
    connectTimeout: const Duration(seconds: 2),
    handshakeTimeout: const Duration(seconds: 2),
    requestTimeout: requestTimeout,
    log: env.clientLogs.add,
  );
  final harness = McpHarness(client: client, requestTimeout: requestTimeout);
  try {
    await host.start();
    harness.start();
    await body(env, host, harness, client);
  } finally {
    await harness.close();
    await host.stop();
    await env.dispose();
  }
}

({ArkarchiveIpcClient client, McpHarness harness}) startMcp(
  TestEnv env,
  String socketPath, {
  Duration requestTimeout = const Duration(seconds: 5),
  String? token,
  String clientName = '测试客户端',
}) {
  final client = ArkarchiveIpcClient(
    socketPath: socketPath,
    token: token,
    clientName: clientName,
    connectTimeout: const Duration(milliseconds: 500),
    handshakeTimeout: const Duration(milliseconds: 500),
    requestTimeout: requestTimeout,
    log: env.clientLogs.add,
  );
  final harness = McpHarness(client: client, requestTimeout: requestTimeout);
  harness.start();
  return (client: client, harness: harness);
}

class McpHarness {
  McpHarness({required this.client, this.requestTimeout = const Duration(seconds: 5)});

  final ArkarchiveIpcClient client;
  final Duration requestTimeout;
  final StreamController<List<int>> _input = StreamController<List<int>>();
  final StreamController<List<int>> _output = StreamController<List<int>>();
  final JsonFrameDecoder _outputDecoder = JsonFrameDecoder();
  final List<Map<String, dynamic>> frames = <Map<String, dynamic>>[];
  final List<String> logs = <String>[];
  final Map<String, Completer<Map<String, dynamic>>> _waiters =
      <String, Completer<Map<String, dynamic>>>{};
  StreamSubscription<List<int>>? _outputSubscription;
  late final McpStdioServer server;
  int _nextId = 0;

  void start() {
    server = McpStdioServer(
      client: client,
      input: _input.stream,
      output: _output.sink,
      log: logs.add,
      clockSyncTimeout: requestTimeout,
    );
    _outputSubscription = _output.stream.listen((data) {
      for (final event in _outputDecoder.add(data)) {
        if (event is JsonFrameMessage) {
          frames.add(event.message);
          final id = event.message['id'];
          if (id != null) {
            final waiter = _waiters.remove('$id');
            if (waiter != null && !waiter.isCompleted) {
              waiter.complete(event.message);
            }
          }
        } else if (event is JsonFrameMalformed) {
          logs.add('STDOUT_MALFORMED: ${event.error}');
        }
      }
    });
    server.start();
  }

  void writeRaw(List<int> bytes) {
    _input.add(bytes);
  }

  void sendFrame(Map<String, dynamic> frame) {
    _input.add(encodeNdjsonFrame(frame));
  }

  Future<Map<String, dynamic>> sendAndAwaitId(Map<String, dynamic> frame) {
    final id = frame['id'];
    final completer = Completer<Map<String, dynamic>>();
    _waiters['$id'] = completer;
    sendFrame(frame);
    return completer.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () => throw StateError('等待 id=$id 的响应超时'),
    );
  }

  Future<Map<String, dynamic>> request(
    String method, {
    Map<String, dynamic>? params,
    Object? id,
  }) {
    final requestId = id ?? ++_nextId;
    return sendAndAwaitId(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': requestId,
      'method': method,
      if (params != null) 'params': params,
    });
  }

  Future<Map<String, dynamic>> callTool(
    String name, [
    Map<String, dynamic> arguments = const <String, dynamic>{},
  ]) {
    return request(
      'tools/call',
      params: <String, dynamic>{'name': name, 'arguments': arguments},
    );
  }

  Future<void> notify(String method, {Map<String, dynamic>? params}) async {
    sendFrame(<String, dynamic>{
      'jsonrpc': '2.0',
      'method': method,
      if (params != null) 'params': params,
    });
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }

  Future<Map<String, dynamic>> waitForFrameAfter(int count) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (frames.length <= count) {
      if (DateTime.now().isAfter(deadline)) {
        throw StateError('等待 stdout 帧超时（期望超过 $count 帧）');
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    return frames.last;
  }

  Future<Map<String, dynamic>> sendRawAndWait(List<int> bytes) async {
    final before = frames.length;
    writeRaw(bytes);
    return waitForFrameAfter(before);
  }

  Future<void> close() async {
    await _outputSubscription?.cancel();
    await server.stop();
    await _input.close();
    await _output.close();
  }
}

/// 模拟桌面应用的宿主实现：返回中文文本、结构化结果与授权图片。
class FakeDesktopApp {
  static const String sessionId = 'session-1';

  int revision = 0;
  int _jobCounter = 0;
  final List<Map<String, dynamic>> appliedBatches = <Map<String, dynamic>>[];
  final Map<String, Map<String, dynamic>> _idempotency =
      <String, Map<String, dynamic>>{};
  final Map<String, Map<String, dynamic>> jobs = <String, Map<String, dynamic>>{};

  Future<Map<String, dynamic>> handle(
    String method,
    Map<String, dynamic> params,
  ) async {
    switch (method) {
      case 'story_status':
        return _envelope('桌面应用正在运行，当前会话可读可写。', <String, dynamic>{
          'running': true,
          'apiVersion': kIpcApiVersion,
          'hostVersion': '2.0.0',
          'hostName': '方舟档案室',
          'capabilities': <String>['read', 'write', 'preview', 'evidence'],
          'writable': true,
          'revision': revision,
          'summary': '连接正常，可读取与修改已授权副本',
        });
      case 'story_open':
        final mode = params['mode'] ?? 'new';
        return _envelope('已打开工作副本：序幕（可写范围：全文）', <String, dynamic>{
          'sessionId': sessionId,
          'mode': mode,
          'title': params['title'] ?? '未命名副本',
          'revision': revision,
          'writable': true,
          'outline': <Map<String, dynamic>>[
            <String, dynamic>{
              'sceneRef': 'scene-1',
              'title': '第一幕·序幕',
              'beatCount': 2,
            },
          ],
        });
      case 'story_read':
        return _read(params);
      case 'command_catalog':
        return _catalog(params);
      case 'asset_search':
        return _search(params);
      case 'asset_preview':
        return _preview(params);
      case 'asset_import':
        return _import(params);
      case 'story_patch':
        return _patch(params);
      case 'story_validate':
        _requireString(params, 'sessionId', method);
        final targetFormat = params['targetFormat'] ?? 'playback';
        final route = params['route'];
        return _envelope(
          '预检完成：0 个错误，0 个警告，1 条提示（目标格式 $targetFormat）。',
          <String, dynamic>{
            'sessionId': sessionId,
            'revision': params['revision'] ?? revision,
            'targetFormat': targetFormat,
            'route': route is List ? route : <String>[],
            'issues': <Map<String, dynamic>>[
              <String, dynamic>{
                'severity': 'info',
                'code': 'CHECK_OK',
                'message': '路线可达，素材齐全',
                'beatRef': 'beat-1',
              },
            ],
            'summary': <String, dynamic>{'errors': 0, 'warnings': 0, 'infos': 1},
          },
        );
      case 'story_preview':
        return _previewJob(params);
      case 'story_job':
        return _job(params);
      case 'evidence_read':
        return _evidence(params);
      case 'story_undo':
        return _undo(params);
      case 'story_focus':
        _requireString(params, 'sessionId', method);
        final target =
            params['commandRef'] ?? params['beatRef'] ?? params['sceneRef'] ?? '当前分镜';
        return _envelope(
          '已请求定位到 $target（应用在后台时不会抢焦点）。',
          <String, dynamic>{
            'focused': false,
            'reason': 'app_in_background',
            'sceneRef': params['sceneRef'],
            'beatRef': params['beatRef'],
            'commandRef': params['commandRef'],
          },
        );
      default:
        throw IpcException(
          ArkErrorCode.invalidArgument,
          '测试宿主未实现方法：$method',
          hint: '请使用测试宿主支持的 MCP 工具。',
        );
    }
  }

  Map<String, dynamic> _envelope(
    String text,
    Map<String, dynamic> structured, {
    bool isError = false,
    List<Map<String, dynamic>>? images,
  }) {
    return <String, dynamic>{
      'text': text,
      'structured': structured,
      'isError': isError,
      if (images != null) 'images': images,
    };
  }

  Map<String, dynamic> _read(Map<String, dynamic> params) {
    _requireString(params, 'sessionId', 'story_read');
    final view = params['view'] ?? 'outline';
    final range = params['range'] is Map
        ? Map<String, dynamic>.from(params['range'] as Map)
        : <String, dynamic>{};
    final sceneRef = range['sceneRef'];
    final prefix = sceneRef is String && sceneRef.isNotEmpty ? '$sceneRef ' : '第一幕 ';
    return _envelope('已读取 $view：$prefix中文对白', <String, dynamic>{
      'sessionId': sessionId,
      'view': view,
      'revision': revision,
      'range': range,
      'beats': <Map<String, dynamic>>[
        <String, dynamic>{
          'beatRef': 'beat-1',
          'title': '开场白',
          'sceneRef': sceneRef ?? 'scene-1',
          'lines': <String>['博士：欢迎来到罗德岛。', '阿米娅：请多指教。'],
        },
      ],
      'summary': '中文内容透传校验',
      if (params['compareRevision'] != null)
        'compareRevision': params['compareRevision'],
    });
  }

  Map<String, dynamic> _catalog(Map<String, dynamic> params) {
    final keyword = params['keyword'];
    final includeExamples = params['includeExamples'] == true;
    final all = <Map<String, dynamic>>[
      <String, dynamic>{
        'command': 'dialog',
        'name': '对白',
        'category': '对白',
        'playable': true,
        'exportable': true,
        'fields': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'speaker',
            'type': 'string',
            'required': true,
            'description': '说话角色',
          },
          <String, dynamic>{
            'name': 'text',
            'type': 'string',
            'required': true,
            'description': '对白正文',
          },
        ],
        'description': '显示一条角色对白，可附头像或立绘差分。',
        if (includeExamples) 'examples': <String>['dialog 阿米娅: 博士，早上好。'],
      },
      <String, dynamic>{
        'command': 'stopmusic',
        'name': '停止音乐',
        'category': '音频',
        'playable': true,
        'exportable': true,
        'fields': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'fadeMs',
            'type': 'integer',
            'required': false,
            'default': 0,
            'description': '淡出毫秒',
          },
        ],
        'description': '停止当前背景音乐，可设置淡出时长。',
        if (includeExamples) 'examples': <String>['stopmusic fadeMs=500'],
      },
    ];
    final filtered = keyword is String && keyword.isNotEmpty
        ? all
              .where(
                (item) =>
                    '${item['name']}${item['description']}${item['command']}'.contains(
                      keyword,
                    ),
              )
              .toList()
        : all;
    final suffix = keyword is String && keyword.isNotEmpty ? '（关键词：$keyword）' : '';
    return _envelope(
      '已找到 ${filtered.length} 条指令定义$suffix。',
      <String, dynamic>{
        'keyword': keyword ?? '',
        'total': filtered.length,
        'items': filtered,
      },
    );
  }

  Map<String, dynamic> _search(Map<String, dynamic> params) {
    _requireString(params, 'sessionId', 'asset_search');
    final keyword = params['keyword'];
    final all = <Map<String, dynamic>>[
      <String, dynamic>{
        'assetRef': 'asset-ref-portrait-1',
        'assetKey': 'char_002_amiya#1',
        'name': '阿米娅 默认立绘',
        'type': 'portrait',
        'source': 'project',
        'available': true,
        'sizeBytes': 20480,
      },
      <String, dynamic>{
        'assetRef': 'asset-ref-bg-1',
        'assetKey': 'bg/rhodes_island',
        'name': '罗德岛舰桥（日）',
        'type': 'background',
        'source': 'library',
        'available': true,
        'sizeBytes': 51200,
      },
    ];
    final filtered = keyword is String && keyword.isNotEmpty
        ? all
              .where(
                (item) => '${item['name']}${item['assetKey']}'.contains(keyword),
              )
              .toList()
        : all;
    return _envelope(
      '素材检索命中 ${filtered.length} 项（搜索命中不代表素材已可用或已获外发授权）。',
      <String, dynamic>{
        'keyword': keyword ?? '',
        'items': filtered,
        'nextCursor': null,
      },
    );
  }

  Map<String, dynamic> _preview(Map<String, dynamic> params) {
    _requireString(params, 'sessionId', 'asset_preview');
    final assetRef = params['assetRef'];
    final assetKey = params['assetKey'];
    if (assetRef is! String && assetKey is! String) {
      throw const IpcException(
        ArkErrorCode.invalidArgument,
        'asset_preview 需要 assetRef 或 assetKey',
        hint: '请先用 asset_search 选择素材。',
      );
    }
    final key = assetRef is String ? assetRef : assetKey as String;
    final isAudio = assetKey is String && assetKey.contains('audio');
    if (isAudio) {
      return _envelope(
        '素材试听预览：已解码 1200 毫秒（音频内容未获准外发）。',
        <String, dynamic>{
          'assetKey': key,
          'mimeType': 'audio/ogg',
          'durationMs': 1200,
          'decodeStatus': 'ok',
          'audioApproved': false,
          'summary': '短试听未获外发授权',
        },
      );
    }
    return _envelope(
      '素材预览：阿米娅 默认立绘（1×1 缩略图，已获准外发）。',
      <String, dynamic>{
        'assetRef': key,
        'mimeType': 'image/png',
        'width': 1,
        'height': 1,
        'decodeStatus': 'ok',
        'imageApproved': true,
      },
      images: <Map<String, dynamic>>[
        <String, dynamic>{
          'data': kTinyPngBase64,
          'mimeType': 'image/png',
          'width': 1,
          'height': 1,
        },
      ],
    );
  }

  Map<String, dynamic> _import(Map<String, dynamic> params) {
    _requireString(params, 'sessionId', 'asset_import');
    final usage = _requireString(params, 'usage', 'asset_import');
    final sources = <String>[
      'attachmentRef',
      'importEntryRef',
      'generatedRef',
    ].where((key) {
      final value = params[key];
      return value is String && value.isNotEmpty;
    }).toList();
    if (sources.length != 1) {
      throw const IpcException(
        ArkErrorCode.invalidArgument,
        'asset_import 需要且只能提供一个来源引用（attachmentRef/importEntryRef/generatedRef）。',
        hint: '请在应用内选择附件、导入目录文件或已选用的生成图。',
      );
    }
    final displayName = params['displayName'] ?? '凯尔希 立绘';
    return _envelope('已导入素材：$displayName（用途：$usage）', <String, dynamic>{
      'assetRef': 'asset-ref-import-1',
      'assetKey': 'char_003_kalts#1',
      'source': sources.first,
      'usage': usage,
      'displayName': displayName,
      'duplicate': false,
      'quota': <String, dynamic>{'used': 3, 'limit': 100},
    });
  }

  Map<String, dynamic> _patch(Map<String, dynamic> params) {
    _requireString(params, 'sessionId', 'story_patch');
    final baseRevision = _requireInt(params, 'baseRevision', 'story_patch');
    final requestId = _requireString(params, 'requestId', 'story_patch');
    final rawOperations = params['operations'];
    if (rawOperations is! List || rawOperations.isEmpty) {
      throw const IpcException(
        ArkErrorCode.invalidArgument,
        'story_patch 的 operations 必须是非空数组',
        hint: '请至少提供一个修改操作。',
      );
    }
    final operations = <Map<String, dynamic>>[];
    for (final operation in rawOperations) {
      if (operation is! Map) {
        throw const IpcException(
          ArkErrorCode.invalidArgument,
          'story_patch 的每个操作必须是对象',
          hint: '请检查 operations 结构。',
        );
      }
      operations.add(Map<String, dynamic>.from(operation));
    }
    final signature = jsonEncode(operations);
    final existing = _idempotency[requestId];
    if (existing != null) {
      if (existing['signature'] == signature) {
        return Map<String, dynamic>.from(existing['result'] as Map);
      }
      throw IpcException(
        'IDEMPOTENCY_CONFLICT',
        'requestId $requestId 已被不同的修改内容使用。',
        hint: '同一 requestId 只能重发相同内容；请生成新的 requestId 后重试。',
      );
    }
    if (baseRevision != revision) {
      throw _revisionConflict(baseRevision);
    }
    final firstKind = operations.first['op'] ?? 'unknown';
    final changed = <Map<String, dynamic>>[
      <String, dynamic>{
        'kind': 'beat',
        'beatRef': 'beat-1',
        'op': firstKind,
        'title': '开场白',
      },
    ];
    if (params['dryRun'] == true) {
      return _envelope(
        '预演通过：将应用 ${operations.length} 个修改（当前版本 $revision 保持不变）',
        <String, dynamic>{
          'dryRun': true,
          'baseRevision': baseRevision,
          'revision': revision,
          'wouldChange': changed,
          'issues': <Map<String, dynamic>>[],
        },
      );
    }
    revision += 1;
    const summary = '已插入中文旁白';
    final result = _envelope(
      '已应用 ${operations.length} 项修改：$summary（版本 $revision）',
      <String, dynamic>{
        'dryRun': false,
        'baseRevision': baseRevision,
        'revision': revision,
        'requestId': requestId,
        'changed': changed,
        'summary': summary,
        'diff': '+ dialog 阿米娅: 博士，早上好。\n- （空）',
        'issues': <Map<String, dynamic>>[],
      },
    );
    _idempotency[requestId] = <String, dynamic>{
      'signature': signature,
      'result': result,
    };
    appliedBatches.add(<String, dynamic>{
      'requestId': requestId,
      'revision': revision,
      'summary': summary,
      'operations': operations,
    });
    return result;
  }

  Map<String, dynamic> _previewJob(Map<String, dynamic> params) {
    _requireString(params, 'sessionId', 'story_preview');
    _jobCounter += 1;
    final jobId = 'job-$_jobCounter';
    jobs[jobId] = <String, dynamic>{
      'jobId': jobId,
      'status': 'queued',
      'revision': params['revision'] ?? revision,
      'reportId': null,
      'polls': 0,
      'profile': params['profile'] ?? 'playback',
      'progress': <String, dynamic>{'stage': 'queued', 'percent': 0},
      'message': '试播任务已排队',
    };
    return _envelope(
      '试播任务已创建：$jobId（使用 story_job 查询进度）',
      Map<String, dynamic>.from(jobs[jobId]!),
    );
  }

  Map<String, dynamic> _job(Map<String, dynamic> params) {
    final jobId = _requireString(params, 'jobId', 'story_job');
    final job = jobs[jobId];
    if (job == null) {
      throw IpcException(
        ArkErrorCode.jobNotFound,
        '未找到任务：$jobId',
        hint: '请检查 jobId 是否正确；任务可能已完成或已被取消。',
      );
    }
    final action = params['action'] ?? 'status';
    if (action == 'cancel') {
      if (job['status'] == 'done' || job['status'] == 'cancelled') {
        return _envelope(
          '任务 $jobId 当前状态为 ${job['status']}，无需再取消。',
          Map<String, dynamic>.from(job),
        );
      }
      job['status'] = 'cancelled';
      job['message'] = '任务已按请求取消，未完成的试播不会再继续。';
      return _envelope('已取消试播任务：$jobId', Map<String, dynamic>.from(job));
    }
    final polls = (job['polls'] as int) + 1;
    job['polls'] = polls;
    if (polls < 2) {
      job['status'] = 'running';
      job['progress'] = <String, dynamic>{'stage': 'rendering', 'percent': 50};
      job['message'] = '试播任务运行中：正在渲染取样帧';
      return _envelope('任务 $jobId 仍在运行（50%）。', Map<String, dynamic>.from(job));
    }
    job['status'] = 'done';
    job['progress'] = <String, dynamic>{'stage': 'completed', 'percent': 100};
    job['reportId'] = 'report-$jobId';
    job['message'] = '试播完成：共 3 个取样点，无异常';
    job['summary'] = <String, dynamic>{
      'sampleCount': 3,
      'durationMs': 4200,
      'issues': 0,
    };
    return _envelope(
      '任务 $jobId 已完成，报告号 report-$jobId。',
      Map<String, dynamic>.from(job),
    );
  }

  Map<String, dynamic> _evidence(Map<String, dynamic> params) {
    final reportId = _requireString(params, 'reportId', 'evidence_read');
    if (reportId == 'report-stale') {
      throw IpcException(
        ArkErrorCode.reportStale,
        '报告 $reportId 已过期：对应版本已被修改，只能用于对照。',
        hint: '请对当前修订版本重新执行 story_preview 生成新报告。',
        details: <String, dynamic>{'reportId': reportId},
      );
    }
    final includeImage = params['includeImage'] == true;
    final images = includeImage
        ? <Map<String, dynamic>>[
            <String, dynamic>{
              'data': kTinyPngBase64,
              'mimeType': 'image/png',
              'width': 1,
              'height': 1,
            },
          ]
        : null;
    return _envelope(
      includeImage
          ? '报告 $reportId：轨迹 3 条，附原尺寸帧 1 张（1×1）。'
          : '报告 $reportId：轨迹 3 条，帧索引 1 条，音频事件 1 条。',
      <String, dynamic>{
        'reportId': reportId,
        'revision': revision,
        'stale': false,
        'trace': <Map<String, dynamic>>[
          <String, dynamic>{
            'timeMs': 0,
            'beatRef': 'beat-1',
            'event': '进入分镜',
            'detail': '中文轨迹：开场对白',
          },
        ],
        'frames': <Map<String, dynamic>>[
          <String, dynamic>{
            'frameNo': 0,
            'timeMs': 0,
            'width': 1,
            'height': 1,
            'commandRef': 'beat-1',
          },
        ],
        'audioEvents': <Map<String, dynamic>>[
          <String, dynamic>{
            'timeMs': 120,
            'type': 'music_start',
            'assetKey': 'audio/bgm_001',
            'detail': '音乐开始',
          },
        ],
        if (includeImage) 'imageIncluded': true,
      },
      images: images,
    );
  }

  Map<String, dynamic> _undo(Map<String, dynamic> params) {
    _requireString(params, 'sessionId', 'story_undo');
    final baseRevision = _requireInt(params, 'baseRevision', 'story_undo');
    final requestId = _requireString(params, 'requestId', 'story_undo');
    if (baseRevision != revision) {
      throw _revisionConflict(baseRevision);
    }
    final target = params['targetRequestId'];
    final String targetRequestId;
    if (target is String && target.isNotEmpty) {
      targetRequestId = target;
    } else if (appliedBatches.isNotEmpty) {
      targetRequestId = appliedBatches.last['requestId'] as String;
    } else {
      throw const IpcException(
        'UNDO_UNAVAILABLE',
        '撤销失败：本会话没有可撤销的修改批次。',
        hint: '只能撤销本会话自己提交的最近一批修改。',
      );
    }
    final index = appliedBatches.indexWhere(
      (batch) => batch['requestId'] == targetRequestId,
    );
    if (index < 0) {
      throw IpcException(
        'UNDO_UNAVAILABLE',
        '撤销失败：批次 $targetRequestId 不存在或不属于本会话。',
        hint: '只能撤销本会话自己提交的最近一批修改，不能撤销用户手动编辑或其他会话的批次。',
      );
    }
    final batch = appliedBatches.removeAt(index);
    revision += 1;
    final summary = batch['summary'];
    return _envelope(
      '已撤销修改批次 $targetRequestId，当前版本 $revision（撤销请求 $requestId）',
      <String, dynamic>{
        'ok': true,
        'baseRevision': baseRevision,
        'revision': revision,
        'requestId': requestId,
        'undoneRequestId': targetRequestId,
        'summary': '已撤销：$summary',
      },
    );
  }

  IpcException _revisionConflict(int baseRevision) {
    return IpcException(
      ArkErrorCode.revisionConflict,
      '版本冲突：请求基于版本 $baseRevision，当前版本为 $revision。',
      hint: '请先用 story_read 读取最新版本，再重新规划修改。',
      details: <String, dynamic>{
        'baseRevision': baseRevision,
        'currentRevision': revision,
      },
    );
  }

  String _requireString(
    Map<String, dynamic> params,
    String key,
    String method,
  ) {
    final value = params[key];
    if (value is! String || value.isEmpty) {
      throw IpcException(
        ArkErrorCode.invalidArgument,
        '$method 缺少字符串参数 $key',
        hint: '请检查工具参数后重试。',
      );
    }
    return value;
  }

  int _requireInt(Map<String, dynamic> params, String key, String method) {
    final value = params[key];
    if (value is int) return value;
    if (value is num && value == value.roundToDouble()) return value.toInt();
    throw IpcException(
      ArkErrorCode.invalidArgument,
      '$method 缺少整数参数 $key',
      hint: '请检查工具参数后重试。',
    );
  }
}

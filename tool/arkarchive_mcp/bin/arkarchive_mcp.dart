/// arkarchive-mcp 命令行入口。
///
/// 严格遵守 MCP stdio 约定：`stdout` 只写 JSON-RPC 消息，所有诊断日志写 `stderr`。
/// 默认 socket 路径由 `ipc_protocol.dart` / `ipc_client.dart` 按平台解析，
/// `--socket` 与 `ARKARCHIVE_MCP_SOCKET` 可覆盖，便于测试与多实例调试。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:arkarchive_mcp/ipc_client.dart';
import 'package:arkarchive_mcp/ipc_protocol.dart';
import 'package:arkarchive_mcp/mcp_stdio_server.dart';

const String _usage = '''
用法：arkarchive-mcp [选项]

选项：
  --socket <path>       本机 AF_UNIX 套接字路径（也可用 ARKARCHIVE_MCP_SOCKET）
  --token <token>       桌面应用生成的配对令牌（也可用 ARKARCHIVE_MCP_TOKEN）
  --client-name <name>  客户端名称，用于应用内授权记录
  --version             输出版本号
  --help                输出本帮助

stdout 仅输出 MCP JSON-RPC 消息，日志输出到 stderr。
''';

Future<void> main(List<String> args) async {
  final options = _CliOptions.parse(args);
  if (options.error != null) {
    stderr.writeln('参数错误：${options.error}');
    stderr.write(_usage);
    exitCode = 64;
    return;
  }
  if (options.showHelp) {
    stdout.writeln(_usage.trimRight());
    return;
  }
  if (options.showVersion) {
    stdout.writeln('$kServerName $kServerVersion');
    return;
  }

  final environment = Platform.environment;
  final socketPath = resolveArkarchiveSocketPathForCli(
    socketOption: options.socket,
    environment: environment,
  );
  final token = options.token?.trim().isNotEmpty == true
      ? options.token!.trim()
      : environment[kIpcTokenEnvVar];
  final clientName = options.clientName ?? 'arkarchive-mcp';

  final client = ArkarchiveIpcClient(
    socketPath: socketPath,
    token: token,
    clientName: clientName,
    log: _log,
  );
  final server = McpStdioServer(
    client: client,
    input: stdin,
    output: stdout,
    log: _log,
  );

  _log('启动 $kServerName $kServerVersion（MCP $kMcpProtocolVersion）');
  _log('本机套接字：$socketPath');
  _log('客户端名称：$clientName${token == null ? '（未配置配对令牌）' : ''}');

  var shuttingDown = false;
  Future<void> shutdown(ProcessSignal signal) async {
    if (shuttingDown) return;
    shuttingDown = true;
    _log('收到 $signal，正在关闭');
    await server.stop();
    exitCode = 0;
    exit(0);
  }

  final subscriptions = <StreamSubscription<ProcessSignal>>[];
  for (final signal in <ProcessSignal>[ProcessSignal.sigint, ProcessSignal.sigterm]) {
    try {
      subscriptions.add(
        signal.watch().listen(
          (value) => unawaited(shutdown(value)),
          // 监听失败（如 Windows 不支持 SIGTERM）会以流错误异步返回，必须就地忽略。
          onError: (Object error) => _log('无法监听 $signal：$error'),
        ),
      );
    } on Object catch (error) {
      // 部分平台不支持 sigterm 监听；忽略即可，进程仍会在 stdin 结束时退出。
      _log('无法监听 $signal：$error');
    }
  }

  server.start();
  await server.done;
  for (final subscription in subscriptions) {
    await subscription.cancel();
  }
  await server.stop();
  _log('stdin 已结束，进程退出');
}

void _log(String message) {
  try {
    stderr.writeln('[arkarchive-mcp] $message');
  } on Object catch (_) {
    // stderr 不可写时静默，避免影响 MCP 主流程。
  }
}

/// 简单的手写参数解析，避免引入第三方依赖。
class _CliOptions {
  _CliOptions({
    this.socket,
    this.token,
    this.clientName,
    this.showHelp = false,
    this.showVersion = false,
    this.error,
  });

  final String? socket;
  final String? token;
  final String? clientName;
  final bool showHelp;
  final bool showVersion;
  final String? error;

  static _CliOptions parse(List<String> args) {
    String? socket;
    String? token;
    String? clientName;
    var showHelp = false;
    var showVersion = false;
    String? error;

    for (var index = 0; index < args.length; index++) {
      final argument = args[index];
      String? inlineValue;
      String name = argument;
      final equalsIndex = argument.indexOf('=');
      if (argument.startsWith('--') && equalsIndex > 2) {
        name = argument.substring(0, equalsIndex);
        inlineValue = argument.substring(equalsIndex + 1);
      }
      String? takeValue() {
        if (inlineValue != null) return inlineValue;
        if (index + 1 >= args.length) return null;
        return args[++index];
      }

      switch (name) {
        case '--socket':
          final value = takeValue();
          if (value == null || value.isEmpty) {
            error = '--socket 需要一个路径';
          } else {
            socket = value;
          }
        case '--token':
          final value = takeValue();
          if (value == null) {
            error = '--token 需要一个值';
          } else {
            token = value;
          }
        case '--client-name':
          final value = takeValue();
          if (value == null || value.isEmpty) {
            error = '--client-name 需要一个名称';
          } else {
            clientName = value;
          }
        case '--version' || '-v':
          showVersion = true;
        case '--help' || '-h':
          showHelp = true;
        default:
          error = '未知参数 $argument';
      }
      if (error != null) break;
    }

    return _CliOptions(
      socket: socket,
      token: token,
      clientName: clientName,
      showHelp: showHelp,
      showVersion: showVersion,
      error: error,
    );
  }
}

/// 测试与调试用的轻量包装：把参数数组直接解析成入口行为描述。
///
/// 仅暴露必要的只读信息，便于单元测试验证参数优先级而不真正启动进程。
Map<String, dynamic> describeCliArguments(List<String> args) {
  final options = _CliOptions.parse(args);
  return <String, dynamic>{
    'socket': options.socket,
    'token': options.token,
    'clientName': options.clientName,
    'showHelp': options.showHelp,
    'showVersion': options.showVersion,
    'error': options.error,
  };
}

/// 让诊断输出可被测试读取，同时保持 stdout 只输出 JSON-RPC。
String describeRuntimeConfiguration({
  Map<String, String>? environment,
  String? platform,
  String? home,
  String? socketOption,
}) {
  final resolved = resolveArkarchiveSocketPathForCli(
    socketOption: socketOption,
    environment: environment,
    platform: platform,
    home: home,
  );
  return jsonEncode(<String, dynamic>{
    'socketPath': resolved,
    'serverName': kServerName,
    'serverVersion': kServerVersion,
    'mcpProtocolVersion': kMcpProtocolVersion,
    'apiVersion': kIpcApiVersion,
  });
}

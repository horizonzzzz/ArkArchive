/// 本机 AF_UNIX 域套接字客户端：负责路径解析、握手、请求/响应与断线诊断。
///
/// 该客户端不做任何自动重试或重放：连接失败直接报告 [ArkErrorCode.appNotRunning]，
/// 写入中断线报告 [ArkErrorCode.hostDisconnected]，由调用方先核对最新版本再决定是否重发。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'ipc_protocol.dart';

/// 一次成功握手的结果，包含宿主的接口版本与能力声明。
class IpcHandshake {
  const IpcHandshake({
    required this.apiVersion,
    this.hostVersion,
    this.hostName,
    this.sessionId,
    this.capabilities,
    this.mismatchMessage,
  });

  /// 宿主报告的接口版本；空字符串表示宿主未返回版本。
  final String apiVersion;
  final String? hostVersion;
  final String? hostName;
  final String? sessionId;
  final Map<String, dynamic>? capabilities;

  /// 宿主主动报告版本不兼容时的说明。
  final String? mismatchMessage;

  /// 主版本一致才允许调用工具，否则只允许 `story_status` 诊断。
  bool get isVersionCompatible =>
      apiVersion.isNotEmpty && isApiVersionCompatible(apiVersion);
}

/// 解析平台默认 socket 路径。
///
/// 路径规则必须与 Flutter 桌面端 `McpIpcHost` 保持一致：
/// Windows `%APPDATA%\arknights_story_player\arkarchive-mcp.sock`、
/// macOS `~/Library/Application Support/arknights_story_player/arkarchive-mcp.sock`、
/// Linux `${XDG_DATA_HOME:-~/.local/share}/arknights_story_player/arkarchive-mcp.sock`。
String resolveArkarchiveSocketPath({
  Map<String, String>? environment,
  String? platform,
  String? home,
}) {
  final env = environment ?? Platform.environment;
  final target = platform ?? _currentPlatformName();
  final homeDirectory = home ?? _homeDirectory(env, target);
  final String baseDirectory;
  if (target == 'windows') {
    final appData = env['APPDATA'];
    baseDirectory = appData != null && appData.trim().isNotEmpty
        ? appData
        : _joinPath(target, homeDirectory, 'AppData', 'Roaming');
  } else if (target == 'macos') {
    baseDirectory = _joinPath(target, homeDirectory, 'Library', 'Application Support');
  } else {
    final xdgDataHome = env['XDG_DATA_HOME'];
    baseDirectory = xdgDataHome != null && xdgDataHome.trim().isNotEmpty
        ? xdgDataHome
        : _joinPath(target, homeDirectory, '.local', 'share');
  }
  return _joinPath(target, baseDirectory, kIpcAppDataDirectoryName, kIpcSocketFileName);
}

/// 解析最终使用的 socket 路径。
///
/// 优先级：`--socket` 参数 > `ARKARCHIVE_MCP_SOCKET` 环境变量 > 默认目录下的
/// `arkarchive-mcp.endpoint.json` 中由运行实例写入的 `socketPath` > 平台默认路径。
/// 发现文件缺失或损坏时回退默认路径，不影响启动。
String resolveArkarchiveSocketPathForCli({
  String? socketOption,
  Map<String, String>? environment,
  String? platform,
  String? home,
}) {
  final explicit = socketOption?.trim();
  if (explicit != null && explicit.isNotEmpty) return explicit;
  final env = environment ?? Platform.environment;
  final target = platform ?? _currentPlatformName();
  final envSocket = env[kIpcSocketEnvVar]?.trim();
  if (envSocket != null && envSocket.isNotEmpty) return envSocket;
  final defaultPath =
      resolveArkarchiveSocketPath(environment: env, platform: target, home: home);
  final endpointPath = File(
    _joinPath(target, _directoryName(target, defaultPath), kIpcEndpointFileName),
  );
  try {
    if (endpointPath.existsSync()) {
      final decoded = jsonDecode(endpointPath.readAsStringSync());
      if (decoded is Map) {
        final socketPath = decoded['socketPath'];
        if (socketPath is String && socketPath.trim().isNotEmpty) {
          return socketPath.trim();
        }
      }
    }
  } on FileSystemException {
    // 发现文件只用于定位运行实例，损坏时静默回退默认路径。
  } on FormatException {
    // 同上：不阻断启动，也不写入 stdout。
  }
  return defaultPath;
}

/// 本机 IPC 客户端。一个实例对应一次 MCP 会话，连接断开后下一次调用重新握手。
class ArkarchiveIpcClient {
  ArkarchiveIpcClient({
    required this.socketPath,
    this.token,
    this.clientName = 'mcp-client',
    this.connectTimeout = const Duration(seconds: 5),
    this.handshakeTimeout = const Duration(seconds: 5),
    this.requestTimeout = const Duration(seconds: 30),
    this.log,
  });

  final String socketPath;
  final String? token;
  final String clientName;
  final Duration connectTimeout;
  final Duration handshakeTimeout;
  final Duration requestTimeout;

  /// 诊断日志出口（由 CLI 写入 stderr）；绝不写入令牌或作品内容。
  final void Function(String message)? log;

  _IpcConnection? _connection;
  Future<IpcHandshake>? _connecting;
  final Map<String, Completer<Map<String, dynamic>>> _pending =
      <String, Completer<Map<String, dynamic>>>{};
  int _sequence = 0;

  IpcHandshake? get handshake => _connection?.handshake;
  bool get isConnected => _connection != null && !_connection!.closed;

  /// 确保已连接并完成握手；连接失败抛出 [IpcException]。
  ///
  /// 版本不兼容不会抛出，而是返回 `isVersionCompatible == false` 的握手结果，
  /// 让 MCP 层仍能返回 `VERSION_MISMATCH` 诊断。权限失败则抛出 `UNAUTHORIZED`。
  Future<IpcHandshake> ensureConnected() {
    final current = _connection;
    if (current != null && !current.closed && current.handshake != null) {
      return Future<IpcHandshake>.value(current.handshake!);
    }
    final connecting = _connecting;
    if (connecting != null) return connecting;
    final future = _connect();
    _connecting = future;
    return future.whenComplete(() {
      if (identical(_connecting, future)) _connecting = null;
    });
  }

  Future<IpcHandshake> _connect() async {
    final address = InternetAddress(socketPath, type: InternetAddressType.unix);
    final Socket socket;
    try {
      socket = await Socket.connect(address, 0, timeout: connectTimeout);
    } on Object catch (error) {
      throw IpcException(
        ArkErrorCode.appNotRunning,
        '无法连接桌面应用「方舟档案室」：应用未运行或未启用外部 Agent（MCP）。',
        hint: '请启动桌面应用，在「创作设置 → 外部 Agent（MCP）」中启用服务并确认客户端配置，然后重试。',
        retryable: true,
        details: <String, dynamic>{
          'socketPath': socketPath,
          'reason': '$error',
        },
      );
    }

    final connection = _IpcConnection(socket: socket);
    _connection = connection;
    connection.subscription = socket.listen(
      (data) => _handleBytes(connection, data),
      onError: (Object error) {
        log?.call('本机 IPC 连接异常：$error');
        _handleDisconnect(connection);
      },
      onDone: () => _handleDisconnect(connection),
      cancelOnError: false,
    );
    final helloId = 'hello-${++_sequence}';
    final ackCompleter = Completer<Map<String, dynamic>>();
    connection.helloAck = ackCompleter;
    _write(connection, <String, dynamic>{
      'type': 'hello',
      'id': helloId,
      'protocol': kIpcProtocolName,
      'apiVersion': kIpcApiVersion,
      'clientName': clientName,
      'clientVersion': kServerVersion,
      if (token != null && token!.isNotEmpty) 'token': token,
    });
    try {
      final ack = await ackCompleter.future.timeout(handshakeTimeout);
      final handshake = _handshakeFromAck(ack);
      connection.handshake = handshake;
      log?.call(
        '已连接桌面应用（接口版本 ${handshake.apiVersion}，兼容 ${handshake.isVersionCompatible}）',
      );
      return handshake;
    } on TimeoutException {
      _handleDisconnect(connection);
      throw IpcException(
        ArkErrorCode.appNotRunning,
        '连接桌面应用超时：应用未响应本机 MCP 握手。',
        hint: '请确认应用已启动且「外部 Agent（MCP）」已启用，然后重试。',
        retryable: true,
        details: <String, dynamic>{'socketPath': socketPath},
      );
    } on IpcException {
      _handleDisconnect(connection);
      rethrow;
    } catch (error) {
      _handleDisconnect(connection);
      throw IpcException(
        ArkErrorCode.hostProtocolError,
        '本机 IPC 握手失败：$error',
        details: <String, dynamic>{'socketPath': socketPath},
      );
    }
  }

  IpcHandshake _handshakeFromAck(Map<String, dynamic> ack) {
    final rawApiVersion = ack['apiVersion'];
    final apiVersion = rawApiVersion is String ? rawApiVersion.trim() : '';
    final hostVersion = ack['hostVersion'];
    final hostName = ack['hostName'];
    final sessionId = ack['sessionId'];
    final rawCapabilities = ack['capabilities'];
    final capabilities =
        rawCapabilities is Map ? Map<String, dynamic>.from(rawCapabilities) : null;
    if (ack['ok'] != true) {
      final error = IpcException.fromJson(ack['error']);
      if (error.code == ArkErrorCode.versionMismatch) {
        // 宿主主动拒绝握手时仍返回握手结果，让 story_status 能展示诊断。
        return IpcHandshake(
          apiVersion: apiVersion,
          hostVersion: hostVersion is String ? hostVersion : null,
          hostName: hostName is String ? hostName : null,
          sessionId: sessionId is String ? sessionId : null,
          capabilities: capabilities,
          mismatchMessage: error.hint ?? error.message,
        );
      }
      throw error;
    }
    return IpcHandshake(
      apiVersion: apiVersion,
      hostVersion: hostVersion is String ? hostVersion : null,
      hostName: hostName is String ? hostName : null,
      sessionId: sessionId is String ? sessionId : null,
      capabilities: capabilities,
      mismatchMessage: apiVersion.isEmpty ? '宿主未返回接口版本' : null,
    );
  }

  /// 发送工具请求并等待宿主响应。不会自动重试，超时会请求宿主取消该请求。
  ///
  /// [requestId] 用于 MCP 层把 `notifications/cancelled` 映射到具体的本机请求。
  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params, {
    String? requestId,
    Duration? timeout,
  }) {
    return _callInternal(method, params, requestId: requestId, timeout: timeout);
  }

  Future<Map<String, dynamic>> _callInternal(
    String method,
    Map<String, dynamic> params, {
    String? requestId,
    Duration? timeout,
  }) async {
    final handshake = await ensureConnected();
    if (!handshake.isVersionCompatible) {
      throw IpcException(
        ArkErrorCode.versionMismatch,
        '桌面应用接口版本不兼容：客户端要求 $kIpcApiVersion，宿主为 '
        '${handshake.apiVersion.isEmpty ? '未知' : handshake.apiVersion}。',
        hint: '请把桌面应用与 arkarchive-mcp 更新到匹配版本；当前仅允许调用 story_status 诊断。',
        details: <String, dynamic>{
          'clientApiVersion': kIpcApiVersion,
          'hostApiVersion': handshake.apiVersion,
        },
      );
    }
    final connection = _connection;
    if (connection == null || connection.closed) {
      throw const IpcException(
        ArkErrorCode.hostDisconnected,
        '与桌面应用的连接已断开。',
        retryable: true,
        hint: '请确认应用仍在运行；写操作不会自动重放，重连后请先用 story_read 核对最新版本。',
      );
    }
    final id = requestId ?? 'req-${++_sequence}';
    final completer = Completer<Map<String, dynamic>>();
    _pending[id] = completer;
    _write(connection, <String, dynamic>{
      'type': 'request',
      'id': id,
      'method': method,
      'params': params,
    });
    final effectiveTimeout = timeout ?? requestTimeout;
    try {
      return await completer.future.timeout(
        effectiveTimeout,
        onTimeout: () {
          _pending.remove(id);
          _write(connection, <String, dynamic>{'type': 'cancel', 'id': id});
          throw IpcException(
            ArkErrorCode.hostTimeout,
            '等待桌面应用响应超时（$method，${effectiveTimeout.inSeconds} 秒）。',
            retryable: true,
            hint: '可用 story_status 检查应用状态。写操作结果未知时不要自动重放，请先用 story_read 核对最新版本。',
          );
        },
      );
    } finally {
      _pending.remove(id);
    }
  }

  /// 取消在途请求：通知宿主停止，并让等待方收到 `CANCELLED`。
  void cancel(String requestId) {
    final connection = _connection;
    if (connection != null && !connection.closed) {
      _write(connection, <String, dynamic>{'type': 'cancel', 'id': requestId});
    }
    final completer = _pending.remove(requestId);
    if (completer != null && !completer.isCompleted) {
      completer.completeError(
        const IpcException(
          ArkErrorCode.cancelled,
          '请求已按 MCP 客户端的取消通知中止。',
          hint: '宿主已收到取消；如需继续，请重新读取最新版本后再发起请求。',
        ),
      );
    }
  }

  /// 关闭连接并让所有在途请求以断线错误结束。
  Future<void> close() async {
    final connection = _connection;
    _connection = null;
    if (connection != null) {
      await connection.close();
    }
    _failPending(
      const IpcException(
        ArkErrorCode.hostDisconnected,
        '本机 MCP 会话已关闭。',
        retryable: true,
      ),
    );
  }

  void _handleBytes(_IpcConnection connection, List<int> bytes) {
    for (final event in connection.decoder.add(bytes)) {
      switch (event) {
        case JsonFrameMessage(:final message):
          _handleFrame(connection, message);
        case JsonFrameMalformed(:final error):
          log?.call('本机 IPC 收到畸形帧：$error');
      }
    }
  }

  void _handleFrame(_IpcConnection connection, Map<String, dynamic> frame) {
    final type = frame['type'];
    if (type == 'hello_ack') {
      final completer = connection.helloAck;
      if (completer != null && !completer.isCompleted) {
        completer.complete(frame);
      }
      return;
    }
    if (type != 'response') {
      log?.call('本机 IPC 收到未知帧类型：$type');
      return;
    }
    final id = frame['id'];
    if (id is! String) return;
    final completer = _pending.remove(id);
    if (completer == null || completer.isCompleted) return;
    if (frame['ok'] == true) {
      final result = frame['result'];
      completer.complete(
        result is Map
            ? Map<String, dynamic>.from(result)
            : <String, dynamic>{'structured': result},
      );
    } else {
      completer.completeError(IpcException.fromJson(frame['error']));
    }
  }

  void _write(_IpcConnection connection, Map<String, dynamic> frame) {
    if (connection.closed) return;
    try {
      final line = jsonEncode(frame);
      connection.socket.add(utf8.encode('$line\n'));
    } on Object catch (error) {
      log?.call('写入本机 IPC 失败：$error');
      _handleDisconnect(connection);
    }
  }

  void _handleDisconnect(_IpcConnection connection) {
    if (connection.closed) return;
    connection.closed = true;
    if (identical(_connection, connection)) {
      _connection = null;
    }
    final helloAck = connection.helloAck;
    if (helloAck != null && !helloAck.isCompleted) {
      helloAck.completeError(
        const IpcException(
          ArkErrorCode.hostDisconnected,
          '桌面应用在握手完成前关闭了本机连接。',
          retryable: true,
        ),
      );
    }
    _failPending(
      const IpcException(
        ArkErrorCode.hostDisconnected,
        '与桌面应用的连接已断开。',
        retryable: true,
        hint: '请确认应用仍在运行；写操作不会自动重放，重连后请先用 story_read 核对最新版本。',
      ),
    );
    unawaited(connection.close());
  }

  void _failPending(IpcException error) {
    final pending = _pending.values.toList(growable: false);
    _pending.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) completer.completeError(error);
    }
  }

}

String _currentPlatformName() {
  if (Platform.isWindows) return 'windows';
  if (Platform.isMacOS) return 'macos';
  return 'linux';
}

String _homeDirectory(Map<String, String> env, String platform) {
  if (platform == 'windows') {
    final profile = env['USERPROFILE'];
    if (profile != null && profile.trim().isNotEmpty) return profile;
  }
  final home = env['HOME'];
  if (home != null && home.trim().isNotEmpty) return home;
  return Directory.current.path;
}

String _joinPath(String platform, String base, [String? first, String? second, String? third]) {
  final separator = platform == 'windows' ? r'\' : '/';
  final parts = <String>[base, if (first != null) first, if (second != null) second, if (third != null) third];
  final buffer = StringBuffer();
  for (final part in parts) {
    final value = part;
    if (value.isEmpty) continue;
    if (buffer.isEmpty) {
      buffer.write(value);
      continue;
    }
    final current = buffer.toString();
    final endsWithSeparator = current.endsWith('/') || current.endsWith(r'\');
    final startsWithSeparator = value.startsWith('/') || value.startsWith(r'\');
    if (endsWithSeparator && startsWithSeparator) {
      buffer.write(value.substring(1));
    } else if (!endsWithSeparator && !startsWithSeparator) {
      buffer.write(separator);
      buffer.write(value);
    } else {
      buffer.write(value);
    }
  }
  return buffer.toString();
}

String _directoryName(String platform, String path) {
  final normalized = path.replaceAll(r'\', '/');
  final index = normalized.lastIndexOf('/');
  if (index < 0) return '.';
  final directory = normalized.substring(0, index);
  if (directory.isEmpty) return '/';
  return platform == 'windows'
      ? directory.replaceAll('/', r'\')
      : directory;
}

class _IpcConnection {
  _IpcConnection({required this.socket}) : subscription = null;

  final Socket socket;
  StreamSubscription<Uint8List>? subscription;
  final JsonFrameDecoder decoder = JsonFrameDecoder();
  Completer<Map<String, dynamic>>? helloAck;
  IpcHandshake? handshake;
  bool closed = false;

  Future<void> close() async {
    closed = true;
    final activeSubscription = subscription;
    subscription = null;
    await activeSubscription?.cancel();
    socket.destroy();
    helloAck = null;
  }
}

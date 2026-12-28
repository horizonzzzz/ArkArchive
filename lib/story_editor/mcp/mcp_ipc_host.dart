import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'package:arknights_story_player/story_editor/mcp/mcp_session_auth.dart';
import 'package:arknights_story_player/story_editor/preview_runner/audio_feature_extractor.dart';
import 'package:arknights_story_player/story_editor/preview_runner/story_preview_service.dart';
import 'package:arknights_story_player/story_editor/shared/command_catalog.dart';
import 'package:arknights_story_player/story_editor/shared/editor_patch.dart';
import 'package:arknights_story_player/story_editor/shared/editor_refs.dart';
import 'package:arknights_story_player/story_editor/shared/editor_workspace_service.dart';

/// 本机 IPC 协议常量必须与 `tool/arkarchive_mcp/lib/ipc_protocol.dart` 完全一致。
const String kIpcProtocolName = 'arkarchive-mcp-ipc';
const String kIpcApiVersion = '1.0.0';
const String kMcpProtocolVersion = '2025-11-25';
const String kServerName = 'arkarchive-mcp';
const String kServerVersion = '1.0.0';
const String kIpcSocketFileName = 'arkarchive-mcp.sock';
const String kIpcEndpointFileName = 'arkarchive-mcp.endpoint.json';
const String kIpcAppDataDirectoryName = 'arknights_story_player';
const String kIpcSocketEnvVar = 'ARKARCHIVE_MCP_SOCKET';
const String kIpcTokenEnvVar = 'ARKARCHIVE_MCP_TOKEN';

/// 结构化错误码，取值与 CLI 侧 `ArkErrorCode` 保持一致。
abstract final class ArkErrorCode {
  static const String appNotRunning = 'APP_NOT_RUNNING';
  static const String versionMismatch = 'VERSION_MISMATCH';
  static const String unauthorized = 'UNAUTHORIZED';
  static const String invalidArgument = 'INVALID_ARGUMENT';
  static const String hostDisconnected = 'HOST_DISCONNECTED';
  static const String hostTimeout = 'HOST_TIMEOUT';
  static const String cancelled = 'CANCELLED';
  static const String hostProtocolError = 'HOST_PROTOCOL_ERROR';
  static const String internalError = 'INTERNAL_ERROR';
  static const String notAuthorized = 'NOT_AUTHORIZED';
  static const String revisionConflict = 'REVISION_CONFLICT';
  static const String assetMissing = 'ASSET_MISSING';
  static const String routeUnreachable = 'ROUTE_UNREACHABLE';
  static const String sessionNotFound = 'SESSION_NOT_FOUND';
  static const String jobNotFound = 'JOB_NOT_FOUND';
  static const String reportStale = 'REPORT_STALE';
}

/// 宿主允许外部 Agent 调用的工具白名单；不包含 `image_propose` 或任何配置/路径工具。
const List<String> kArkarchiveToolNames = [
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
  'story_job',
  'evidence_read',
  'story_undo',
  'story_focus',
];

const List<String> _evidenceNames = [
  'trace',
  'contactSheet',
  'frames',
  'audioEvents',
  'audioFeatures',
  'checks',
];

/// 按平台解析默认 socket 路径，规则与 CLI 的 `resolveArkarchiveSocketPath` 一致。
String resolveMcpSocketPath({
  Map<String, String>? environment,
  String? platform,
  String? home,
}) {
  final env = environment ?? Platform.environment;
  final target = platform ?? _currentPlatformName();
  final homeDirectory = home ?? _homeDirectoryFor(env, target);
  final String base;
  if (target == 'windows') {
    final appData = env['APPDATA'];
    base = appData != null && appData.trim().isNotEmpty
        ? appData
        : _joinPlatformPath(target, [homeDirectory, 'AppData', 'Roaming']);
  } else if (target == 'macos') {
    base = _joinPlatformPath(target, [
      homeDirectory,
      'Library',
      'Application Support',
    ]);
  } else {
    final xdg = env['XDG_DATA_HOME'];
    base = xdg != null && xdg.trim().isNotEmpty
        ? xdg
        : _joinPlatformPath(target, [homeDirectory, '.local', 'share']);
  }
  return _joinPlatformPath(target, [
    base,
    kIpcAppDataDirectoryName,
    kIpcSocketFileName,
  ]);
}

String _currentPlatformName() {
  if (Platform.isWindows) return 'windows';
  if (Platform.isMacOS) return 'macos';
  return 'linux';
}

String _homeDirectoryFor(Map<String, String> env, String platform) {
  final home = env['HOME'];
  if (home != null && home.trim().isNotEmpty) return home;
  if (platform == 'windows') {
    final profile = env['USERPROFILE'];
    if (profile != null && profile.trim().isNotEmpty) return profile;
  }
  return '';
}

String _joinPlatformPath(String platform, List<String> parts) {
  final separator = platform == 'windows' ? '\\' : '/';
  final cleaned = <String>[];
  for (final part in parts) {
    if (part.isEmpty) continue;
    cleaned.add(part);
  }
  if (cleaned.isEmpty) return separator;
  return cleaned
      .map(
        (part) => part.replaceAll(
          platform == 'windows' ? RegExp(r'[\\/]+$') : RegExp(r'/+$'),
          '',
        ),
      )
      .where((part) => part.isNotEmpty)
      .join(separator);
}

int? _majorVersionOf(String version) {
  final match = RegExp(r'^\s*(\d+)').firstMatch(version);
  return match == null ? null : int.tryParse(match.group(1)!);
}

/// 与 CLI 相同的帧解析器：同时支持 NDJSON 与 `Content-Length` 帧头。
class McpJsonFrameDecoder {
  static const List<int> _contentLengthHeader = [
    99, 111, 110, 116, 101, 110, 116, 45, 108, 101, 110, 103, 116, 104, 58,
  ];

  final List<int> _buffer = <int>[];

  List<McpFrameEvent> add(List<int> chunk) {
    if (chunk.isNotEmpty) _buffer.addAll(chunk);
    final events = <McpFrameEvent>[];
    while (_buffer.isNotEmpty) {
      final mode = _detectFrameMode();
      if (mode == _McpFrameMode.needMore) break;
      final event = mode == _McpFrameMode.contentLength
          ? _readContentLengthFrame()
          : _readLineFrame();
      if (event == null) break;
      events.add(event);
    }
    return events;
  }

  _McpFrameMode _detectFrameMode() {
    var start = 0;
    while (start < _buffer.length && _isWhitespace(_buffer[start])) {
      start++;
    }
    if (start >= _buffer.length) {
      _buffer.clear();
      return _McpFrameMode.needMore;
    }
    final remaining = _buffer.length - start;
    final compareLength = remaining < _contentLengthHeader.length
        ? remaining
        : _contentLengthHeader.length;
    var matchesPrefix = true;
    for (var i = 0; i < compareLength; i++) {
      var byte = _buffer[start + i];
      if (byte >= 65 && byte <= 90) byte += 32;
      if (byte != _contentLengthHeader[i]) {
        matchesPrefix = false;
        break;
      }
    }
    if (matchesPrefix) {
      return remaining < _contentLengthHeader.length
          ? _McpFrameMode.needMore
          : _McpFrameMode.contentLength;
    }
    return _McpFrameMode.line;
  }

  McpFrameEvent? _readLineFrame() {
    var newline = -1;
    for (var i = 0; i < _buffer.length; i++) {
      if (_buffer[i] == 10) {
        newline = i;
        break;
      }
    }
    if (newline < 0) return null;
    final lineBytes = _buffer.sublist(0, newline);
    _buffer.removeRange(0, newline + 1);
    final text = utf8.decode(lineBytes, allowMalformed: true).trim();
    if (text.isEmpty) return const McpFrameMalformed('空帧');
    return _decodeJsonFrame(text);
  }

  McpFrameEvent? _readContentLengthFrame() {
    var headerEnd = -1;
    var separatorLength = 0;
    for (var i = 0; i < _buffer.length; i++) {
      if (_buffer[i] == 10) {
        if (i + 1 < _buffer.length && _buffer[i + 1] == 10) {
          headerEnd = i;
          separatorLength = 2;
          break;
        }
        if (i + 2 < _buffer.length &&
            _buffer[i + 1] == 13 &&
            _buffer[i + 2] == 10) {
          headerEnd = i;
          separatorLength = 3;
          break;
        }
      }
    }
    if (headerEnd < 0) return null;
    final headerText = utf8.decode(
      _buffer.sublist(0, headerEnd),
      allowMalformed: true,
    );
    var contentLength = -1;
    for (final rawLine in headerText.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      final colon = line.indexOf(':');
      if (colon < 0) continue;
      final name = line.substring(0, colon).trim().toLowerCase();
      if (name == 'content-length') {
        contentLength = int.tryParse(line.substring(colon + 1).trim()) ?? -1;
      }
    }
    if (contentLength < 0) {
      _buffer.removeRange(0, headerEnd + 1 + separatorLength);
      return const McpFrameMalformed('Content-Length 帧头缺失或无效');
    }
    final bodyStart = headerEnd + 1 + separatorLength;
    if (_buffer.length < bodyStart + contentLength) return null;
    final bodyBytes = _buffer.sublist(bodyStart, bodyStart + contentLength);
    _buffer.removeRange(0, bodyStart + contentLength);
    final body = utf8.decode(bodyBytes, allowMalformed: true).trim();
    if (body.isEmpty) return const McpFrameMalformed('空帧');
    return _decodeJsonFrame(body);
  }

  McpFrameEvent _decodeJsonFrame(String text) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) {
        return McpFrameMessage(Map<String, dynamic>.from(decoded));
      }
      return const McpFrameMalformed('帧内容不是 JSON 对象');
    } on FormatException catch (error) {
      return McpFrameMalformed(error.message);
    }
  }

  static bool _isWhitespace(int byte) =>
      byte == 10 || byte == 13 || byte == 32 || byte == 9;
}

enum _McpFrameMode { line, contentLength, needMore }

sealed class McpFrameEvent {
  const McpFrameEvent();
}

class McpFrameMessage extends McpFrameEvent {
  const McpFrameMessage(this.message);

  final Map<String, dynamic> message;
}

class McpFrameMalformed extends McpFrameEvent {
  const McpFrameMalformed(this.error);

  final String error;
}

/// 与 CLI 相同的 NDJSON 编码：UTF-8、单行、末尾 `\n`、中文不转义。
Uint8List encodeMcpNdjsonFrame(Map<String, dynamic> message) =>
    Uint8List.fromList(utf8.encode('${jsonEncode(message)}\n'));

/// 温和定位回调：只作为 UI 建议，不强行抢焦点。
typedef McpFocusHandler =
    Future<Map<String, Object?>> Function({
      required String sessionId,
      required String projectId,
      String? sceneRef,
      String? beatRef,
      String? commandRef,
    });

/// 按 `sourceRef` 解析应用当前打开的工作区。
typedef McpWorkspaceResolver =
    EditorWorkspaceService? Function(String sourceRef, String projectId);

/// 缩略图生成器：返回 PNG 字节；返回 null 表示当前无法生成画面。
typedef McpThumbnailer = Future<Uint8List?> Function(Uint8List bytes, int maxSize);

class _McpConnection {
  _McpConnection(this.id, this.socket);

  final String id;
  final Socket socket;
  final McpJsonFrameDecoder decoder = McpJsonFrameDecoder();
  StreamSubscription<Uint8List>? subscription;
  final Map<String, _PendingRequest> pending = {};
  String? clientId;
  bool closed = false;
}

class _PendingRequest {
  bool cancelled = false;
}

class _McpJob {
  _McpJob({
    required this.jobId,
    required this.sessionId,
    required this.clientId,
    required this.projectId,
    required this.request,
    required this.createdAt,
  }) : updatedAt = createdAt;

  final String jobId;
  final String sessionId;
  final String clientId;
  final String projectId;
  final PreviewRequest request;
  final DateTime createdAt;
  DateTime updatedAt;
  final PreviewCancellationToken token = PreviewCancellationToken();
  final Completer<void> done = Completer<void>();
  String status = 'queued';
  String? reportId;
  Map<String, Object?>? error;
  bool cancelRequested = false;

  bool get isTerminal =>
      status == 'completed' || status == 'failed' || status == 'cancelled';

  void complete() {
    if (!done.isCompleted) done.complete();
  }
}

class _ReportOwner {
  const _ReportOwner({
    required this.clientId,
    required this.sessionId,
    required this.projectId,
  });

  final String clientId;
  final String sessionId;
  final String projectId;
}

class _GeneratedAsset {
  const _GeneratedAsset({
    required this.ref,
    required this.name,
    required this.bytes,
  });

  final String ref;
  final String name;
  final Uint8List bytes;
}

/// 桌面端 MCP 本机 IPC 宿主。
///
/// 负责在 AF_UNIX socket 上处理握手、NDJSON 请求/取消帧，并把 14 个白名单工具
/// 转发到已授权的工作区、试播服务与素材能力。所有权限、路径与图片外发门控都在
/// 此层复核，外部 Agent 永远拿不到真实工作区会话、写租约或磁盘路径。
class McpIpcHost extends ChangeNotifier {
  McpIpcHost({
    McpSessionAuth? auth,
    EditorWorkspaceService? workspace,
    McpWorkspaceResolver? workspaceResolver,
    StoryPreviewService? previewService,
    String? socketPath,
    String? endpointFilePath,
    this.hostName = '方舟档案室',
    this.hostVersion = '1.0.0',
    this.focusHandler,
    bool Function()? isAppForeground,
    bool Function()? isFocusFollowEnabled,
    McpThumbnailer? thumbnailer,
    this.maxJobsPerSession = 1,
    DateTime Function()? clock,
  }) : auth = auth ?? McpSessionAuth(),
       // ignore: prefer_initializing_formals
       _workspace = workspace,
       // ignore: prefer_initializing_formals
       _workspaceResolver = workspaceResolver,
       _previewService =
           previewService ??
           StoryPreviewService(renderer: StagePreviewFrameRenderer.basic()),
       _configuredSocketPath = socketPath,
       _configuredEndpointFilePath = endpointFilePath,
       _isAppForeground = isAppForeground ?? (() => true),
       _isFocusFollowEnabled = isFocusFollowEnabled ?? (() => true),
       _thumbnailer = thumbnailer ?? _defaultThumbnailer,
       _clock = clock ?? DateTime.now;

  bool _disposed = false;

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  final McpSessionAuth auth;
  final EditorWorkspaceService? _workspace;
  final McpWorkspaceResolver? _workspaceResolver;
  final StoryPreviewService _previewService;
  final String? _configuredSocketPath;
  final String? _configuredEndpointFilePath;
  final String hostName;
  final String hostVersion;
  final McpFocusHandler? focusHandler;
  final bool Function() _isAppForeground;
  final bool Function() _isFocusFollowEnabled;
  final McpThumbnailer _thumbnailer;
  final int maxJobsPerSession;
  final DateTime Function() _clock;

  final Set<_McpConnection> _connections = {};
  final Random _random = Random.secure();
  late int _connectionSequence = 0;
  ServerSocket? _server;
  String? _resolvedSocketPath;
  String? _resolvedEndpointFilePath;
  bool _running = false;
  bool _stopping = false;

  final Map<String, _McpJob> _jobs = {};
  final List<_McpJob> _previewQueue = [];
  _McpJob? _activePreviewJob;

  final Map<String, _ReportOwner> _reportOwners = {};
  // PreviewReport.sentFrameIds 由试播服务以不可变集合暴露，这里单独记录宿主实际外发的帧。
  final Map<String, Set<String>> _sentFrameIds = {};
  final Map<String, Map<String, Map<String, Object?>>> _undoResults = {};
  final Map<String, _GeneratedAsset> _generatedAssets = {};

  bool get isRunning => _running;

  String get socketPath =>
      _resolvedSocketPath ??
      _configuredSocketPath ??
      resolveMcpSocketPath(environment: _readEnvironment());

  String get endpointFilePath =>
      _resolvedEndpointFilePath ??
      _configuredEndpointFilePath ??
      _siblingEndpointPath(socketPath);

  /// 暴露给应用内授权界面的客户端列表（不包含令牌）。
  List<McpClientConnection> get clients => auth.clients;

  /// 暴露给设置页的活跃授权会话。
  List<McpSessionGrant> get activeSessions => auth.activeSessions;

  /// 切换单个活跃会话是否允许向外部 Agent 返回画面。
  bool setSessionAllowImageReturn(String sessionId, bool allow) {
    final changed = auth.setSessionAllowImageReturn(sessionId, allow);
    if (changed) notifyListeners();
    return changed;
  }

  String rotatePairingToken() {
    final token = auth.rotatePairingToken();
    notifyListeners();
    return token;
  }

  void invalidatePairingToken() {
    auth.invalidatePairingToken();
    notifyListeners();
  }

  /// 登记应用内生成图字节的不透明引用，供 `asset_import` / `asset_preview` 使用。
  void registerGeneratedAsset({
    required String ref,
    required Uint8List bytes,
    String? name,
  }) {
    if (ref.isEmpty || !RegExp(r'^gen_[A-Za-z0-9_-]+$').hasMatch(ref)) {
      throw const EditorToolError(
        code: ArkErrorCode.invalidArgument,
        message: 'generatedRef 必须为宿主签发的 gen_ 前缀引用',
      );
    }
    _generatedAssets[ref] = _GeneratedAsset(
      ref: ref,
      name: name ?? '$ref.png',
      bytes: bytes,
    );
  }

  /// 应用内用户授予某个客户端一个作品授权。
  McpProjectGrant authorizeProject(McpProjectGrant grant) {
    final authorized = auth.authorizeProject(grant);
    notifyListeners();
    return authorized;
  }

  /// 应用内用户接管作品：撤销旧会话写权限、取消在途任务并撤销工作区写租约。
  Future<List<McpSessionGrant>> takeoverProject(String projectId) async {
    final affected = auth.takeoverProject(projectId);
    _cancelJobsForProject(projectId);
    for (final grant in affected) {
      final workspace = _resolveWorkspace(grant.sourceRef, grant.projectId);
      if (workspace == null) continue;
      final session = workspace.sessionFor(grant.workspaceSessionId);
      if (session != null && session.permission.canWrite) {
        workspace.revokeSession(grant.workspaceSessionId);
      }
      // 若该会话仍是当前写者，用一次手动接管推进租约，旧租约立即失效。
      final writer = workspace.currentWriter;
      if (writer != null && writer.ownerKind != EditorSessionOwnerKind.manual) {
        try {
          workspace.takeover(ownerKind: EditorSessionOwnerKind.manual);
        } on EditorToolError {
          // 工作区状态已变化时忽略，后续写请求仍会由会话校验拒绝。
        }
      }
    }
    notifyListeners();
    return affected;
  }

  /// 撤销某个客户端及其全部会话与在途任务。
  Future<void> revokeClient(String clientId) async {
    final affected = auth.revokeClient(clientId);
    _cancelJobsForClient(clientId);
    _revokeWorkspaceSessions(affected);
    final connection = _connections
        .where((item) => item.clientId == clientId)
        .toList(growable: false);
    for (final item in connection) {
      await _closeConnection(item);
    }
    notifyListeners();
  }

  /// 撤销单个会话及其在途任务，并撤销对应工作区会话。
  Future<void> revokeSession(String sessionId) async {
    final grant = auth.session(sessionId);
    auth.revokeSession(sessionId);
    _cancelJobsForSession(sessionId);
    if (grant != null) _revokeWorkspaceSessions([grant]);
    notifyListeners();
  }

  void _revokeWorkspaceSessions(List<McpSessionGrant> grants) {
    for (final grant in grants) {
      final workspace = _resolveWorkspace(grant.sourceRef, grant.projectId);
      if (workspace == null) continue;
      try {
        workspace.revokeSession(grant.workspaceSessionId);
      } on Object {
        // 会话可能已被工作区清理。
      }
    }
  }

  // -------------------------------------------------------------------------
  // 生命周期与 socket
  // -------------------------------------------------------------------------

  Future<void> start() async {
    if (_running) return;
    _stopping = false;
    final path = socketPath;
    final endpoint = endpointFilePath;
    final directory = File(path).parent;
    await directory.create(recursive: true);
    if (FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      try {
        await File(path).delete();
      } on FileSystemException {
        // Unix socket 残留可能无法直接删除，交给 bind 报告真实错误。
      }
    }
    final server = await ServerSocket.bind(
      InternetAddress(path, type: InternetAddressType.unix),
      0,
    );
    _server = server;
    _resolvedSocketPath = path;
    _resolvedEndpointFilePath = endpoint;
    _running = true;
    server.listen(
      _accept,
      onError: (Object _) {},
      cancelOnError: false,
    );
    _writeEndpointFile(endpoint, path);
    notifyListeners();
  }

  Future<void> stop() async {
    if (!_running && _server == null) return;
    _stopping = true;
    final server = _server;
    _server = null;
    if (server != null) {
      try {
        await server.close();
      } on Object {
        // 已关闭时忽略。
      }
    }
    for (final connection in _connections.toList(growable: false)) {
      await _closeConnection(connection);
    }
    _cancelAllJobs();
    final path = _resolvedSocketPath ?? _configuredSocketPath;
    final endpoint = _resolvedEndpointFilePath ?? _configuredEndpointFilePath;
    if (endpoint != null) {
      try {
        final file = File(endpoint);
        if (await file.exists()) await file.delete();
      } on FileSystemException {
        // 清理失败不影响停止。
      }
    }
    if (path != null) {
      try {
        final file = File(path);
        if (await file.exists()) await file.delete();
      } on FileSystemException {
        // 清理失败不影响停止。
      }
    }
    _running = false;
    _stopping = false;
    notifyListeners();
  }

  void _writeEndpointFile(String endpointPath, String socketPath) {
    final file = File(endpointPath);
    final temp = File('$endpointPath.$pid.tmp');
    final payload = <String, Object?>{
      'socketPath': socketPath,
      'apiVersion': kIpcApiVersion,
      'hostName': hostName,
      'hostVersion': hostVersion,
      'pid': pid,
      'startedAt': _clock().toIso8601String(),
    };
    try {
      temp.writeAsStringSync(jsonEncode(payload), flush: true);
      if (file.existsSync()) file.deleteSync();
      temp.renameSync(endpointPath);
    } on FileSystemException {
      try {
        if (temp.existsSync()) temp.deleteSync();
      } on FileSystemException {
        // 忽略临时文件清理失败。
      }
    }
  }

  void _accept(Socket socket) {
    if (_stopping) {
      socket.destroy();
      return;
    }
    final connection = _McpConnection(
      'conn_${++_connectionSequence}_${_random.nextInt(1 << 30)}',
      socket,
    );
    _connections.add(connection);
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
    } on Object {
      // AF_UNIX 不支持该选项时忽略。
    }
    connection.subscription = socket.listen(
      (data) => _onSocketData(connection, data),
      onError: (Object _) => unawaited(_closeConnection(connection)),
      onDone: () => unawaited(_closeConnection(connection)),
      cancelOnError: false,
    );
  }

  void _onSocketData(_McpConnection connection, Uint8List data) {
    if (connection.closed) return;
    for (final event in connection.decoder.add(data)) {
      switch (event) {
        case McpFrameMessage(:final message):
          _onFrame(connection, message);
        case McpFrameMalformed():
          // 畸形帧按协议忽略，不中断后续帧处理。
          break;
      }
    }
  }

  void _onFrame(_McpConnection connection, Map<String, dynamic> frame) {
    final type = frame['type'];
    final id = frame['id'];
    if (type == 'hello') {
      _handleHello(connection, frame);
      return;
    }
    if (type == 'cancel') {
      if (id is String) {
        connection.pending[id]?.cancelled = true;
      }
      return;
    }
    if (type != 'request') return;
    if (id is! String || id.isEmpty) return;
    final method = frame['method'];
    if (method is! String || method.isEmpty) {
      _writeFrame(connection, _errorFrame(id, const EditorToolError(
        code: ArkErrorCode.invalidArgument,
        message: '请求缺少 method',
      )));
      return;
    }
    if (connection.clientId == null) {
      _writeFrame(connection, _errorFrame(id, const EditorToolError(
        code: ArkErrorCode.unauthorized,
        message: '请先完成 hello 握手',
      )));
      return;
    }
    final params = frame['params'] is Map
        ? Map<String, Object?>.from(frame['params'] as Map)
        : <String, Object?>{};
    final pending = _PendingRequest();
    connection.pending[id] = pending;
    final clientId = connection.clientId!;
    auth.touchClient(clientId);
    unawaited(() async {
      late Map<String, Object?> response;
      try {
        final result = await _dispatchTool(connection, clientId, method, params);
        if (pending.cancelled) {
          response = _errorFrame(id, const EditorToolError(
            code: ArkErrorCode.cancelled,
            message: '请求已被客户端取消',
            retryable: true,
          ));
        } else {
          response = <String, Object?>{'type': 'response', 'id': id, 'ok': true, 'result': result};
        }
      } on EditorToolError catch (error) {
        response = _errorFrame(id, error);
      } on FormatException catch (error) {
        response = _errorFrame(id, EditorToolError(
          code: ArkErrorCode.invalidArgument,
          message: '参数格式无效：${error.message}',
        ));
      } on ArgumentError catch (error) {
        response = _errorFrame(id, EditorToolError(
          code: ArkErrorCode.invalidArgument,
          message: '参数无效：${error.message}',
        ));
      } on Object catch (error) {
        response = _errorFrame(id, EditorToolError(
          code: ArkErrorCode.internalError,
          message: '宿主处理请求时发生内部错误：$error',
          retryable: true,
        ));
      } finally {
        connection.pending.remove(id);
      }
      if (!connection.closed) {
        _writeFrame(connection, response);
      }
    }());
  }

  void _handleHello(_McpConnection connection, Map<String, dynamic> frame) {
    final id = frame['id'];
    final Map<String, Object?> ack = <String, Object?>{
      'type': 'hello_ack',
      if (id is String) 'id': id,
      'apiVersion': kIpcApiVersion,
      'hostName': hostName,
      'hostVersion': hostVersion,
    };
    void fail(EditorToolError error) {
      ack['ok'] = false;
      ack['error'] = _errorPayload(error);
      _writeFrame(connection, ack);
    }

    if (connection.clientId != null) {
      fail(const EditorToolError(
        code: ArkErrorCode.hostProtocolError,
        message: '同一连接不能重复握手',
      ));
      return;
    }
    if (frame['protocol'] != kIpcProtocolName) {
      fail(const EditorToolError(
        code: ArkErrorCode.hostProtocolError,
        message: '本机 IPC 协议名不匹配',
      ));
      return;
    }
    final requestedApi = frame['apiVersion'];
    if (requestedApi is! String ||
        _majorVersionOf(requestedApi) != _majorVersionOf(kIpcApiVersion)) {
      fail(const EditorToolError(
        code: ArkErrorCode.versionMismatch,
        message: '桌面应用与本机 MCP 服务接口版本不兼容',
        suggestedAction: '请更新桌面应用与 arkarchive-mcp 到匹配版本；版本不匹配时仅允许诊断',
      ));
      return;
    }
    final token = frame['token'];
    if (!auth.verifyPairingToken(token is String ? token : null)) {
      fail(const EditorToolError(
        code: ArkErrorCode.unauthorized,
        message: '配对令牌无效、已过期或已被旋转失效',
        suggestedAction: '请在桌面应用中重新查看配对令牌并重新连接',
      ));
      return;
    }
    final rawName = frame['clientName'];
    final client = auth.registerClient(
      clientName: rawName is String && rawName.trim().isNotEmpty
          ? rawName
          : 'mcp-client',
    );
    connection.clientId = client.clientId;
    ack['ok'] = true;
    ack['sessionId'] = client.clientId;
    ack['capabilities'] = <String, Object?>{
      'tools': kArkarchiveToolNames,
      'maxJobsPerSession': maxJobsPerSession,
      'imageReturnRequiresGlobalAndSessionConsent': true,
      'focusSupported': focusHandler != null,
    };
    _writeFrame(connection, ack);
    notifyListeners();
  }

  Future<void> _closeConnection(_McpConnection connection) async {
    if (connection.closed) return;
    connection.closed = true;
    _connections.remove(connection);
    final subscription = connection.subscription;
    connection.subscription = null;
    if (subscription != null) {
      try {
        await subscription.cancel();
      } on Object {
        // 已断开时忽略。
      }
    }
    try {
      connection.socket.destroy();
    } on Object {
      // 已销毁时忽略。
    }
    connection.pending.clear();
    final clientId = connection.clientId;
    connection.clientId = null;
    if (clientId != null) {
      final affected = auth.disconnectClient(clientId);
      _cancelJobsForClient(clientId);
      _revokeWorkspaceSessions(affected);
      notifyListeners();
    }
  }

  void _writeFrame(_McpConnection connection, Map<String, Object?> frame) {
    if (connection.closed) return;
    try {
      connection.socket.add(encodeMcpNdjsonFrame(frame));
    } on Object {
      unawaited(_closeConnection(connection));
    }
  }


  Map<String, Object?> _errorFrame(String id, EditorToolError error) => {
    'type': 'response',
    'id': id,
    'ok': false,
    'error': _errorPayload(error),
  };

  EditorToolError _mapToolError(EditorToolError error) {
    if (error.code == EditorToolError.permissionDenied ||
        error.code == EditorToolError.sessionRevoked) {
      return EditorToolError(
        code: ArkErrorCode.notAuthorized,
        message: error.message,
        location: error.location,
        retryable: false,
        suggestedAction: error.suggestedAction,
        failedOpIndex: error.failedOpIndex,
        details: {...error.details, 'hostCode': error.code},
      );
    }
    return error;
  }

  Map<String, Object?> _errorPayload(EditorToolError raw) {
    final error = _mapToolError(raw);
    final details = <String, Object?>{...error.details};
    if (error.failedOpIndex != null) {
      details['failedOpIndex'] = error.failedOpIndex;
    }
    if (error.location != null) details['location'] = error.location;
    return <String, Object?>{
      'code': error.code,
      'message': error.message,
      if (error.suggestedAction.isNotEmpty) 'hint': error.suggestedAction,
      'retryable': error.retryable,
      if (details.isNotEmpty) 'details': details,
    };
  }

  Map<String, Object?> _envelope({
    required Map<String, Object?> structured,
    String? text,
    List<Map<String, Object?>> images = const [],
  }) {
    return <String, Object?>{
      'text': text ?? jsonEncode(structured),
      'structured': structured,
      'images': images,
    };
  }

  // -------------------------------------------------------------------------
  // 工具分发
  // -------------------------------------------------------------------------

  Future<Map<String, Object?>> _dispatchTool(
    _McpConnection connection,
    String clientId,
    String method,
    Map<String, Object?> params,
  ) async {
    switch (method) {
      case 'story_status':
        return _storyStatus(clientId);
      case 'story_open':
        return _storyOpen(clientId, params);
      case 'story_read':
        return _storyRead(clientId, params);
      case 'command_catalog':
        return _commandCatalog(params);
      case 'asset_search':
        return _assetSearch(clientId, params);
      case 'asset_preview':
        return _assetPreview(clientId, params);
      case 'asset_import':
        return _assetImport(clientId, params);
      case 'story_patch':
        return _storyPatch(clientId, params);
      case 'story_validate':
        return _storyValidate(clientId, params);
      case 'story_preview':
        return _storyPreview(clientId, params);
      case 'story_job':
        return _storyJob(clientId, params);
      case 'evidence_read':
        return _evidenceRead(clientId, params);
      case 'story_undo':
        return _storyUndo(clientId, params);
      case 'story_focus':
        return _storyFocus(clientId, params);
      default:
        // 未知工具名与 image_propose 一律不暴露、不执行。
        throw const EditorToolError(
          code: ArkErrorCode.invalidArgument,
          message: '未知工具或该工具未对外暴露',
        );
    }
  }

  Map<String, Object?> _storyStatus(String clientId) {
    final connection = auth.client(clientId);
    final authorized = connection?.isAuthorized ?? false;
    final projects = authorized
        ? [
            for (final grant in auth.projectGrantsForClient(clientId))
              grant.toJson(),
          ]
        : const <Map<String, Object?>>[];
    final sessions = authorized
        ? [
            for (final grant in auth.sessionsForClient(clientId))
              grant.toJson(),
          ]
        : const <Map<String, Object?>>[];
    final structured = <String, Object?>{
      'running': true,
      'apiVersion': kIpcApiVersion,
      'mcpProtocolVersion': kMcpProtocolVersion,
      'hostName': hostName,
      'hostVersion': hostVersion,
      'client': connection?.toJson(),
      'authorized': authorized,
      'canWrite': connection?.canWrite ?? false,
      'capabilities': <String, Object?>{
        'tools': kArkarchiveToolNames,
        'imageEgressAllowed': true,
        'imageReturnRequiresSessionConsent': true,
        'focusSupported': focusHandler != null,
        'unknownToolsRejected': true,
      },
      'limits': <String, Object?>{
        'maxJobsPerSession': maxJobsPerSession,
        'maxWaitMs': 30000,
        'maxPreviewFrames': 12,
      },
      'authorizedProjects': projects,
      'activeSessions': sessions,
      'notes': authorized
          ? const ['仅返回当前连接已授权的作品与会话；图片返回需当前会话允许。']
          : const ['尚未获得任何作品授权；请用户在应用内选择作品并授权后再调用 story_open。'],
    };
    return _envelope(
      structured: structured,
      text: authorized ? '方舟档案室桌面宿主运行中，已授权当前连接。' : '方舟档案室桌面宿主运行中，当前连接尚未授权任何作品。',
    );
  }

  Future<Map<String, Object?>> _storyOpen(
    String clientId,
    Map<String, Object?> params,
  ) async {
    final connection = auth.client(clientId);
    if (connection == null || !connection.isActive) {
      throw const EditorToolError(
        code: ArkErrorCode.notAuthorized,
        message: '客户端连接已失效',
      );
    }
    final mode = _stringParam(params, 'mode') ?? 'copy';
    if (!const ['new', 'copy', 'resume'].contains(mode)) {
      throw const EditorToolError(
        code: ArkErrorCode.invalidArgument,
        message: 'mode 只能是 new、copy 或 resume',
      );
    }
    final requestedSource = _stringParam(params, 'sourceRef');
    McpProjectGrant? projectGrant;
    if (requestedSource != null) {
      projectGrant = auth.projectGrantForClient(clientId, requestedSource);
    } else {
      final all = auth.projectGrantsForClient(clientId);
      if (all.length == 1) projectGrant = all.single;
      if (all.length > 1) {
        throw const EditorToolError(
          code: ArkErrorCode.invalidArgument,
          message: '存在多个已授权作品，请显式传入 sourceRef',
        );
      }
    }
    if (projectGrant == null) {
      throw const EditorToolError(
        code: ArkErrorCode.notAuthorized,
        message: '该来源引用未被应用授权，或当前连接尚未获得作品授权',
        suggestedAction: '请用户在应用内选择并授权作品底稿',
      );
    }
    final workspace = _resolveWorkspace(
      projectGrant.sourceRef,
      projectGrant.projectId,
    );
    if (workspace == null) {
      throw EditorToolError(
        code: ArkErrorCode.sessionNotFound,
        message: '对应作品工作区尚未在桌面应用中打开',
        suggestedAction: '请用户先在应用内打开该作品并保持工作副本已加载',
      );
    }
    if (mode == 'resume') {
      final existing = auth
          .sessionsForClient(clientId)
          .where(
            (grant) =>
                grant.projectId == projectGrant!.projectId &&
                workspace.sessionFor(grant.workspaceSessionId) != null,
          )
          .toList(growable: false);
      if (existing.isNotEmpty) {
        final grant = existing.last;
        return _sessionOpenResult(
          workspace: workspace,
          grant: grant,
          resumed: true,
        );
      }
    }
    final wantWrite = projectGrant.writable;
    if (wantWrite) {
      final writer = workspace.currentWriter;
      if (writer != null && writer.ownerKind == EditorSessionOwnerKind.manual) {
        throw const EditorToolError(
          code: ArkErrorCode.notAuthorized,
          message: '用户正在手动编辑该作品，外部会话不能自动取得写权限',
          suggestedAction: '请用户在应用内显式移交写权限后再重试',
        );
      }
    }
    final EditorSession workspaceSession;
    try {
      workspaceSession = workspace.openSession(
        ownerKind: EditorSessionOwnerKind.mcp,
        permission: _buildSessionPermission(projectGrant),
        scope: wantWrite ? projectGrant.writeScope : projectGrant.readScope,
      );
    } on EditorToolError catch (error) {
      if (error.code == EditorToolError.permissionDenied &&
          wantWrite &&
          workspace.currentWriter != null) {
        throw const EditorToolError(
          code: ArkErrorCode.notAuthorized,
          message: '当前作品已有写会话，不能同时授予第二个写许可',
          suggestedAction: '请用户接管或撤销旧会话后再移交写权限',
        );
      }
      rethrow;
    }
    final grant = auth.createSession(
      clientId: clientId,
      projectGrant: projectGrant,
      workspaceSessionId: workspaceSession.id,
      leaseToken: workspaceSession.leaseToken,
    );
    notifyListeners();
    return _sessionOpenResult(
      workspace: workspace,
      grant: grant,
      resumed: false,
    );
  }

  Future<Map<String, Object?>> _sessionOpenResult({
    required EditorWorkspaceService workspace,
    required McpSessionGrant grant,
    required bool resumed,
  }) async {
    final outline = await workspace.storyRead(
      sessionId: grant.workspaceSessionId,
      view: 'outline',
      limit: 200,
    );
    return _envelope(
      structured: <String, Object?>{
        'sessionId': grant.sessionId,
        'projectId': grant.projectId,
        'revision': workspace.revision,
        'canWrite': grant.writable,
        'resumed': resumed,
        'readScope': grant.readScope.toJson(),
        if (grant.canWrite) 'writeScope': grant.writeScope.toJson(),
        'outline': outline.toJson(),
        'activeContext': workspace.activeContext?.toJson(),
      },
    );
  }

  SessionPermission _buildSessionPermission(McpProjectGrant grant) {
    final dirs = <String>{...grant.allowedImportDirs};
    for (final raw in grant.allowedImportDirs) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      try {
        if (Directory(trimmed).existsSync()) {
          dirs.add(Directory(trimmed).resolveSymbolicLinksSync());
        }
      } on FileSystemException {
        // 目录无法解析时保留原始路径，工作区仍会按字符串边界拒绝越界文件。
      }
    }
    return grant.writable
        ? SessionPermission.readWrite(
            allowImageEgress: grant.allowImageReturn,
            allowedAttachmentRefs: grant.allowedAttachmentRefs,
            allowedImportDirs: dirs,
          )
        : SessionPermission.readOnly(
            allowImageEgress: grant.allowImageReturn,
            allowedAttachmentRefs: grant.allowedAttachmentRefs,
            allowedImportDirs: dirs,
          );
  }

  Future<Map<String, Object?>> _storyRead(
    String clientId,
    Map<String, Object?> params,
  ) async {
    final grant = auth.requireSession(
      _requiredString(params, 'sessionId'),
      clientId: clientId,
    );
    final workspace = _requireWorkspace(grant);
    final view = _stringParam(params, 'view') ?? 'outline';
    final ref = _stringParam(params, 'ref');
    final cursor = _intParam(params, 'cursor');
    final limit = _intParam(params, 'limit');
    final compareRevision = _intParam(params, 'compareRevision');
    final result = await workspace.storyRead(
      sessionId: grant.workspaceSessionId,
      view: view,
      ref: ref,
      scope: grant.readScope,
      cursor: cursor,
      limit: limit,
      compareRevision: compareRevision,
    );
    return _envelope(structured: result.toJson());
  }

  Map<String, Object?> _commandCatalog(Map<String, Object?> params) {
    final rawCommands = params['commands'];
    final commandNames = rawCommands is List
        ? [
            for (final item in rawCommands)
              if (item is String && item.trim().isNotEmpty) item.trim(),
          ]
        : null;
    final result = CommandCatalog.instance.query(
      keyword: _stringParam(params, 'keyword'),
      category: _stringParam(params, 'category'),
      commandName:
          _stringParam(params, 'command') ??
          _stringParam(params, 'commandName'),
      commandNames: commandNames,
      includeExamples: _boolParam(params, 'includeExamples') ?? true,
    );
    return _envelope(structured: result.toJson());
  }

  Future<Map<String, Object?>> _assetSearch(
    String clientId,
    Map<String, Object?> params,
  ) async {
    final grant = auth.requireSession(
      _requiredString(params, 'sessionId'),
      clientId: clientId,
    );
    final workspace = _requireWorkspace(grant);
    final result = await workspace.assetSearch(
      sessionId: grant.workspaceSessionId,
      keyword: _stringParam(params, 'keyword'),
      type: _stringParam(params, 'type'),
      category: _stringParam(params, 'category'),
      includeMaterials: _boolParam(params, 'includeMaterials') ?? false,
    );
    final items = <Map<String, Object?>>[];
    for (final candidate in result.items) {
      final json = candidate.toJson();
      if (candidate.source == 'importDir') {
        // 宿主把真实磁盘路径替换为不透明 importEntryRef；越界符号链接直接丢弃。
        try {
          final ref = auth.registerImportEntry(
            sessionId: grant.sessionId,
            path: candidate.key,
          );
          json
            ..remove('uri')
            ..['key'] = ref
            ..['importEntryRef'] = ref
            ..remove('path')
            ..remove('directoryPath');
        } on EditorToolError {
          continue;
        }
      }
      items.add(json);
    }
    return _envelope(
      structured: <String, Object?>{
        'items': items,
        'note': result.note,
        if (result.categories.isNotEmpty) 'categories': result.categories,
      },
    );
  }

  Future<Map<String, Object?>> _assetPreview(
    String clientId,
    Map<String, Object?> params,
  ) async {
    final grant = auth.requireSession(
      _requiredString(params, 'sessionId'),
      clientId: clientId,
    );
    final workspace = _requireWorkspace(grant);
    final ref =
        _stringParam(params, 'assetRef') ?? _stringParam(params, 'assetKey');
    final importEntryRef = _stringParam(params, 'importEntryRef');
    final attachmentRef = _stringParam(params, 'attachmentRef');
    final generatedRef = _stringParam(params, 'generatedRef');
    if (ref == null &&
        importEntryRef == null &&
        attachmentRef == null &&
        generatedRef == null) {
      throw const EditorToolError(
        code: ArkErrorCode.invalidArgument,
        message: 'asset_preview 需要 assetRef、importEntryRef、attachmentRef 或 generatedRef',
      );
    }
    final size = (_intParam(params, 'size') ?? 512).clamp(32, 2048);
    final resolved = await _resolveAssetBytes(
      grant: grant,
      workspace: workspace,
      assetRef: ref,
      attachmentRef: attachmentRef,
      importEntryRef: importEntryRef,
      generatedRef: generatedRef,
    );
    final info = EditorMediaProbe.inspect(resolved.bytes);
    final kind = info?.isAudio == true
        ? 'audio'
        : info?.isImage == true
        ? 'image'
        : 'unknown';
    final structured = <String, Object?>{
      'assetRef': resolved.ref,
      'name': resolved.name,
      'kind': kind,
      'mime': info?.mime ?? resolved.mime,
      'sizeBytes': resolved.bytes.length,
      if ((info?.width ?? resolved.width) > 0) 'width': info?.width ?? resolved.width,
      if ((info?.height ?? resolved.height) > 0) 'height': info?.height ?? resolved.height,
      'source': resolved.source,
    };
    List<Map<String, Object?>> images = const [];
    if (kind == 'audio') {
      final range = params['audioRange'];
      final features = await const AudioFeatureExtractor().analyzeBytes(
        resolved.bytes,
        formatHint: resolved.name.contains('.')
            ? resolved.name.split('.').last
            : null,
      );
      structured['audioFeatures'] = features.toJson();
      if (range is Map) {
        structured['audioRange'] = <String, Object?>{
          if (range['startMs'] is num) 'startMs': (range['startMs'] as num).toInt(),
          if (range['endMs'] is num) 'endMs': (range['endMs'] as num).toInt(),
        };
      }
    } else if (kind == 'image') {
      final canReturn = auth.canReturnImages(grant);
      if (!canReturn) {
        structured['imageEgressBlocked'] = true;
        structured['visualReviewRequired'] = true;
        structured['note'] = '当前会话未允许返回图片，未返回图片字节；画面待人工复核。';
      } else {
        final thumb = await _thumbnailer(resolved.bytes, size);
        if (thumb == null || thumb.isEmpty) {
          structured['thumbnailUnavailable'] = true;
          structured['visualReviewRequired'] = true;
        } else {
          images = [
            <String, Object?>{
              'mimeType': 'image/png',
              'data': base64Encode(thumb),
            },
          ];
          structured['imageReturned'] = true;
          structured['thumbnail'] = <String, Object?>{
            'mimeType': 'image/png',
            'bytes': thumb.length,
            'maxSize': size,
          };
        }
      }
    }
    return _envelope(structured: structured, images: images);
  }

  Future<Map<String, Object?>> _assetImport(
    String clientId,
    Map<String, Object?> params,
  ) async {
    final grant = auth.requireSession(
      _requiredString(params, 'sessionId'),
      clientId: clientId,
      write: true,
    );
    final workspace = _requireWorkspace(grant);
    final workspaceSession = workspace.sessionFor(grant.workspaceSessionId);
    if (workspaceSession == null || workspaceSession.revoked) {
      throw const EditorToolError(
        code: ArkErrorCode.notAuthorized,
        message: '工作区会话已失效',
      );
    }
    final leaseToken = grant.leaseToken ?? workspaceSession.leaseToken;
    if (leaseToken == null) {
      throw const EditorToolError(
        code: ArkErrorCode.notAuthorized,
        message: '当前会话没有有效写租约',
      );
    }
    final attachmentRef = _stringParam(params, 'attachmentRef');
    final importEntryRef = _stringParam(params, 'importEntryRef');
    final generatedRef = _stringParam(params, 'generatedRef');
    final provided = [
      attachmentRef != null,
      importEntryRef != null,
      generatedRef != null,
    ].where((value) => value).length;
    if (provided != 1) {
      throw const EditorToolError(
        code: ArkErrorCode.invalidArgument,
        message: 'asset_import 必须且只能提供 attachmentRef、importEntryRef、generatedRef 之一',
      );
    }
    AssetImportResult result;
    if (attachmentRef != null) {
      if (!grant.allowedAttachmentRefs.contains(attachmentRef)) {
        throw const EditorToolError(
          code: ArkErrorCode.notAuthorized,
          message: '当前会话没有该附件的导入授权',
        );
      }
      result = await workspace.assetImport(
        sessionId: grant.workspaceSessionId,
        leaseToken: leaseToken,
        attachmentRef: attachmentRef,
      );
    } else if (importEntryRef != null) {
      final realPath = auth.resolveAuthorizedImportPath(
        sessionId: grant.sessionId,
        importEntryRef: importEntryRef,
      );
      result = await workspace.assetImport(
        sessionId: grant.workspaceSessionId,
        leaseToken: leaseToken,
        directoryPath: realPath,
      );
    } else {
      final generated = _generatedAssets[generatedRef];
      if (generated == null) {
        throw const EditorToolError(
          code: ArkErrorCode.assetMissing,
          message: 'generatedRef 不存在或已失效',
        );
      }
      result = await workspace.assetImport(
        sessionId: grant.workspaceSessionId,
        leaseToken: leaseToken,
        bytes: generated.bytes,
        name: generated.name,
      );
    }
    return _envelope(
      structured: <String, Object?>{
        ...result.toJson(),
        'usage': _stringParam(params, 'usage'),
      },
    );
  }

  Future<Map<String, Object?>> _storyPatch(
    String clientId,
    Map<String, Object?> params,
  ) async {
    final grant = auth.requireSession(
      _requiredString(params, 'sessionId'),
      clientId: clientId,
      write: true,
    );
    final workspace = _requireWorkspace(grant);
    final workspaceSession = workspace.sessionFor(grant.workspaceSessionId);
    final leaseToken = grant.leaseToken ?? workspaceSession?.leaseToken;
    if (workspaceSession == null || leaseToken == null) {
      throw const EditorToolError(
        code: ArkErrorCode.notAuthorized,
        message: '写租约已失效，请用户在应用内重新移交写权限',
      );
    }
    final baseRevision = _requiredInt(params, 'baseRevision');
    final requestId = _requiredString(params, 'requestId');
    final rawOperations = params['operations'];
    if (rawOperations is! List) {
      throw const EditorToolError(
        code: ArkErrorCode.invalidArgument,
        message: 'operations 必须是编辑操作数组',
      );
    }
    final operations = <Map<String, Object?>>[];
    for (final item in rawOperations) {
      if (item is! Map) {
        throw const EditorToolError(
          code: ArkErrorCode.invalidArgument,
          message: 'operations 中的每一项必须是对象',
        );
      }
      operations.add(Map<String, Object?>.from(item));
    }
    final dryRun = _boolParam(params, 'dryRun') ?? false;
    final outcome = await workspace.applyPatch(
      sessionId: grant.workspaceSessionId,
      leaseToken: leaseToken,
      baseRevision: baseRevision,
      operations: operations,
      requestId: requestId,
      dryRun: dryRun,
    );
    if (!dryRun && outcome.applied) {
      _markSessionReportsStale(grant.sessionId);
    }
    return _envelope(
      structured: <String, Object?>{
        ...outcome.toJson(),
        'sessionId': grant.sessionId,
      },
    );
  }

  Future<Map<String, Object?>> _storyValidate(
    String clientId,
    Map<String, Object?> params,
  ) async {
    final grant = auth.requireSession(
      _requiredString(params, 'sessionId'),
      clientId: clientId,
    );
    final workspace = _requireWorkspace(grant);
    final requestedRevision = _intParam(params, 'revision');
    if (requestedRevision != null && requestedRevision != workspace.revision) {
      throw EditorToolError(
        code: ArkErrorCode.revisionConflict,
        message: '请求校验的版本与当前版本不一致',
        retryable: true,
        details: {
          'currentRevision': workspace.revision,
          'requestedRevision': requestedRevision,
        },
      );
    }
    final result = await workspace.storyValidate(
      sessionId: grant.workspaceSessionId,
    );
    return _envelope(structured: result.toJson());
  }

  Future<Map<String, Object?>> _storyPreview(
    String clientId,
    Map<String, Object?> params,
  ) async {
    final grant = auth.requireSession(
      _requiredString(params, 'sessionId'),
      clientId: clientId,
    );
    final workspace = _requireWorkspace(grant);
    final requestedRevision = _intParam(params, 'revision');
    if (requestedRevision != null && requestedRevision != workspace.revision) {
      throw EditorToolError(
        code: ArkErrorCode.revisionConflict,
        message: '请求试播的版本与当前版本不一致',
        retryable: true,
        details: {
          'currentRevision': workspace.revision,
          'requestedRevision': requestedRevision,
        },
      );
    }
    final activeJobs = _jobs.values
        .where(
          (job) =>
              job.sessionId == grant.sessionId && !job.isTerminal,
        )
        .length;
    if (activeJobs >= maxJobsPerSession) {
      throw const EditorToolError(
        code: ArkErrorCode.invalidArgument,
        message: '当前会话的试播/检查任务已达并发上限，请先等待或取消已有任务',
        suggestedAction: '调用 story_job 查询或取消已有任务后再试',
      );
    }
    final request = _buildPreviewRequest(workspace, params);
    final job = _McpJob(
      jobId: 'job_${_randomToken(18)}',
      sessionId: grant.sessionId,
      clientId: clientId,
      projectId: grant.projectId,
      request: request,
      createdAt: _clock(),
    );
    _jobs[job.jobId] = job;
    _previewQueue.add(job);
    unawaited(_pumpPreviewQueue());
    final waitMs = (_intParam(params, 'waitMs') ?? 0).clamp(0, 30000);
    if (waitMs > 0) {
      await job.done.future.timeout(
        Duration(milliseconds: waitMs),
        onTimeout: () {},
      );
    }
    final result = _jobResultEnvelope(job);
    if (job.isTerminal) {
      return result;
    }
    return _envelope(
      structured: <String, Object?>{
        'jobId': job.jobId,
        'sessionId': grant.sessionId,
        'status': job.status,
        'reportId': job.reportId,
        'note': '试播在后台运行，请调用 story_job 查询或取消。',
      },
    );
  }

  PreviewRequest _buildPreviewRequest(
    EditorWorkspaceService workspace,
    Map<String, Object?> params,
  ) {
    final profileName = _stringParam(params, 'profile');
    final profile = switch (profileName) {
      null || 'export' => PreviewProfile.export,
      'playback' => PreviewProfile.playback,
      _ => throw const EditorToolError(
        code: ArkErrorCode.invalidArgument,
        message: 'profile 只能是 playback 或 export',
      ),
    };
    final range = _parseRange(params['range']);
    final route = _parseRoute(params['route']);
    final samples = <PreviewSample>[];
    final rawSamples = params['samples'];
    if (rawSamples is List) {
      for (final raw in rawSamples) {
        if (raw is! Map) continue;
        final commandRef = raw['commandRef'];
        if (commandRef is! String || commandRef.isEmpty) continue;
        final label = raw['label'] is String ? raw['label'] as String : '';
        final offsets = raw['offsetMs'];
        if (offsets is List && offsets.isNotEmpty) {
          for (final offset in offsets) {
            if (offset is num) {
              samples.add(
                PreviewSample.atRef(
                  commandRef,
                  offset: offset.toDouble(),
                  label: label,
                ),
              );
            }
          }
        } else {
          samples.add(PreviewSample.atRef(commandRef, label: label));
        }
      }
    }
    final evidence = <PreviewEvidenceKind>{};
    final rawEvidence = params['evidence'];
    if (rawEvidence is List) {
      for (final name in rawEvidence) {
        if (name is! String) continue;
        if (!_evidenceNames.contains(name)) {
          throw EditorToolError(
            code: ArkErrorCode.invalidArgument,
            message: '不支持的 evidence 类型：$name',
          );
        }
        switch (name) {
          case 'trace':
            evidence.add(PreviewEvidenceKind.trace);
          case 'contactSheet':
            evidence.add(PreviewEvidenceKind.contactSheet);
          case 'frames':
            evidence.add(PreviewEvidenceKind.frames);
          case 'audioEvents':
            evidence.add(PreviewEvidenceKind.audioEvents);
          case 'audioFeatures':
            evidence.add(PreviewEvidenceKind.audioFeatures);
          case 'checks':
            // checks 结果随报告 conditions 一起返回，无需单独证据枚举。
            break;
        }
      }
    }
    if (evidence.isEmpty) {
      evidence.addAll(const {
        PreviewEvidenceKind.trace,
        PreviewEvidenceKind.audioEvents,
      });
    }
    final assetDigests = <String, String>{
      for (final asset in workspace.project.assets.values)
        asset.key: asset.key.replaceFirst('local_', ''),
    };
    return PreviewRequest(
      project: workspace.project,
      revision: workspace.revision,
      assetDigests: assetDigests,
      range: range,
      route: route,
      profile: profile,
      samples: samples,
      evidence: evidence,
      renderer: null,
    );
  }

  PreviewRange _parseRange(Object? raw) {
    if (raw is! Map) return const PreviewRange();
    return PreviewRange(
      fromScene: _asInt(raw['fromScene']) ?? 0,
      fromBeat: _asInt(raw['fromBeat']) ?? 0,
      toScene: _asInt(raw['toScene']),
      toBeat: _asInt(raw['toBeat']),
      fromCommand: _asInt(raw['fromCommand']),
      toCommand: _asInt(raw['toCommand']),
    );
  }

  PreviewRoute _parseRoute(Object? raw) {
    if (raw == null) return PreviewRoute.empty;
    if (raw is Map) {
      final byIndex = <int, String>{};
      final byRef = <String, String>{};
      final rawIndex = raw['byCommandIndex'];
      if (rawIndex is Map) {
        for (final entry in rawIndex.entries) {
          final index = int.tryParse('${entry.key}');
          if (index != null && entry.value is String) {
            byIndex[index] = entry.value as String;
          }
        }
      }
      final rawRef = raw['byCommandRef'];
      if (rawRef is Map) {
        for (final entry in rawRef.entries) {
          if (entry.key is String && entry.value is String) {
            byRef[entry.key as String] = entry.value as String;
          }
        }
      }
      return PreviewRoute(byCommandIndex: byIndex, byCommandRef: byRef);
    }
    if (raw is List) {
      final byRef = <String, String>{};
      for (final item in raw) {
        if (item is! String || item.isEmpty) continue;
        final separator = item.contains('=') ? '=' : ':';
        final index = item.indexOf(separator);
        if (index <= 0 || index >= item.length - 1) continue;
        byRef[item.substring(0, index).trim()] = item.substring(index + 1).trim();
      }
      return PreviewRoute(byCommandRef: byRef);
    }
    throw const EditorToolError(
      code: ArkErrorCode.invalidArgument,
      message: 'route 必须是分支选择数组或 byCommandRef 映射',
    );
  }

  Future<void> _pumpPreviewQueue() async {
    if (_activePreviewJob != null) return;
    while (_previewQueue.isNotEmpty) {
      final job = _previewQueue.removeAt(0);
      if (job.isTerminal) continue;
      _activePreviewJob = job;
      await _executePreviewJob(job);
      _activePreviewJob = null;
      return;
    }
  }

  Future<void> _executePreviewJob(_McpJob job) async {
    if (job.cancelRequested || job.isTerminal) {
      _finishJobCancelled(job);
      return;
    }
    job.status = 'running';
    job.updatedAt = _clock();
    try {
      final report = await _previewService.run(
        job.request,
        cancelToken: job.token,
      );
      if (job.cancelRequested || job.status == 'cancelled') {
        _finishJobCancelled(job);
        return;
      }
      if (report.status == PreviewStatus.cancelled) {
        job.status = 'cancelled';
        job.updatedAt = _clock();
        job.complete();
        return;
      }
      job.reportId = report.reportId;
      _reportOwners[report.reportId] = _ReportOwner(
        clientId: job.clientId,
        sessionId: job.sessionId,
        projectId: job.projectId,
      );
      final grant = auth.session(job.sessionId);
      final workspace = grant == null
          ? null
          : _resolveWorkspace(grant.sourceRef, grant.projectId);
      if (workspace != null && workspace.revision != report.revision) {
        _previewService.markReportStale(report.reportId);
        report.stale = true;
      }
      job.status = 'completed';
      job.updatedAt = _clock();
    } on EditorToolError catch (error) {
      if (job.cancelRequested || job.status == 'cancelled') {
        _finishJobCancelled(job);
        return;
      }
      job.status = 'failed';
      job.error = _errorPayload(error);
      job.updatedAt = _clock();
    } on StateError catch (error) {
      if (job.cancelRequested || job.status == 'cancelled') {
        _finishJobCancelled(job);
        return;
      }
      job.status = 'failed';
      job.error = _errorPayload(
        EditorToolError(
          code: ArkErrorCode.internalError,
          message: error.message,
          retryable: true,
        ),
      );
      job.updatedAt = _clock();
    } on Object catch (error) {
      if (job.cancelRequested || job.status == 'cancelled') {
        _finishJobCancelled(job);
        return;
      }
      job.status = 'failed';
      job.error = _errorPayload(
        EditorToolError(
          code: ArkErrorCode.internalError,
          message: '试播任务执行失败：$error',
          retryable: true,
        ),
      );
      job.updatedAt = _clock();
    } finally {
      if (!job.done.isCompleted) job.complete();
    }
  }

  void _finishJobCancelled(_McpJob job) {
    job.status = 'cancelled';
    job.updatedAt = _clock();
    if (!job.done.isCompleted) job.complete();
  }

  void _cancelJob(_McpJob job) {
    if (job.isTerminal) return;
    job.cancelRequested = true;
    job.token.cancel();
    job.status = 'cancelled';
    job.updatedAt = _clock();
    _previewQueue.remove(job);
    if (identical(_activePreviewJob, job)) {
      _previewService.cancelActive();
    }
    if (!job.done.isCompleted) job.complete();
  }

  void _cancelJobsForSession(String sessionId) {
    for (final job in _jobs.values.toList(growable: false)) {
      if (job.sessionId == sessionId) _cancelJob(job);
    }
  }

  void _cancelJobsForClient(String clientId) {
    for (final job in _jobs.values.toList(growable: false)) {
      if (job.clientId == clientId) _cancelJob(job);
    }
  }

  void _cancelJobsForProject(String projectId) {
    for (final job in _jobs.values.toList(growable: false)) {
      if (job.projectId == projectId) _cancelJob(job);
    }
  }

  void _cancelAllJobs() {
    for (final job in _jobs.values.toList(growable: false)) {
      _cancelJob(job);
    }
    _previewQueue.clear();
  }

  Map<String, Object?> _jobResultEnvelope(_McpJob job) {
    final structured = <String, Object?>{
      'jobId': job.jobId,
      'sessionId': job.sessionId,
      'status': job.status,
      'reportId': job.reportId,
      if (job.error != null) 'error': job.error,
    };
    var images = const <Map<String, Object?>>[];
    final reportId = job.reportId;
    final report = reportId == null ? null : _previewService.report(reportId);
    if (report != null) {
      structured.addAll(<String, Object?>{
        'reportId': report.reportId,
        'revision': report.revision,
        'status': report.status.name,
        'verdict': report.verdict.name,
        'stale': report.stale,
        'totalDurationMs': report.totalDurationMs,
        'issues': [for (final issue in report.issues) issue.toJson()],
        'warnings': report.warnings,
        'framesPendingReview': report.framesPendingReview,
        'sentFrameIds': _sortedSentFrameIds(report.reportId),
        'summary': <String, Object?>{
          'verdict': report.verdict.name,
          'status': report.status.name,
          'totalDurationMs': report.totalDurationMs,
          'blockingIssues': report.issues
              .where((issue) => issue.isBlocking)
              .length,
          'frameCount': report.frames.length,
          'stale': report.stale,
        },
      });
      images = _collectReportImages(job, report, structured);
    }
    return _envelope(structured: structured, images: images);
  }

  List<Map<String, Object?>> _collectReportImages(
    _McpJob job,
    PreviewReport report,
    Map<String, Object?> structured,
  ) {
    final grant = auth.session(job.sessionId);
    final canReturn = grant != null && auth.canReturnImages(grant);
    final hasFrames = report.frames.isNotEmpty ||
        report.contactSheetPng != null;
    final sent = _sentFrameIds.putIfAbsent(report.reportId, () => <String>{});
    if (!canReturn) {
      if (hasFrames) {
        structured['imageEgressBlocked'] = true;
        structured['visualReviewRequired'] = true;
        structured['note'] = '当前会话未允许返回图片，未返回画面字节；画面待人工复核。';
      }
      return const [];
    }
    final images = <Map<String, Object?>>[];
    for (final frame in report.frames) {
      final png = frame.pngBytes;
      if (png == null || png.isEmpty) continue;
      images.add(<String, Object?>{
        'mimeType': 'image/png',
        'data': base64Encode(png),
        'frameId': frame.frameId,
        'width': frame.width,
        'height': frame.height,
      });
      sent.add(frame.frameId);
    }
    final contactSheet = report.contactSheetPng;
    if (contactSheet != null && contactSheet.isNotEmpty) {
      images.add(<String, Object?>{
        'mimeType': 'image/png',
        'data': base64Encode(contactSheet),
        'frameIds': report.contactSheetFrameIds,
      });
      sent.addAll(report.contactSheetFrameIds);
    }
    if (images.isEmpty && hasFrames) {
      structured['thumbnailUnavailable'] = true;
      structured['visualReviewRequired'] = true;
    }
    structured['sentFrameIds'] = _sortedSentFrameIds(report.reportId);
    structured['framesPendingReview'] = report.framesPendingReview;
    structured['imageReturned'] = images.isNotEmpty;
    return images;
  }

  List<String> _sortedSentFrameIds(String reportId) =>
      (_sentFrameIds[reportId] ?? const <String>{}).toList()..sort();

  Future<Map<String, Object?>> _storyJob(
    String clientId,
    Map<String, Object?> params,
  ) async {
    final jobId = _requiredString(params, 'jobId');
    final job = _jobs[jobId];
    final connection = auth.client(clientId);
    if (job == null ||
        job.clientId != clientId ||
        connection == null ||
        !connection.isActive) {
      throw const EditorToolError(
        code: ArkErrorCode.jobNotFound,
        message: '任务不存在或不属于当前连接',
      );
    }
    final action = _stringParam(params, 'action') ?? 'status';
    if (action != 'status' && action != 'cancel') {
      throw const EditorToolError(
        code: ArkErrorCode.invalidArgument,
        message: 'action 只能是 status 或 cancel',
      );
    }
    if (action == 'cancel') {
      _cancelJob(job);
      return _jobResultEnvelope(job);
    }
    final waitMs = (_intParam(params, 'waitMs') ?? 0).clamp(0, 30000);
    if (!job.isTerminal && waitMs > 0) {
      await job.done.future.timeout(
        Duration(milliseconds: waitMs),
        onTimeout: () {},
      );
    }
    return _jobResultEnvelope(job);
  }

  Future<Map<String, Object?>> _evidenceRead(
    String clientId,
    Map<String, Object?> params,
  ) async {
    final reportId = _requiredString(params, 'reportId');
    final owner = _reportOwners[reportId];
    final connection = auth.client(clientId);
    if (owner == null || owner.clientId != clientId) {
      throw const EditorToolError(
        code: ArkErrorCode.notAuthorized,
        message: '报告不存在或不属于当前连接',
      );
    }
    if (connection == null || !connection.isActive) {
      throw const EditorToolError(
        code: ArkErrorCode.notAuthorized,
        message: '客户端连接已失效或已撤销',
      );
    }
    final grant = auth.session(owner.sessionId);
    if (grant == null || grant.revoked) {
      throw const EditorToolError(
        code: ArkErrorCode.notAuthorized,
        message: '生成该报告的会话已被撤销',
      );
    }
    final report = _previewService.report(reportId);
    if (report == null) {
      throw const EditorToolError(
        code: ArkErrorCode.notAuthorized,
        message: '报告不存在或已过期清理',
      );
    }
    double? fromMs;
    double? toMs;
    final rawRange = params['timeRange'];
    if (rawRange is Map) {
      fromMs = _asNum(rawRange['fromMs'])?.toDouble();
      toMs = _asNum(rawRange['toMs'])?.toDouble();
      if ((fromMs != null && fromMs < 0) || (toMs != null && toMs < 0)) {
        throw const EditorToolError(
          code: ArkErrorCode.invalidArgument,
          message: 'timeRange 不能为负数',
        );
      }
    }
    String? frameId;
    final frameNo = _intParam(params, 'frameNo');
    if (frameNo != null) {
      if (frameNo < 0 || frameNo >= report.frames.length) {
        throw const EditorToolError(
          code: ArkErrorCode.invalidArgument,
          message: 'frameNo 超出报告帧范围',
        );
      }
      frameId = report.frames[frameNo].frameId;
    }
    final explicitFrameId = _stringParam(params, 'frameId');
    if (explicitFrameId != null) frameId = explicitFrameId;
    final commandRef = _stringParam(params, 'commandRef');
    final commandIndex = _intParam(params, 'commandIndex');
    final PreviewEvidenceSlice slice;
    try {
      slice = _previewService.evidenceRead(
        reportId,
        fromMs: fromMs,
        toMs: toMs,
        frameId: frameId,
        commandIndex: commandRef == null ? commandIndex : null,
        commandRef: commandRef,
        includePng: false,
      );
    } on StateError catch (error) {
      throw EditorToolError(
        code: ArkErrorCode.notAuthorized,
        message: error.message,
      );
    }
    final includeImage = _boolParam(params, 'includeImage') ?? false;
    var images = const <Map<String, Object?>>[];
    final structured = <String, Object?>{
      ...slice.toJson(includePng: false),
      'stale': slice.stale || report.stale,
    };
    if (slice.stale || report.stale) {
      structured['staleNote'] = '报告已过期，只能对照，不能作为验收依据。';
    }
    final sent = _sentFrameIds.putIfAbsent(report.reportId, () => <String>{});
    if (includeImage) {
      final canReturn = auth.canReturnImages(grant);
      if (!canReturn) {
        structured['imageEgressBlocked'] = true;
        structured['visualReviewRequired'] = true;
        structured['note'] = '当前会话未允许返回图片，未返回画面字节；画面待人工复核。';
      } else {
        final collected = <Map<String, Object?>>[];
        for (final frame in slice.frames) {
          final png = frame.pngBytes;
          if (png == null || png.isEmpty) continue;
          collected.add(<String, Object?>{
            'mimeType': 'image/png',
            'data': base64Encode(png),
            'frameId': frame.frameId,
            'width': frame.width,
            'height': frame.height,
          });
          sent.add(frame.frameId);
        }
        images = collected;
        if (images.isEmpty && slice.frames.isNotEmpty) {
          structured['thumbnailUnavailable'] = true;
          structured['visualReviewRequired'] = true;
        }
        structured['imageReturned'] = images.isNotEmpty;
        structured['sentFrameIds'] = _sortedSentFrameIds(report.reportId);
        structured['framesPendingReview'] = report.framesPendingReview;
      }
    }
    return _envelope(structured: structured, images: images);
  }

  Future<Map<String, Object?>> _storyUndo(
    String clientId,
    Map<String, Object?> params,
  ) async {
    final sessionId = _requiredString(params, 'sessionId');
    final grant = auth.requireSession(
      sessionId,
      clientId: clientId,
      write: true,
    );
    final workspace = _requireWorkspace(grant);
    final baseRevision = _requiredInt(params, 'baseRevision');
    final requestId = _requiredString(params, 'requestId');
    final targetRequestId = _stringParam(params, 'targetRequestId');
    final cached = _undoResults[sessionId]?[requestId];
    if (cached != null) {
      return _envelope(
        structured: <String, Object?>{...cached, 'replayed': true},
      );
    }
    final workspaceSession = workspace.sessionFor(grant.workspaceSessionId);
    if (workspaceSession == null || workspaceSession.revoked) {
      throw const EditorToolError(
        code: ArkErrorCode.notAuthorized,
        message: '工作区会话已失效',
      );
    }
    if (targetRequestId != null) {
      final ownLatest = workspace.batches
          .where(
            (batch) =>
                !batch.consumed &&
                batch.sessionId == grant.workspaceSessionId,
          )
          .lastOrNull;
      if (ownLatest == null || ownLatest.requestId != targetRequestId) {
        throw const EditorToolError(
          code: ArkErrorCode.notAuthorized,
          message: '只能撤销本会话自己提交的最近批次，不能撤销手动编辑或其他会话的批次',
        );
      }
    }
    final outcome = await workspace.undoLastBatch(
      sessionId: grant.workspaceSessionId,
      expectedBaseRevision: baseRevision,
      restrictToSession: true,
    );
    final structured = <String, Object?>{
      ...outcome.toJson(),
      'sessionId': sessionId,
      'requestId': requestId,
    };
    _undoResults.putIfAbsent(sessionId, () => {})[requestId] = structured;
    _markSessionReportsStale(sessionId);
    return _envelope(structured: structured);
  }

  Future<Map<String, Object?>> _storyFocus(
    String clientId,
    Map<String, Object?> params,
  ) async {
    final grant = auth.requireSession(
      _requiredString(params, 'sessionId'),
      clientId: clientId,
    );
    final handler = focusHandler;
    if (handler == null) {
      return _envelope(
        structured: const <String, Object?>{
          'focused': false,
          'reason': 'focus_not_supported',
        },
      );
    }
    if (!_isAppForeground()) {
      return _envelope(
        structured: const <String, Object?>{
          'focused': false,
          'reason': 'app_background',
        },
      );
    }
    if (!_isFocusFollowEnabled()) {
      return _envelope(
        structured: const <String, Object?>{
          'focused': false,
          'reason': 'follow_disabled',
        },
      );
    }
    final workspace = _resolveWorkspace(grant.sourceRef, grant.projectId);
    if (workspace == null) {
      return _envelope(
        structured: const <String, Object?>{
          'focused': false,
          'reason': 'project_not_open',
        },
      );
    }
    try {
      final result = await handler(
        sessionId: grant.workspaceSessionId,
        projectId: grant.projectId,
        sceneRef: _stringParam(params, 'sceneRef'),
        beatRef: _stringParam(params, 'beatRef'),
        commandRef: _stringParam(params, 'commandRef'),
      );
      return _envelope(
        structured: <String, Object?>{
          ...result,
          'focused': result['focused'] == true,
        },
      );
    } on Object {
      // 温和定位永不影响主流程，失败只降级返回原因。
      return _envelope(
        structured: const <String, Object?>{
          'focused': false,
          'reason': 'focus_failed',
        },
      );
    }
  }

  // -------------------------------------------------------------------------
  // 辅助方法
  // -------------------------------------------------------------------------

  EditorWorkspaceService? _resolveWorkspace(String sourceRef, String projectId) {
    final resolved = _workspaceResolver?.call(sourceRef, projectId) ?? _workspace;
    if (resolved == null) return null;
    if (resolved.projectId != projectId) return null;
    return resolved;
  }

  EditorWorkspaceService _requireWorkspace(McpSessionGrant grant) {
    final workspace = _resolveWorkspace(grant.sourceRef, grant.projectId);
    if (workspace == null) {
      throw const EditorToolError(
        code: ArkErrorCode.sessionNotFound,
        message: '对应作品工作区未在桌面应用中打开',
      );
    }
    return workspace;
  }

  void _markSessionReportsStale(String sessionId) {
    for (final entry in _reportOwners.entries.toList(growable: false)) {
      if (entry.value.sessionId != sessionId) continue;
      _previewService.markReportStale(entry.key);
      final report = _previewService.report(entry.key);
      if (report != null) report.stale = true;
    }
  }

  Future<_ResolvedAsset> _resolveAssetBytes({
    required McpSessionGrant grant,
    required EditorWorkspaceService workspace,
    String? assetRef,
    String? attachmentRef,
    String? importEntryRef,
    String? generatedRef,
  }) async {
    if (importEntryRef != null) {
      final realPath = auth.resolveAuthorizedImportPath(
        sessionId: grant.sessionId,
        importEntryRef: importEntryRef,
      );
      final bytes = await File(realPath).readAsBytes();
      final name = realPath.replaceAll(r'\', '/').split('/').last;
      return _ResolvedAsset(
        ref: importEntryRef,
        name: name,
        bytes: bytes,
        mime: '',
        width: 0,
        height: 0,
        source: 'importDir',
      );
    }
    if (attachmentRef != null) {
      if (!grant.allowedAttachmentRefs.contains(attachmentRef)) {
        throw const EditorToolError(
          code: ArkErrorCode.notAuthorized,
          message: '当前会话没有该附件的读取授权',
        );
      }
      final attachment = workspace.attachments
          .where((item) => item.ref == attachmentRef)
          .firstOrNull;
      if (attachment == null) {
        throw EditorToolError(
          code: ArkErrorCode.assetMissing,
          message: '附件不存在',
          location: attachmentRef,
        );
      }
      return _ResolvedAsset(
        ref: attachment.ref,
        name: attachment.name,
        bytes: attachment.bytes,
        mime: attachment.mediaType,
        width: 0,
        height: 0,
        source: 'attachment',
      );
    }
    if (generatedRef != null) {
      final generated = _generatedAssets[generatedRef];
      if (generated == null) {
        throw const EditorToolError(
          code: ArkErrorCode.assetMissing,
          message: 'generatedRef 不存在或已失效',
        );
      }
      return _ResolvedAsset(
        ref: generated.ref,
        name: generated.name,
        bytes: generated.bytes,
        mime: '',
        width: 0,
        height: 0,
        source: 'generated',
      );
    }
    if (assetRef != null) {
      final projectAsset = workspace.project.assets[assetRef];
      final stagedAsset = workspace.stagedAssets[assetRef];
      final asset = projectAsset ?? stagedAsset;
      if (asset != null) {
        return _ResolvedAsset(
          ref: asset.key,
          name: asset.name,
          bytes: asset.bytes,
          mime: asset.mime,
          width: asset.width,
          height: asset.height,
          source: projectAsset != null ? 'project' : 'staged',
        );
      }
      final attachment = workspace.attachments
          .where((item) => item.ref == assetRef)
          .firstOrNull;
      if (attachment != null && grant.allowedAttachmentRefs.contains(assetRef)) {
        return _ResolvedAsset(
          ref: attachment.ref,
          name: attachment.name,
          bytes: attachment.bytes,
          mime: attachment.mediaType,
          width: 0,
          height: 0,
          source: 'attachment',
        );
      }
      throw const EditorToolError(
        code: ArkErrorCode.assetMissing,
        message: '素材不存在或未被当前会话授权读取',
      );
    }
    throw const EditorToolError(
      code: ArkErrorCode.invalidArgument,
      message: '缺少素材引用',
    );
  }

  static String? _stringParam(Map<String, Object?> params, String key) {
    final value = params[key];
    if (value is String && value.isNotEmpty) return value;
    return null;
  }

  static String _requiredString(Map<String, Object?> params, String key) {
    final value = _stringParam(params, key);
    if (value == null) {
      throw EditorToolError(
        code: ArkErrorCode.invalidArgument,
        message: '缺少必填参数 $key',
      );
    }
    return value;
  }

  static int? _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  static num? _asNum(Object? value) {
    if (value is num) return value;
    if (value is String) return num.tryParse(value);
    return null;
  }

  static int? _intParam(Map<String, Object?> params, String key) =>
      _asInt(params[key]);

  static int _requiredInt(Map<String, Object?> params, String key) {
    final value = _intParam(params, key);
    if (value == null) {
      throw EditorToolError(
        code: ArkErrorCode.invalidArgument,
        message: '缺少或无效的整数参数 $key',
      );
    }
    return value;
  }

  static bool? _boolParam(Map<String, Object?> params, String key) {
    final value = params[key];
    if (value is bool) return value;
    return null;
  }

  Map<String, String> _readEnvironment() => Platform.environment;

  String _siblingEndpointPath(String socketPath) {
    final parent = File(socketPath).parent.path;
    final separator = parent.contains('\\') && !parent.contains('/')
        ? '\\'
        : Platform.pathSeparator;
    return '$parent$separator$kIpcEndpointFileName';
  }

  String _randomToken(int byteLength) {
    final bytes = List<int>.generate(
      byteLength,
      (_) => _random.nextInt(256),
      growable: false,
    );
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  static Future<Uint8List?> _defaultThumbnailer(
    Uint8List bytes,
    int maxSize,
  ) async {
    try {
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: maxSize,
        allowUpscaling: false,
      );
      final frame = await codec.getNextFrame();
      final data = await frame.image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      frame.image.dispose();
      codec.dispose();
      return data?.buffer.asUint8List();
    } on Object {
      return null;
    }
  }
}

class _ResolvedAsset {
  const _ResolvedAsset({
    required this.ref,
    required this.name,
    required this.bytes,
    required this.mime,
    required this.width,
    required this.height,
    required this.source,
  });

  final String ref;
  final String name;
  final Uint8List bytes;
  final String mime;
  final int width;
  final int height;
  final String source;
}

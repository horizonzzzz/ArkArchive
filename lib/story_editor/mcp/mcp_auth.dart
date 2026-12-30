import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'mcp_host_adapter.dart';

/// 本地素材导入默认最大文件大小：32 MiB。
const int kMcpDefaultMaxAssetBytes = 32 * 1024 * 1024;

/// 为作品授予 MCP 会话的访问权限；默认允许直接写入。
class McpProjectGrant {
  McpProjectGrant({
    required this.projectId,
    this.projectTitle = '',
    this.canWrite = true,
    DateTime? grantedAt,
    this.writeRevoked = false,
  }) : grantedAt = grantedAt ?? DateTime.now();

  final String projectId;
  String projectTitle;

  /// 用户是否授予写入权限；默认开启。
  bool canWrite;

  final DateTime grantedAt;

  /// 用户“停止并接管”后置为 true，阻止旧会话继续写入。
  bool writeRevoked;

  bool get writable => canWrite && !writeRevoked;

  Map<String, Object?> toJson() => {
    'projectId': projectId,
    'projectTitle': projectTitle,
    'canWrite': canWrite,
    'grantedAt': grantedAt.toIso8601String(),
    'writeRevoked': writeRevoked,
  };
}

/// 已通过 `initialize` 建立连接的 MCP 客户端会话。
class McpClientSession {
  McpClientSession({
    required this.mcpSessionId,
    required this.clientName,
    this.clientVersion = '',
    DateTime? connectedAt,
    DateTime? lastActivityAt,
    this.boundProjectId,
    this.workspaceSessionId,
    this.leaseToken,
    this.writeCount = 0,
    bool allowImageReturn = false,
    bool allowImageReturnOverridden = false,
    this.revoked = false,
    this.writeRevoked = false,
  }) : connectedAt = connectedAt ?? DateTime.now(),
       lastActivityAt = lastActivityAt ?? connectedAt ?? DateTime.now() {
    _allowImageReturn = allowImageReturn;
    _allowImageReturnOverridden = allowImageReturnOverridden;
  }

  final String mcpSessionId;
  final String clientName;
  final String clientVersion;
  final DateTime connectedAt;
  DateTime lastActivityAt;
  String? boundProjectId;
  String? workspaceSessionId;
  String? leaseToken;
  int writeCount;

  bool _allowImageReturn = false;
  bool _allowImageReturnOverridden = false;

  /// 当前会话是否允许在工具结果中返回图片；可单独覆盖全局配置。
  bool get allowImageReturn => _allowImageReturn;
  set allowImageReturn(bool value) {
    _allowImageReturn = value;
    _allowImageReturnOverridden = true;
  }

  bool get allowImageReturnOverridden => _allowImageReturnOverridden;

  void _applyGlobalAllowImageReturn(bool value) {
    if (!_allowImageReturnOverridden) {
      _allowImageReturn = value;
    }
  }

  void _followGlobalAllowImageReturn(bool value) {
    _allowImageReturnOverridden = false;
    _allowImageReturn = value;
  }

  bool revoked;
  bool writeRevoked;

  bool get canWrite => !revoked && !writeRevoked;

  Map<String, Object?> toJson() => {
    'mcpSessionId': mcpSessionId,
    'clientName': clientName,
    'clientVersion': clientVersion,
    'connectedAt': connectedAt.toIso8601String(),
    'lastActivityAt': lastActivityAt.toIso8601String(),
    'boundProjectId': boundProjectId,
    'workspaceSessionId': workspaceSessionId,
    'leaseToken': leaseToken,
    'writeCount': writeCount,
    'allowImageReturn': allowImageReturn,
    'allowImageReturnOverridden': allowImageReturnOverridden,
    'revoked': revoked,
    'writeRevoked': writeRevoked,
  };

  /// 面向外部 MCP 响应的公开视图，不含内部工作区租约凭证。
  Map<String, Object?> toPublicJson() => {
    'mcpSessionId': mcpSessionId,
    'clientName': clientName,
    'clientVersion': clientVersion,
    'connectedAt': connectedAt.toIso8601String(),
    'lastActivityAt': lastActivityAt.toIso8601String(),
    'boundProjectId': boundProjectId,
    'writeCount': writeCount,
    'allowImageReturn': allowImageReturn,
    'revoked': revoked,
    'writeRevoked': writeRevoked,
  };
}

/// MCP 的令牌、作品授权、会话与本地导入目录管理。
class McpAuthManager extends ChangeNotifier {
  McpAuthManager({
    String? token,
    bool autoGenerateToken = true,
    this.maxAssetBytes = kMcpDefaultMaxAssetBytes,
    Iterable<String> allowedImportDirs = const [],
    Random? random,
    DateTime Function()? clock,
  }) : _random = random ?? Random.secure(),
       _clock = clock ?? DateTime.now {
    if (token != null) {
      setToken(token);
    } else if (autoGenerateToken) {
      _token = _generateToken();
    }
    for (final dir in allowedImportDirs) {
      _insertAllowedImportDir(dir);
    }
  }

  final Random _random;
  final DateTime Function() _clock;

  /// 单个导入素材文件允许的最大字节数。
  final int maxAssetBytes;

  String? _token;
  int _tokenGeneration = 0;
  bool _defaultAllowImageReturn = true;
  final Map<String, McpProjectGrant> _grants = {};
  final Map<String, McpClientSession> _sessions = {};
  final List<String> _allowedImportDirs = [];

  String? get token => _token;

  /// 令牌代次；每次令牌变更、轮换或清空递增，供服务端吊销旧会话与 SSE。
  int get tokenGeneration => _tokenGeneration;

  /// 兼容旧 MCP 命名：桌面端展示给用户的配对令牌。
  String? get pairingToken => _token;

  bool get hasToken => _token != null && _token!.isNotEmpty;

  /// 全局的图片返回开关；未被单个会话覆盖时生效。
  bool get defaultAllowImageReturn => _defaultAllowImageReturn;
  set defaultAllowImageReturn(bool value) {
    if (_defaultAllowImageReturn == value) return;
    _defaultAllowImageReturn = value;
    for (final session in _sessions.values) {
      session._applyGlobalAllowImageReturn(value);
    }
    notifyListeners();
  }

  bool get allowImageReturn => _defaultAllowImageReturn;
  set allowImageReturn(bool value) => defaultAllowImageReturn = value;

  List<McpProjectGrant> get grants => List.unmodifiable(_grants.values);

  List<McpClientSession> get sessions => List.unmodifiable(_sessions.values);

  List<McpClientSession> get activeSessions =>
      _sessions.values.where((session) => !session.revoked).toList(growable: false);

  List<String> get allowedImportDirs => List.unmodifiable(_allowedImportDirs);

  set allowedImportDirs(Iterable<String> paths) {
    _allowedImportDirs.clear();
    for (final path in paths) {
      _insertAllowedImportDir(path);
    }
    notifyListeners();
  }

  /// 设置固定令牌；空字符串视为拒绝设置并抛出参数错误。
  void setToken(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(value, 'token', 'MCP 令牌不能为空');
    }
    if (_token == trimmed) return;
    _token = trimmed;
    _tokenGeneration++;
    notifyListeners();
  }

  /// 生成并保存新的高熵随机令牌。
  String rotateToken() {
    _token = _generateToken();
    _tokenGeneration++;
    notifyListeners();
    return _token!;
  }

  String rotatePairingToken() => rotateToken();

  void clearToken() {
    if (_token == null) return;
    _token = null;
    _tokenGeneration++;
    notifyListeners();
  }

  void invalidatePairingToken() => clearToken();

  /// 使用常量时间比较校验明文令牌，避免长度或内容差异泄露时序信息。
  bool verifyToken(String? candidate) {
    final expected = _token;
    if (expected == null || expected.isEmpty || candidate == null) {
      return false;
    }
    return _constantTimeEquals(expected, candidate);
  }

  bool verifyPairingToken(String? candidate) => verifyToken(candidate);

  /// 授权作品；默认授予写入权限。
  void authorizeProject(
    String projectId, {
    String? title,
    bool canWrite = true,
  }) {
    final id = projectId.trim();
    if (id.isEmpty) {
      throw ArgumentError.value(projectId, 'projectId', '作品 ID 不能为空');
    }
    final existing = _grants[id];
    if (existing != null) {
      if (title != null && title.trim().isNotEmpty) {
        existing.projectTitle = title.trim();
      }
      existing.canWrite = canWrite;
      if (canWrite) {
        existing.writeRevoked = false;
      }
    } else {
      _grants[id] = McpProjectGrant(
        projectId: id,
        projectTitle: title?.trim() ?? '',
        canWrite: canWrite,
        grantedAt: _clock(),
        writeRevoked: false,
      );
    }
    notifyListeners();
  }

  /// 从持久化配置同步作品授权元数据，绝不清除用户已触发的 `writeRevoked`。
  void syncProjectGrant(
    String projectId, {
    String? title,
    required bool canWrite,
  }) {
    final id = projectId.trim();
    if (id.isEmpty) return;
    final existing = _grants[id];
    if (existing != null) {
      var changed = false;
      final trimmedTitle = title?.trim() ?? '';
      if (trimmedTitle.isNotEmpty && existing.projectTitle != trimmedTitle) {
        existing.projectTitle = trimmedTitle;
        changed = true;
      }
      if (existing.canWrite != canWrite) {
        existing.canWrite = canWrite;
        changed = true;
      }
      if (changed) notifyListeners();
      return;
    }
    _grants[id] = McpProjectGrant(
      projectId: id,
      projectTitle: title?.trim() ?? '',
      canWrite: canWrite,
      grantedAt: _clock(),
      writeRevoked: false,
    );
    notifyListeners();
  }

  void setProjectWritable(String projectId, bool canWrite) {
    final grant = _grants[projectId.trim()];
    if (grant == null) return;
    grant.canWrite = canWrite;
    if (canWrite) {
      grant.writeRevoked = false;
    }
    notifyListeners();
  }

  void revokeProject(String projectId) {
    final removed = _grants.remove(projectId.trim());
    if (removed == null) return;
    for (final session in _sessions.values) {
      if (session.boundProjectId == removed.projectId) {
        session.boundProjectId = null;
        session.workspaceSessionId = null;
        session.leaseToken = null;
      }
    }
    notifyListeners();
  }

  McpProjectGrant? grantFor(String projectId) => _grants[projectId.trim()];

  bool isAuthorized(String projectId) => _grants.containsKey(projectId.trim());

  bool canWriteProject(String projectId) {
    final grant = _grants[projectId.trim()];
    return grant != null && grant.writable;
  }

  /// 综合考虑作品授权与会话级写许可；会话被接管后立即失去写权限。
  bool canSessionWrite(McpClientSession session, String projectId) {
    final current = _sessions[session.mcpSessionId] ?? session;
    return current.canWrite && canWriteProject(projectId);
  }

  /// 注册新会话，可指定会话 ID；未指定时生成随机高熵 ID。
  McpClientSession registerSession({
    String? mcpSessionId,
    String clientName = 'unknown',
    String clientVersion = '',
    bool? allowImageReturn,
  }) {
    var id = mcpSessionId?.trim() ?? '';
    if (id.isEmpty) {
      do {
        id = 'mcp_${_generateRandomToken(24)}';
      } while (_sessions.containsKey(id));
    } else if (_sessions.containsKey(id)) {
      throw ArgumentError.value(mcpSessionId, 'mcpSessionId', '会话 ID 已存在');
    }
    final now = _clock();
    final name = clientName.trim().isEmpty ? 'unknown' : clientName.trim();
    final session = McpClientSession(
      mcpSessionId: id,
      clientName: name,
      clientVersion: clientVersion.trim(),
      connectedAt: now,
      lastActivityAt: now,
      allowImageReturn: allowImageReturn ?? _defaultAllowImageReturn,
      allowImageReturnOverridden: allowImageReturn != null,
    );
    _sessions[id] = session;
    notifyListeners();
    return session;
  }

  McpClientSession? session(String mcpSessionId) => _sessions[mcpSessionId];

  void touchSession(String mcpSessionId) {
    final session = _sessions[mcpSessionId];
    if (session == null) return;
    session.lastActivityAt = _clock();
    notifyListeners();
  }

  /// 绑定当前会话正在操作的作品；切换作品时清理旧租约信息。
  bool bindSessionProject(
    String mcpSessionId,
    String projectId, {
    String? workspaceSessionId,
    String? leaseToken,
  }) {
    final session = _sessions[mcpSessionId];
    if (session == null || session.revoked) return false;
    final normalizedProjectId = projectId.trim();
    if (normalizedProjectId.isEmpty) return false;
    if (session.boundProjectId != normalizedProjectId) {
      session.boundProjectId = normalizedProjectId;
      session.workspaceSessionId = workspaceSessionId;
      session.leaseToken = leaseToken;
    } else {
      if (workspaceSessionId != null) {
        session.workspaceSessionId = workspaceSessionId;
      }
      if (leaseToken != null) {
        session.leaseToken = leaseToken;
      }
    }
    session.lastActivityAt = _clock();
    notifyListeners();
    return true;
  }

  void clearSessionBinding(String mcpSessionId) {
    final session = _sessions[mcpSessionId];
    if (session == null) return;
    session.boundProjectId = null;
    session.workspaceSessionId = null;
    session.leaseToken = null;
    session.lastActivityAt = _clock();
    notifyListeners();
  }

  /// 覆盖单会话的返图开关；传 null 恢复跟随全局配置。
  bool setSessionAllowImageReturn(
    String mcpSessionId,
    bool? allowImageReturn,
  ) {
    final session = _sessions[mcpSessionId];
    if (session == null) return false;
    if (allowImageReturn == null) {
      session._followGlobalAllowImageReturn(_defaultAllowImageReturn);
    } else {
      session.allowImageReturn = allowImageReturn;
    }
    session.lastActivityAt = _clock();
    notifyListeners();
    return true;
  }

  /// 记录一次成功写入；已吊销会话不计数。
  bool recordSessionWrite(String mcpSessionId) {
    final session = _sessions[mcpSessionId];
    if (session == null || session.revoked) return false;
    session.writeCount += 1;
    session.lastActivityAt = _clock();
    notifyListeners();
    return true;
  }

  /// 用户停止并接管作品：立即撤销该作品的所有写许可，但保留只读访问。
  bool stopAndTakeOverProject(String projectId) {
    final grant = _grants[projectId.trim()];
    if (grant == null) return false;
    if (grant.writeRevoked) return true;
    grant.writeRevoked = true;
    notifyListeners();
    return true;
  }

  /// 用户停止并接管单个客户端会话：保留会话读取，仅作废写许可。
  bool stopAndTakeOverSession(String mcpSessionId) {
    final session = _sessions[mcpSessionId];
    if (session == null || session.revoked) return false;
    if (session.writeRevoked) return true;
    session.writeRevoked = true;
    session.lastActivityAt = _clock();
    notifyListeners();
    return true;
  }

  /// 彻底吊销会话，后续请求与服务端推送都不再接受该会话。
  bool revokeSession(String mcpSessionId) {
    final session = _sessions[mcpSessionId];
    if (session == null) return false;
    if (session.revoked) return true;
    session.revoked = true;
    session.lastActivityAt = _clock();
    notifyListeners();
    return true;
  }

  void addAllowedImportDir(String path) {
    if (_insertAllowedImportDir(path)) {
      notifyListeners();
    }
  }

  void removeAllowedImportDir(String path) {
    final normalized = path.trim();
    final removed = _allowedImportDirs.remove(normalized);
    if (!removed) {
      final resolved = _normalizedDirPath(normalized);
      if (resolved != null) {
        _allowedImportDirs.removeWhere(
          (dir) => _normalizedDirPath(dir) == resolved,
        );
      }
    }
    notifyListeners();
  }

  void clearAllowedImportDirs() {
    if (_allowedImportDirs.isEmpty) return;
    _allowedImportDirs.clear();
    notifyListeners();
  }

  void setDefaultAllowImageReturn(bool value) {
    defaultAllowImageReturn = value;
  }

  /// 校验并返回授权目录白名单内的真实文件路径。
  ///
  /// 依次拒绝非法路径、符号链接逃逸、目录目标和超限文件；错误通过
  /// [McpToolError] 返回 `INVALID_ARGUMENT` 或 `NOT_AUTHORIZED`。
  File validateImportFilePath(String rawPath) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) {
      throw const McpToolError(
        code: 'INVALID_ARGUMENT',
        message: '导入文件路径不能为空',
      );
    }
    if (trimmed.contains('\x00')) {
      throw const McpToolError(
        code: 'INVALID_ARGUMENT',
        message: '导入文件路径包含非法字符',
      );
    }
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('file:') || trimmed.contains('://')) {
      throw const McpToolError(
        code: 'INVALID_ARGUMENT',
        message: '导入路径必须是本地绝对文件路径，不能使用 URL',
      );
    }
    if (_containsParentSegment(trimmed)) {
      throw const McpToolError(
        code: 'INVALID_ARGUMENT',
        message: '导入路径不能包含 ".." 路径段',
      );
    }
    if (!_isAbsoluteLocalPath(trimmed)) {
      throw const McpToolError(
        code: 'INVALID_ARGUMENT',
        message: '导入路径必须是绝对路径',
        hint: '请传入授权素材目录下的完整本地文件路径',
      );
    }
    if (_allowedImportDirs.isEmpty) {
      throw const McpToolError(
        code: 'NOT_AUTHORIZED',
        message: '当前未配置允许导入的本地素材目录',
        hint: '请先在设置中配置 MCP 本地素材导入目录白名单',
      );
    }

    final rawType = _entityType(trimmed);
    if (rawType == FileSystemEntityType.notFound) {
      throw McpToolError(
        code: 'INVALID_ARGUMENT',
        message: '导入文件不存在：$trimmed',
      );
    }

    final String realFile;
    try {
      realFile = File(trimmed).resolveSymbolicLinksSync();
    } on FileSystemException catch (error) {
      throw McpToolError(
        code: 'INVALID_ARGUMENT',
        message: '无法解析导入文件的真实路径：${error.message}',
      );
    }

    var withinAllowedDir = false;
    for (final configuredDir in _allowedImportDirs) {
      final normalizedConfiguredDir = _normalizedDirPath(configuredDir);
      if (normalizedConfiguredDir == null) continue;
      if (_isFilePathWithinDir(normalizedConfiguredDir, realFile)) {
        withinAllowedDir = true;
        break;
      }
    }
    if (!withinAllowedDir) {
      throw const McpToolError(
        code: 'NOT_AUTHORIZED',
        message: '目标文件不在允许导入的本地素材目录内',
        hint: '请先在设置中添加该文件所在目录到 MCP 导入白名单',
      );
    }

    final resolvedType = _entityType(realFile);
    if (resolvedType != FileSystemEntityType.file) {
      throw const McpToolError(
        code: 'INVALID_ARGUMENT',
        message: '导入路径必须指向普通文件，不能是目录或其他特殊文件',
      );
    }

    final int size;
    try {
      size = File(realFile).lengthSync();
    } on FileSystemException catch (error) {
      throw McpToolError(
        code: 'INVALID_ARGUMENT',
        message: '无法读取导入文件大小：${error.message}',
      );
    }
    if (size > maxAssetBytes) {
      throw McpToolError(
        code: 'INVALID_ARGUMENT',
        message:
            '导入文件过大：$size 字节，超过上限 $maxAssetBytes 字节（${maxAssetBytes ~/ (1024 * 1024)} MiB）',
      );
    }
    return File(realFile);
  }

  bool _insertAllowedImportDir(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return false;
    if (!_allowedImportDirs.contains(trimmed)) {
      _allowedImportDirs.add(trimmed);
      return true;
    }
    return false;
  }

  String? _normalizedDirPath(String configuredDir) {
    final trimmed = configuredDir.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.contains('\x00')) return null;
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('file:') || trimmed.contains('://')) return null;
    if (_containsParentSegment(trimmed)) return null;
    if (!_isAbsoluteLocalPath(trimmed)) return null;
    if (_entityType(trimmed) != FileSystemEntityType.directory) return null;
    try {
      return Directory(trimmed).resolveSymbolicLinksSync();
    } on FileSystemException {
      return null;
    }
  }

  String _generateToken() => _generateRandomToken(32);

  String _generateRandomToken(int byteCount) {
    final bytes = List<int>.generate(byteCount, (_) => _random.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  static bool _containsParentSegment(String path) {
    return path.split(RegExp(r'[\\/]')).any((segment) => segment == '..');
  }

  static bool _isAbsoluteLocalPath(String path) {
    if (!File(path).isAbsolute) return false;
    if (Platform.isWindows) {
      if (path.length >= 2 &&
          path[1] == ':' &&
          (path.length == 2 || (path[2] != '\\' && path[2] != '/'))) {
        return false;
      }
    }
    return true;
  }

  static FileSystemEntityType _entityType(String path) {
    try {
      return FileSystemEntity.typeSync(path, followLinks: true);
    } on FileSystemException {
      return FileSystemEntityType.notFound;
    }
  }

  static bool _isFilePathWithinDir(String resolvedDir, String resolvedFile) {
    var dir = resolvedDir.replaceAll('\\', '/');
    final file = resolvedFile.replaceAll('\\', '/');
    while (dir.length > 1 && dir.endsWith('/')) {
      dir = dir.substring(0, dir.length - 1);
    }
    final prefix = dir.endsWith('/') ? dir : '$dir/';
    final normalizedDir = Platform.isWindows ? dir.toLowerCase() : dir;
    final normalizedPrefix = Platform.isWindows
        ? prefix.toLowerCase()
        : prefix;
    final normalizedFile = Platform.isWindows ? file.toLowerCase() : file;
    // 目录本身也命中边界，随后由普通文件校验返回更准确的参数错误。
    if (normalizedFile == normalizedDir) return true;
    return normalizedFile.length > normalizedPrefix.length &&
        normalizedFile.startsWith(normalizedPrefix);
  }

  static bool _constantTimeEquals(String expected, String candidate) {
    final left = sha256.convert(utf8.encode(expected)).bytes;
    final right = sha256.convert(utf8.encode(candidate)).bytes;
    var diff = 0;
    for (var i = 0; i < left.length; i++) {
      diff |= left[i] ^ right[i];
    }
    return diff == 0;
  }
}

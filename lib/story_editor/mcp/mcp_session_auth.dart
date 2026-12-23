import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:arknights_story_player/story_editor/shared/editor_patch.dart';
import 'package:arknights_story_player/story_editor/shared/editor_refs.dart';

/// MCP 客户端连接状态。连接握手成功但尚未获得任何作品授权时处于 [connected]。
enum McpClientState {
  connected,
  authorizedReadOnly,
  authorizedReadWrite,
  revoked,
  disconnected,
}

/// 一个本机 MCP 客户端连接。`clientId` 同时作为本次连接会话的标识。
class McpClientConnection {
  McpClientConnection({
    required this.clientId,
    required this.clientName,
    required this.connectedAt,
    required this.lastActivityAt,
    this.state = McpClientState.connected,
  });

  final String clientId;
  final String clientName;
  final DateTime connectedAt;
  DateTime lastActivityAt;
  McpClientState state;

  bool get isActive =>
      state != McpClientState.revoked && state != McpClientState.disconnected;

  bool get isAuthorized =>
      state == McpClientState.authorizedReadOnly ||
      state == McpClientState.authorizedReadWrite;

  bool get canWrite => state == McpClientState.authorizedReadWrite;

  Map<String, Object?> toJson() => {
    'clientId': clientId,
    'clientName': clientName,
    'state': state.name,
    'authorized': isAuthorized,
    'canWrite': canWrite,
    'connectedAt': connectedAt.toIso8601String(),
    'lastActivityAt': lastActivityAt.toIso8601String(),
  };
}

/// 用户按作品预授权的范围与能力。
///
/// 预授权只存在宿主进程内，不会通过工具枚举给外部 Agent；[story_open] 只能使用
/// 这里已经登记过的 `sourceRef`，写权限也必须在预授权中由用户显式开启。
class McpProjectGrant {
  McpProjectGrant({
    required this.clientId,
    required this.sourceRef,
    required this.projectId,
    this.readScope = const EditorScope.all(),
    this.writeScope = const EditorScope.all(),
    this.canWrite = false,
    Set<String> allowedImportDirs = const {},
    Set<String> allowedAttachmentRefs = const {},
    this.allowImageReturn = false,
  }) : allowedImportDirs = Set.unmodifiable(allowedImportDirs),
       allowedAttachmentRefs = Set.unmodifiable(allowedAttachmentRefs);

  final String clientId;
  final String sourceRef;
  final String projectId;
  final EditorScope readScope;
  final EditorScope writeScope;
  final bool canWrite;
  final Set<String> allowedImportDirs;
  final Set<String> allowedAttachmentRefs;
  final bool allowImageReturn;

  /// 用户接管作品后旧预授权不可再次取得写权限。
  bool writeRevoked = false;

  bool get writable => canWrite && !writeRevoked;

  Map<String, Object?> toJson() => {
    'clientId': clientId,
    'sourceRef': sourceRef,
    'projectId': projectId,
    'canWrite': writable,
    'allowImageReturn': allowImageReturn,
    'readScope': readScope.toJson(),
    'writeScope': writeScope.toJson(),
  };
}

/// 一次已授权作品会话。外部 Agent 只看到 [sessionId]，真实工作区会话与写租约
/// 仅保存在宿主侧。
class McpSessionGrant {
  McpSessionGrant({
    required this.sessionId,
    required this.clientId,
    required this.projectId,
    required this.sourceRef,
    required this.workspaceSessionId,
    required this.leaseToken,
    required this.readScope,
    required this.writeScope,
    required this.canWrite,
    required this.allowedImportDirs,
    required this.allowedAttachmentRefs,
    required this.allowImageReturn,
    required this.createdAt,
  });

  final String sessionId;
  final String clientId;
  final String projectId;
  final String sourceRef;
  final String workspaceSessionId;
  final String? leaseToken;
  final EditorScope readScope;
  final EditorScope writeScope;
  final bool canWrite;
  final Set<String> allowedImportDirs;
  final Set<String> allowedAttachmentRefs;
  bool allowImageReturn;
  final DateTime createdAt;

  bool revoked = false;
  bool writeRevoked = false;

  bool get writable => canWrite && !writeRevoked && !revoked;

  bool get active => !revoked;

  Map<String, Object?> toJson() => {
    'sessionId': sessionId,
    'projectId': projectId,
    'canWrite': writable,
    'readScope': readScope.toJson(),
    'writeScope': writeScope.toJson(),
    'allowImageReturn': allowImageReturn,
    'createdAt': createdAt.toIso8601String(),
  };
}

/// 桌面 MCP 会话授权、客户端连接状态与真实路径边界控制。
///
/// 默认不暴露作品列表、原稿、图片或磁盘目录：只有宿主显式登记的作品预授权和
/// 会话授权才能被工具使用；外部 Agent 只能拿到不透明 `importEntryRef`。
class McpSessionAuth {
  McpSessionAuth({
    this.requirePairingToken = true,
    this.pairingTokenTtl = const Duration(minutes: 5),
    Random? random,
    DateTime Function()? clock,
    bool Function()? isImageEgressAllowed,
  }) : _random = random ?? Random.secure(),
       _clock = clock ?? DateTime.now,
       // ignore: prefer_initializing_formals
       _isImageEgressAllowed = isImageEgressAllowed {
    if (requirePairingToken) {
      issuePairingToken();
    }
  }

  final bool requirePairingToken;
  final Duration pairingTokenTtl;
  final Random _random;
  final DateTime Function() _clock;
  final bool Function()? _isImageEgressAllowed;

  String? _pairingToken;
  DateTime? _pairingTokenExpiresAt;

  final Map<String, McpClientConnection> _clients = {};
  final Map<String, McpProjectGrant> _projectGrants = {};
  final Map<String, McpSessionGrant> _sessions = {};
  final Map<String, Map<String, String>> _importHandles = {};

  /// 全局图片外发门控。未注入时默认禁止，避免任何路径意外把画面送出应用。
  bool get imageEgressAllowed => _isImageEgressAllowed?.call() ?? false;

  /// 只有全局允许图片外发且会话显式允许返回画面时才允许返回 PNG 字节。
  bool canReturnImages(McpSessionGrant grant) =>
      imageEgressAllowed && grant.allowImageReturn && !grant.revoked;

  // -------------------------------------------------------------------------
  // 配对令牌
  // -------------------------------------------------------------------------

  String? get pairingToken {
    if (_pairingToken == null) return null;
    if (_isTokenExpired()) {
      _pairingToken = null;
      _pairingTokenExpiresAt = null;
      return null;
    }
    return _pairingToken;
  }

  DateTime? get pairingTokenExpiresAt =>
      pairingToken == null ? null : _pairingTokenExpiresAt;

  /// 生成新的短期配对令牌并替换旧令牌。
  String rotatePairingToken() => issuePairingToken();

  String issuePairingToken({Duration? ttl}) {
    final token = _randomToken(32);
    _pairingToken = token;
    _pairingTokenExpiresAt = _clock().add(ttl ?? pairingTokenTtl);
    return token;
  }

  void invalidatePairingToken() {
    _pairingToken = null;
    _pairingTokenExpiresAt = null;
  }

  /// 校验配对令牌；未启用令牌校验时直接通过。
  bool verifyPairingToken(String? candidate) {
    if (!requirePairingToken) return true;
    final expected = pairingToken;
    if (expected == null || candidate == null || candidate.isEmpty) {
      return false;
    }
    return _constantTimeEquals(expected, candidate);
  }

  bool _isTokenExpired() {
    final expires = _pairingTokenExpiresAt;
    if (expires == null) return true;
    return !_clock().isBefore(expires);
  }

  static bool _constantTimeEquals(String a, String b) {
    final left = utf8.encode(a);
    final right = utf8.encode(b);
    if (left.length != right.length) return false;
    var diff = 0;
    for (var i = 0; i < left.length; i++) {
      diff |= left[i] ^ right[i];
    }
    return diff == 0;
  }

  // -------------------------------------------------------------------------
  // 客户端连接状态
  // -------------------------------------------------------------------------

  List<McpClientConnection> get clients =>
      List.unmodifiable(_clients.values.toList(growable: false));

  McpClientConnection? client(String clientId) => _clients[clientId];

  /// 握手成功后登记客户端；此时尚未授权任何作品。
  McpClientConnection registerClient({required String clientName}) {
    final now = _clock();
    final connection = McpClientConnection(
      clientId: 'client_${_randomToken(18)}',
      clientName: clientName.trim().isEmpty ? 'unknown' : clientName.trim(),
      connectedAt: now,
      lastActivityAt: now,
    );
    _clients[connection.clientId] = connection;
    return connection;
  }

  void touchClient(String clientId) {
    final connection = _clients[clientId];
    if (connection == null || !connection.isActive) return;
    connection.lastActivityAt = _clock();
  }

  /// 断开连接：立即撤销该客户端所有临时授权。
  List<McpSessionGrant> disconnectClient(String clientId) {
    final connection = _clients[clientId];
    if (connection != null) {
      connection.state = McpClientState.disconnected;
      connection.lastActivityAt = _clock();
    }
    _projectGrants.removeWhere((_, grant) => grant.clientId == clientId);
    return _revokeClientGrants(clientId);
  }

  /// 用户撤销某个客户端：断开连接状态并撤销其全部会话与预授权。
  List<McpSessionGrant> revokeClient(String clientId) {
    final connection = _clients[clientId];
    if (connection != null) {
      connection.state = McpClientState.revoked;
      connection.lastActivityAt = _clock();
    }
    _projectGrants.removeWhere((_, grant) => grant.clientId == clientId);
    return _revokeClientGrants(clientId);
  }

  List<McpSessionGrant> _revokeClientGrants(String clientId) {
    final affected = <McpSessionGrant>[];
    for (final grant in _sessions.values) {
      if (grant.clientId != clientId) continue;
      if (!grant.revoked) {
        grant.revoked = true;
        grant.writeRevoked = true;
        affected.add(grant);
      }
      _importHandles.remove(grant.sessionId);
    }
    return affected;
  }

  // -------------------------------------------------------------------------
  // 作品预授权与会话授权
  // -------------------------------------------------------------------------

  /// 用户显式授权某个客户端使用一个作品底稿。写权限只能通过这里授予。
  McpProjectGrant authorizeProject(McpProjectGrant grant) {
    final connection = _clients[grant.clientId];
    if (connection == null || !connection.isActive) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '客户端不存在或连接已失效，无法授权作品',
      );
    }
    if (grant.sourceRef.trim().isEmpty || grant.projectId.trim().isEmpty) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '作品授权缺少来源引用或作品标识',
      );
    }
    _projectGrants[_projectKey(grant.clientId, grant.sourceRef)] = grant;
    _recomputeClientState(grant.clientId);
    return grant;
  }

  McpProjectGrant? projectGrantForClient(String clientId, String sourceRef) {
    final grant = _projectGrants[_projectKey(clientId, sourceRef)];
    if (grant == null) return null;
    final connection = _clients[clientId];
    if (connection == null || !connection.isActive) return null;
    return grant;
  }

  List<McpProjectGrant> projectGrantsForClient(String clientId) {
    final connection = _clients[clientId];
    if (connection == null || !connection.isActive) return const [];
    return _projectGrants.values
        .where((grant) => grant.clientId == clientId)
        .toList(growable: false);
  }

  List<McpProjectGrant> get projectGrants =>
      List.unmodifiable(_projectGrants.values.toList(growable: false));

  /// 为已授权客户端创建作品会话，并绑定真实工作区会话与写租约。
  McpSessionGrant createSession({
    required String clientId,
    required McpProjectGrant projectGrant,
    required String workspaceSessionId,
    String? leaseToken,
  }) {
    final connection = _clients[clientId];
    if (connection == null || !connection.isActive) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '客户端不存在或连接已失效',
      );
    }
    if (projectGrant.clientId != clientId) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '作品授权不属于当前客户端',
      );
    }
    final canWrite = projectGrant.writable;
    final grant = McpSessionGrant(
      sessionId: 'sess_${_randomToken(18)}',
      clientId: clientId,
      projectId: projectGrant.projectId,
      sourceRef: projectGrant.sourceRef,
      workspaceSessionId: workspaceSessionId,
      leaseToken: leaseToken,
      readScope: projectGrant.readScope,
      writeScope: projectGrant.writeScope,
      canWrite: canWrite,
      allowedImportDirs: Set.unmodifiable(projectGrant.allowedImportDirs),
      allowedAttachmentRefs: Set.unmodifiable(
        projectGrant.allowedAttachmentRefs,
      ),
      allowImageReturn: projectGrant.allowImageReturn,
      createdAt: _clock(),
    );
    _sessions[grant.sessionId] = grant;
    _recomputeClientState(clientId);
    return grant;
  }

  McpSessionGrant? session(String sessionId) => _sessions[sessionId];

  List<McpSessionGrant> sessionsForClient(String clientId) => _sessions.values
      .where((grant) => grant.clientId == clientId && !grant.revoked)
      .toList(growable: false);

  /// 当前仍有效的全部会话，供应用内授权面板展示与调整。
  List<McpSessionGrant> get activeSessions =>
      _sessions.values.where((grant) => grant.active).toList(growable: false);

  /// 用户切换单个活跃会话的图片返回许可；会话不存在或已撤销时返回 false。
  bool setSessionAllowImageReturn(String sessionId, bool allow) {
    final grant = _sessions[sessionId];
    if (grant == null || !grant.active) return false;
    if (grant.allowImageReturn == allow) return true;
    grant.allowImageReturn = allow;
    return true;
  }

  /// 校验会话归属、客户端状态与（可选）写权限。任何不匹配统一返回无权限，
  /// 避免向外部 Agent 泄露其他会话是否存在。
  McpSessionGrant requireSession(
    String sessionId, {
    required String clientId,
    bool write = false,
  }) {
    final connection = _clients[clientId];
    if (connection == null || !connection.isActive) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '客户端连接已失效或已撤销',
      );
    }
    final grant = _sessions[sessionId];
    if (grant == null || grant.clientId != clientId || grant.revoked) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '会话不存在、不属于当前连接或已被撤销',
        suggestedAction: '请重新调用 story_open 获取当前连接的有效会话',
      );
    }
    if (write && !grant.writable) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '当前会话是只读会话，或写权限已被撤销',
        suggestedAction: '写操作只能由用户在应用内授权或重新移交写权限',
      );
    }
    return grant;
  }

  /// 撤销单个会话：读取与写入同时失效，并清空其导入句柄。
  void revokeSession(String sessionId) {
    final grant = _sessions[sessionId];
    if (grant == null) return;
    grant.revoked = true;
    grant.writeRevoked = true;
    _importHandles.remove(sessionId);
    _recomputeClientState(grant.clientId);
  }

  /// 用户接管某个作品：撤销该作品所有会话与预授权的写权限，但保留只读能力，
  /// 使旧会话迟到的写请求即使 `baseRevision` 未变也会被拒绝。
  List<McpSessionGrant> takeoverProject(String projectId) {
    final affected = <McpSessionGrant>[];
    for (final projectGrant in _projectGrants.values) {
      if (projectGrant.projectId == projectId && projectGrant.canWrite) {
        projectGrant.writeRevoked = true;
      }
    }
    for (final grant in _sessions.values) {
      if (grant.projectId != projectId || grant.revoked) continue;
      if (grant.canWrite && !grant.writeRevoked) {
        grant.writeRevoked = true;
        affected.add(grant);
      }
      _recomputeClientState(grant.clientId);
    }
    return affected;
  }

  void _recomputeClientState(String clientId) {
    final connection = _clients[clientId];
    if (connection == null || !connection.isActive) return;
    final grants = _projectGrants.values.where(
      (grant) => grant.clientId == clientId,
    );
    final sessions = _sessions.values.where(
      (grant) => grant.clientId == clientId && !grant.revoked,
    );
    if (grants.any((grant) => grant.writable) ||
        sessions.any((grant) => grant.writable)) {
      connection.state = McpClientState.authorizedReadWrite;
    } else if (grants.isNotEmpty || sessions.isNotEmpty) {
      connection.state = McpClientState.authorizedReadOnly;
    } else {
      connection.state = McpClientState.connected;
    }
  }

  // -------------------------------------------------------------------------
  // 授权导入目录与真实路径边界
  // -------------------------------------------------------------------------

  /// 把已授权目录解析为真实路径集合，供工作区 `SessionPermission` 与边界复核共用。
  Set<String> effectiveImportDirs(McpSessionGrant grant) {
    final result = <String>{};
    for (final raw in grant.allowedImportDirs) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      result.add(trimmed);
      try {
        if (Directory(trimmed).existsSync()) {
          result.add(Directory(trimmed).resolveSymbolicLinksSync());
        }
      } on FileSystemException {
        // 授权目录被移动或无法解析时只保留原值，后续复核会拒绝越界文件。
      }
    }
    return result;
  }

  /// 为已授权目录中的文件登记不透明句柄。仅宿主调用，外部 Agent 看不到磁盘路径。
  String registerImportEntry({
    required String sessionId,
    required String path,
  }) {
    final grant = _requireActiveGrant(sessionId);
    final realPath = _resolveWithinGrant(grant, path);
    final handles = _importHandles.putIfAbsent(sessionId, () => {});
    for (final entry in handles.entries) {
      if (entry.value == realPath) return entry.key;
    }
    final ref = 'imp_${_randomToken(18)}';
    handles[ref] = realPath;
    return ref;
  }

  /// 把外部传入的不透明 `importEntryRef` 解析为真实磁盘路径并再次复核边界。
  ///
  /// 绝不接受原始路径、`..` 穿越、相对路径或绝对路径直接访问；文件必须通过
  /// `resolveSymbolicLinksSync()` 解析后仍位于某个已授权目录之内。
  String resolveAuthorizedImportPath({
    required String sessionId,
    required String importEntryRef,
  }) {
    final grant = _requireActiveGrant(sessionId);
    if (!_isOpaqueHandle(importEntryRef)) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: 'asset_import 只接受宿主签发的 importEntryRef，不能直接传入磁盘路径',
        suggestedAction: '先调用 asset_search 获取 importEntryRef',
      );
    }
    final stored = _importHandles[sessionId]?[importEntryRef];
    if (stored == null) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: 'importEntryRef 不存在、已失效或不属于当前会话',
        suggestedAction: '重新调用 asset_search 获取当前会话的 importEntryRef',
      );
    }
    // 解析时再次走真实路径复核，避免登记后目录/链接被替换造成越界读取。
    return _resolveWithinGrant(grant, stored);
  }

  McpSessionGrant _requireActiveGrant(String sessionId) {
    final grant = _sessions[sessionId];
    if (grant == null || grant.revoked) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '会话不存在或已被撤销',
      );
    }
    final connection = _clients[grant.clientId];
    if (connection == null || !connection.isActive) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '客户端连接已失效或已撤销',
      );
    }
    return grant;
  }

  String _resolveWithinGrant(McpSessionGrant grant, String rawPath) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '导入文件路径为空',
      );
    }
    if (_containsTraversal(trimmed)) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '路径不允许包含相对穿越段（..）或当前目录段（.）',
      );
    }
    if (!_isAbsolutePath(trimmed)) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '仅接受已授权导入目录内的绝对文件路径',
      );
    }
    if (grant.allowedImportDirs.isEmpty) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '当前会话没有授权任何本地导入目录',
        suggestedAction: '请用户在应用内勾选需要导入的目录',
      );
    }
    final type = FileSystemEntity.typeSync(trimmed, followLinks: true);
    if (type != FileSystemEntityType.file) {
      throw EditorToolError(
        code: EditorToolError.assetMissing,
        message: '导入文件不存在或不是普通文件',
        location: trimmed,
      );
    }
    final String realFile;
    try {
      realFile = File(trimmed).resolveSymbolicLinksSync();
    } on FileSystemException catch (error) {
      throw EditorToolError(
        code: EditorToolError.assetMissing,
        message: '无法解析导入文件的真实路径：${error.message}',
        location: trimmed,
      );
    }
    for (final rawDir in grant.allowedImportDirs) {
      final dir = rawDir.trim();
      if (dir.isEmpty) continue;
      try {
        if (!Directory(dir).existsSync()) continue;
        final realDir = Directory(dir).resolveSymbolicLinksSync();
        if (_isWithinRealDir(realDir, realFile)) return realFile;
      } on FileSystemException {
        // 无法解析的目录视为无效授权目录，继续检查其他目录。
      }
    }
    throw EditorToolError(
      code: EditorToolError.permissionDenied,
      message: '目标文件不在已授权导入目录内，或通过符号链接逃逸出了授权目录',
      location: trimmed,
      suggestedAction: '把文件复制到已授权目录，或让用户重新勾选目录',
    );
  }

  static bool _isOpaqueHandle(String ref) {
    if (ref.isEmpty || ref.length > 128) return false;
    if (_containsTraversal(ref) || _isAbsolutePath(ref)) return false;
    if (ref.contains('/') || ref.contains(r'\') || ref.contains(':')) {
      return false;
    }
    return RegExp(r'^imp_[A-Za-z0-9_-]+$').hasMatch(ref);
  }

  static bool _containsTraversal(String path) {
    final segments = path.split(RegExp(r'[\\/]+'));
    for (final segment in segments) {
      if (segment == '..' || segment == '.') return true;
    }
    return false;
  }

  static bool _isAbsolutePath(String path) {
    if (path.startsWith('/') || path.startsWith(r'\')) return true;
    return RegExp(r'^[A-Za-z]:').hasMatch(path);
  }

  /// 校验真实文件路径确实位于真实目录内；Windows 下大小写不敏感。
  static bool _isWithinRealDir(String realDir, String realFile) {
    var dir = realDir.replaceAll(r'\', '/');
    var file = realFile.replaceAll(r'\', '/');
    while (dir.length > 1 && dir.endsWith('/')) {
      dir = dir.substring(0, dir.length - 1);
    }
    if (Platform.isWindows) {
      dir = dir.toLowerCase();
      file = file.toLowerCase();
    }
    if (file == dir) return false;
    return file.startsWith('$dir/');
  }

  String _projectKey(String clientId, String sourceRef) =>
      '$clientId\u0000$sourceRef';

  String _randomToken(int byteLength) {
    final bytes = List<int>.generate(
      byteLength,
      (_) => _random.nextInt(256),
      growable: false,
    );
    return base64Url.encode(bytes).replaceAll('=', '');
  }
}

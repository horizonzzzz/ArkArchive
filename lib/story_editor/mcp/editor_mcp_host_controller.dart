import 'dart:async';
import 'dart:io' show File, FileSystemException;
import 'dart:isolate';
import 'dart:typed_data' show BytesBuilder;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as image;

import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/editor_lore_provider.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/agent/mcp_settings_panel.dart';
import 'package:arknights_story_player/story_editor/platform/editor_platform.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/preview_runner/preview_runner.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_player/ui/stage_frame_painter.dart';

import 'mcp_auth.dart';
import 'mcp_host_adapter.dart';
import 'mcp_http_server.dart';

Uint8List? _encodePreviewFrameJpeg(Uint8List pngBytes) {
  try {
    final decoded = image.decodeImage(pngBytes);
    if (decoded == null) return null;
    final resized = decoded.width > 960
        ? image.copyResize(decoded, width: 960)
        : decoded;
    return Uint8List.fromList(image.encodeJpg(resized, quality: 78));
  } catch (_) {
    return null;
  }
}

/// 在独立顶层函数内调用 `Isolate.run`，避免闭包捕获宿主控制器实例。
Future<Uint8List?> _runEncodePreviewFrameJpeg(Uint8List pngBytes) {
  final copy = Uint8List.fromList(pngBytes);
  return Isolate.run(() => _encodePreviewFrameJpeg(copy));
}

/// 活跃剧情编辑器向 [EditorMcpHostController] 注册的实时协作契约。
class McpLiveEditorBinding {
  const McpLiveEditorBinding({
    required this.activeProjectId,
    required this.workspaceForProject,
    required this.isBuiltinAgentActive,
    required this.activeContextForProject,
    required this.onBeforePatchApply,
    required this.onMaterializeTransient,
    required this.onPatchApplied,
    required this.onFocusTarget,
    this.liveProjectForProject,
    this.onBackgroundProjectSaved,
  });

  final String? Function() activeProjectId;
  final EditorWorkspaceService? Function(String projectId) workspaceForProject;
  final EditorProject? Function(String projectId)? liveProjectForProject;
  final bool Function(String projectId) isBuiltinAgentActive;
  final EditorActiveContext Function(String projectId) activeContextForProject;
  final FutureOr<void> Function(String projectId) onBeforePatchApply;
  final FutureOr<void> Function(String projectId) onMaterializeTransient;
  final void Function(
    String projectId,
    EditorProject next, {
    required String summary,
    required List<String> affectedBeatRefs,
    required bool isUndo,
  })
  onPatchApplied;
  final Future<Map<String, Object?>> Function(
    String projectId, {
    String? sceneRef,
    String? beatRef,
    String? commandRef,
  })
  onFocusTarget;
  final void Function(EditorProject saved)? onBackgroundProjectSaved;
}

class _ManagedWorkspaceEntry {
  _ManagedWorkspaceEntry({
    required this.projectId,
    required this.workspace,
    required this.executor,
    required this.previewService,
    required this.catalog,
    required this.ownedWorkspace,
  });

  final String projectId;
  final EditorWorkspaceService workspace;
  final StoryEditorToolExecutor executor;
  final StoryPreviewService previewService;
  final MediaCatalog? catalog;
  final bool ownedWorkspace;
}

/// 应用级桌面 MCP 宿主控制器。
///
/// 统一协调 `AiSettingsRepository`、`McpAuthManager`、`McpHttpServer`、共享
/// 工具执行器与活跃 `StoryEditorPage` 绑定，确保手动编辑、内置助手与外部 MCP
/// 共享同一写租约与版本单真源。
class EditorMcpHostController extends ChangeNotifier implements McpHostAdapter {
  EditorMcpHostController({
    required this.storage,
    required this.store,
    required this.aiSettingsRepository,
    required this.agentSessionStore,
    this.loreProvider,
    this.materialIndexProvider,
    this.catalogProvider,
    this.previewServiceOverride,
    this.officialThumbnailLoader,
    this.onBackgroundProjectSaved,
    McpAuthManager? auth,
  }) : auth = auth ?? McpAuthManager(autoGenerateToken: false) {
    server = McpHttpServer(auth: this.auth, adapter: this);
    this.auth.addListener(_onDependencyChanged);
    server.addListener(_onDependencyChanged);
  }

  static const Duration _previewPrepareTimeout = Duration(seconds: 12);
  static const int _maxPreviewFramesReturned = 4;

  final EditorStorage storage;
  final AssetStore store;
  final AiSettingsRepository aiSettingsRepository;
  final AgentSessionStore agentSessionStore;
  final EditorLoreProvider? loreProvider;
  final Future<EditorMaterialIndex?> Function()? materialIndexProvider;
  final Future<MediaCatalog?> Function()? catalogProvider;
  final StoryPreviewService? previewServiceOverride;
  final Future<Uint8List?> Function(String key)? officialThumbnailLoader;
  final void Function(EditorProject saved)? onBackgroundProjectSaved;

  final McpAuthManager auth;
  late final McpHttpServer server;

  McpLiveEditorBinding? _binding;
  EditorPreviewResources? _previewResources;
  StageBundleResources? _bundleResources;
  Future<StageBundleResources?>? _bundleResourcesFuture;
  bool _starting = false;
  bool _disposed = false;
  String? _runtimeError;
  int _generation = 0;

  final Map<String, _ManagedWorkspaceEntry> _managed =
      <String, _ManagedWorkspaceEntry>{};
  final Map<String, String> _projectTitles = <String, String>{};

  void _onDependencyChanged() {
    if (!_disposed) notifyListeners();
  }

  /// 注册当前活跃的剧情编辑器实例。
  void attachEditor(McpLiveEditorBinding binding) {
    _binding = binding;
    _refreshKnownTitle(binding.activeProjectId());
    if (!_disposed) notifyListeners();
  }

  /// 解绑剧情编辑器实例；仅当对象匹配时清除，避免旧页面误清已挂载的新页面。
  void detachEditor(McpLiveEditorBinding binding) {
    if (!identical(_binding, binding)) return;
    _binding = null;
    if (!_disposed) notifyListeners();
  }

  void _refreshKnownTitle(String? projectId) {
    if (projectId == null || projectId.trim().isEmpty) return;
    final live = _binding?.liveProjectForProject?.call(projectId);
    if (live != null && live.title.trim().isNotEmpty) {
      _projectTitles[projectId] = live.title.trim();
    }
  }

  AiMcpConfig get config => aiSettingsRepository.current.mcp;

  McpServerRuntimeState get runtimeState {
    if (_starting) return McpServerRuntimeState.starting;
    if (server.isRunning) return McpServerRuntimeState.running;
    if (_runtimeError != null && _runtimeError!.trim().isNotEmpty) {
      return McpServerRuntimeState.error;
    }
    return McpServerRuntimeState.stopped;
  }

  String? get endpointUrl => server.endpointUrl;

  String? get runtimeError => _runtimeError ?? server.lastError;

  String? get bearerToken => auth.token;

  String? get clientConfigJson {
    final token = auth.token;
    if (token == null || token.isEmpty) return null;
    final url =
        server.endpointUrl ?? 'http://127.0.0.1:${config.port}$kMcpEndpointPath';
    return buildMcpClientConfigJson(endpointUrl: url, token: token);
  }

  /// 按草稿列表构造设置页展示项。
  List<McpProjectEntryView> buildProjectEntries(List<EditorProject> drafts) {
    final visible = drafts.where((d) => d.deletedAt == null).toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    for (final draft in visible) {
      _projectTitles[draft.id] = draft.title;
    }
    final activeId = activeEditorProjectId;
    return [
      for (final draft in visible)
        McpProjectEntryView(
          projectId: draft.id,
          title: draft.title.trim().isEmpty ? '未命名作品' : draft.title,
          isOpenInEditor: draft.id == activeId,
          isAuthorized: config.isProjectAuthorized(draft.id),
          canWrite: config.isProjectWritable(draft.id),
          hasActiveWriterSession: hasActiveWritableSessionForProject(draft.id),
        ),
    ];
  }

  /// 按作品摘要列表构造设置页展示项。
  List<McpProjectEntryView> buildProjectEntriesFromSummaries(
    List<McpProjectSummary> summaries,
  ) {
    final sorted = List<McpProjectSummary>.of(summaries)
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    for (final summary in sorted) {
      _projectTitles[summary.id] = summary.title;
    }
    final activeId = activeEditorProjectId;
    return [
      for (final summary in sorted)
        McpProjectEntryView(
          projectId: summary.id,
          title: summary.title.trim().isEmpty ? '未命名作品' : summary.title,
          isOpenInEditor:
              summary.isCurrentlyOpenInEditor || summary.id == activeId,
          isAuthorized: config.isProjectAuthorized(summary.id),
          canWrite: config.isProjectWritable(summary.id),
          hasActiveWriterSession: hasActiveWritableSessionForProject(
            summary.id,
          ),
        ),
    ];
  }

  /// 当前全部活跃外部客户端会话视图。
  List<McpActiveSessionView> get activeSessionViews {
    return [
      for (final session in auth.activeSessions)
        _toActiveSessionView(session),
    ];
  }

  /// 绑定到指定作品的活跃外部客户端会话视图。
  List<McpActiveSessionView> activeSessionsForProject(String projectId) {
    final id = projectId.trim();
    if (id.isEmpty) return const [];
    return [
      for (final session in auth.activeSessions)
        if (session.boundProjectId == id) _toActiveSessionView(session),
    ];
  }

  /// 指定作品当前是否存在持有写许可的活跃外部 MCP 会话。
  bool hasActiveWritableSessionForProject(String projectId) {
    final id = projectId.trim();
    if (id.isEmpty) return false;
    return auth.activeSessions.any(
      (session) =>
          session.boundProjectId == id && auth.canSessionWrite(session, id),
    );
  }

  McpActiveSessionView _toActiveSessionView(McpClientSession session) {
    final projectId = session.boundProjectId ?? '';
    final title = projectId.isEmpty
        ? '未绑定作品'
        : _resolveProjectTitle(projectId);
    final canWrite =
        projectId.isNotEmpty && auth.canSessionWrite(session, projectId);
    return McpActiveSessionView(
      sessionId: session.mcpSessionId,
      clientName: session.clientName,
      boundProjectId: projectId,
      boundProjectTitle: title,
      canWrite: canWrite,
      writeCount: session.writeCount,
    );
  }

  String _resolveProjectTitle(String projectId) {
    final live = _binding?.liveProjectForProject?.call(projectId);
    if (live != null && live.title.trim().isNotEmpty) {
      return live.title.trim();
    }
    final managed = _managed[projectId];
    if (managed != null && managed.workspace.project.title.trim().isNotEmpty) {
      return managed.workspace.project.title.trim();
    }
    final grantTitle = auth.grantFor(projectId)?.projectTitle.trim() ?? '';
    if (grantTitle.isNotEmpty) return grantTitle;
    final cached = _projectTitles[projectId]?.trim() ?? '';
    if (cached.isNotEmpty) return cached;
    return projectId;
  }

  // ---------------------------------------------------------------------------
  // 配置初始化与启停生命周期
  // ---------------------------------------------------------------------------

  /// 从持久化 AI 设置同步 MCP 鉴权状态，并在已启用时自动拉起本机服务。
  Future<void> initializeFromSettings() async {
    if (_disposed) return;
    _syncAuthFromConfig(config);
    if (config.enabled) {
      final token = await aiSettingsRepository.ensureMcpToken();
      if (_disposed) return;
      auth.setToken(token);
      await _startServerSafely(config.port);
    } else {
      final existing = await aiSettingsRepository.readMcpToken();
      if (_disposed) return;
      if (existing != null && existing.isNotEmpty) {
        auth.setToken(existing);
      }
      _runtimeError = null;
      if (server.isRunning) {
        await server.stop();
      }
      if (!_disposed) notifyListeners();
    }
  }

  void _syncAuthFromConfig(AiMcpConfig nextConfig) {
    final desiredIds = nextConfig.authorizedProjects.keys.toSet();
    for (final existing in List<McpProjectGrant>.of(auth.grants)) {
      if (!desiredIds.contains(existing.projectId)) {
        auth.revokeProject(existing.projectId);
        _relinquishMcpWriterIfAny(existing.projectId);
        _disposeManagedWorkspace(existing.projectId);
      }
    }
    for (final entry in nextConfig.authorizedProjects.entries) {
      auth.syncProjectGrant(
        entry.key,
        title: _projectTitles[entry.key],
        canWrite: entry.value.canWrite,
      );
    }
    auth.allowedImportDirs = nextConfig.allowedImportDirs;
    auth.defaultAllowImageReturn = nextConfig.allowImageReturn;
  }

  Future<void> _startServerSafely(int port) async {
    if (_disposed) return;
    _starting = true;
    _runtimeError = null;
    notifyListeners();
    try {
      await server.start(port: port);
      _runtimeError = null;
    } catch (error) {
      _runtimeError = server.lastError ?? '无法启动本机 MCP 服务（端口 $port）：$error';
    } finally {
      _starting = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> setEnabled(bool enabled) async {
    final next = config.copyWith(enabled: enabled);
    await aiSettingsRepository.saveMcpConfig(next);
    if (_disposed) return;
    if (enabled) {
      final token = await aiSettingsRepository.ensureMcpToken();
      if (_disposed) return;
      auth.setToken(token);
      _syncAuthFromConfig(next);
      await _startServerSafely(next.port);
    } else {
      _runtimeError = null;
      await server.stop();
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> setPort(int port) async {
    if (!AiMcpConfig.isValidPort(port)) {
      throw ArgumentError.value(port, 'port', '端口需为 1024-65535 或 0');
    }
    final next = config.copyWith(port: port);
    await aiSettingsRepository.saveMcpConfig(next);
    if (_disposed) return;
    if (next.enabled) {
      if (server.isRunning) {
        await server.stop();
      }
      final token = await aiSettingsRepository.ensureMcpToken();
      if (_disposed) return;
      auth.setToken(token);
      await _startServerSafely(port);
    } else {
      notifyListeners();
    }
  }

  Future<void> setFollowFocus(bool value) async {
    final next = config.copyWith(followFocus: value);
    await aiSettingsRepository.saveMcpConfig(next);
    if (!_disposed) notifyListeners();
  }

  Future<void> setAllowImageReturn(bool value) async {
    final next = config.copyWith(allowImageReturn: value);
    await aiSettingsRepository.saveMcpConfig(next);
    if (_disposed) return;
    auth.defaultAllowImageReturn = value;
    notifyListeners();
  }

  Future<String> rotateToken() async {
    final token = await aiSettingsRepository.rotateMcpToken();
    if (!_disposed) {
      auth.setToken(token);
      notifyListeners();
    }
    return token;
  }

  Future<void> authorizeProject(
    String projectId, {
    String? title,
    bool canWrite = true,
  }) async {
    final id = projectId.trim();
    if (id.isEmpty) return;
    if (title != null && title.trim().isNotEmpty) {
      _projectTitles[id] = title.trim();
    } else {
      _refreshKnownTitle(id);
    }
    final next = config.withProjectGrant(id, canWrite: canWrite);
    await aiSettingsRepository.saveMcpConfig(next);
    if (_disposed) return;
    auth.authorizeProject(id, title: _projectTitles[id], canWrite: canWrite);
    if (!canWrite) {
      _relinquishMcpWriterIfAny(id);
    }
    notifyListeners();
  }

  Future<void> revokeProject(String projectId) async {
    final id = projectId.trim();
    if (id.isEmpty) return;
    final next = config.withoutProjectGrant(id);
    await aiSettingsRepository.saveMcpConfig(next);
    if (_disposed) return;
    auth.revokeProject(id);
    _relinquishMcpWriterIfAny(id);
    _disposeManagedWorkspace(id);
    notifyListeners();
  }

  Future<void> addImportDir(String dir) async {
    final trimmed = dir.trim();
    if (trimmed.isEmpty) return;
    final next = config.copyWith(
      allowedImportDirs: [...config.allowedImportDirs, trimmed],
    );
    await aiSettingsRepository.saveMcpConfig(next);
    if (_disposed) return;
    auth.allowedImportDirs = next.allowedImportDirs;
    notifyListeners();
  }

  Future<void> removeImportDir(String dir) async {
    final trimmed = dir.trim();
    final nextDirs = config.allowedImportDirs
        .where((item) => item != trimmed)
        .toList(growable: false);
    final next = config.copyWith(allowedImportDirs: nextDirs);
    await aiSettingsRepository.saveMcpConfig(next);
    if (_disposed) return;
    auth.allowedImportDirs = next.allowedImportDirs;
    notifyListeners();
  }

  /// 立即停止并接管指定作品上的全部外部 MCP 写许可。
  void stopAndTakeOverProject(String projectId) {
    final id = projectId.trim();
    if (id.isEmpty) return;
    auth.stopAndTakeOverProject(id);
    _relinquishMcpWriterIfAny(id);
    if (!_disposed) notifyListeners();
  }

  /// 立即停止并接管单个外部 MCP 会话的写许可，保留只读。
  void stopAndTakeOverSession(String sessionId) {
    final session = auth.session(sessionId);
    final boundId = session?.boundProjectId;
    final wsSessionId = session?.workspaceSessionId;
    auth.stopAndTakeOverSession(sessionId);
    if (boundId != null && wsSessionId != null) {
      final workspace = _resolveExistingWorkspace(boundId);
      if (workspace != null && workspace.currentWriter?.id == wsSessionId) {
        workspace.takeover(
          ownerKind: EditorSessionOwnerKind.manual,
          permission: const SessionPermission.readWrite(),
        );
      }
    }
    if (!_disposed) notifyListeners();
  }

  /// 彻底断开单个外部 MCP 会话并释放其工作区写租约。
  void revokeSession(String sessionId) {
    final session = auth.session(sessionId);
    final boundId = session?.boundProjectId;
    final wsSessionId = session?.workspaceSessionId;
    auth.revokeSession(sessionId);
    if (boundId != null && wsSessionId != null) {
      final workspace = _resolveExistingWorkspace(boundId);
      if (workspace != null) {
        try {
          workspace.revokeSession(wsSessionId);
        } catch (_) {
          // 会话可能已被释放或接管。
        }
      }
    }
    if (!_disposed) notifyListeners();
  }

  /// 作品被移入最近删除或彻底删除时吊销授权、停止会话并清理后台工作区缓存。
  Future<void> handleProjectDeleted(String projectId) async {
    final id = projectId.trim();
    if (id.isEmpty) return;
    if (config.isProjectAuthorized(id)) {
      await aiSettingsRepository.saveMcpConfig(config.withoutProjectGrant(id));
    }
    if (_disposed) return;
    _projectTitles.remove(id);
    auth.revokeProject(id);
    _relinquishMcpWriterIfAny(id);
    _disposeManagedWorkspace(id);
    notifyListeners();
  }

  /// 远程备份恢复影响创作后，丢弃全部后台托管工作区并重置活跃会话租约。
  void handleExternalProjectsReloaded() {
    _generation++;
    final ids = List<String>.of(_managed.keys);
    for (final id in ids) {
      _disposeManagedWorkspace(id);
    }
    for (final session in auth.activeSessions) {
      session.workspaceSessionId = null;
      session.leaseToken = null;
    }
    if (!_disposed) notifyListeners();
  }

  /// 同步编辑器手动编辑/撤销/重做后的最新作品到控制器独立托管的工作区。
  ///
  /// 若该作品的 workspace 已与内置助手 bridge 共享，则跳过以避免双重推进版本号。
  void syncManualProject(EditorProject next) {
    if (_disposed) return;
    _projectTitles[next.id] = next.title;
    final entry = _managed[next.id];
    if (entry == null) return;
    final bridgeWorkspace = _binding?.workspaceForProject(next.id);
    if (identical(entry.workspace, bridgeWorkspace)) return;
    try {
      entry.workspace.syncExternalProject(next, bumpRevision: true);
    } catch (_) {
      // 同步异常不应阻断用户本地手动编辑。
    }
  }

  /// 查询指定作品当前活跃引用表，供编辑器高亮与定位复用。
  EditorRefTable? refsForProject(String projectId) {
    final bridgeWs = _binding?.workspaceForProject(projectId);
    if (bridgeWs != null) return bridgeWs.refs;
    return _managed[projectId]?.workspace.refs;
  }

  void _relinquishMcpWriterIfAny(String projectId) {
    final workspace = _resolveExistingWorkspace(projectId);
    if (workspace == null) return;
    final writer = workspace.currentWriter;
    if (writer != null && writer.ownerKind == EditorSessionOwnerKind.mcp) {
      workspace.takeover(
        ownerKind: EditorSessionOwnerKind.manual,
        permission: const SessionPermission.readWrite(),
      );
    }
  }

  EditorWorkspaceService? _resolveExistingWorkspace(String projectId) {
    final bridgeWs = _binding?.workspaceForProject(projectId);
    if (bridgeWs != null) return bridgeWs;
    return _managed[projectId]?.workspace;
  }

  void _disposeManagedWorkspace(String projectId) {
    final entry = _managed.remove(projectId);
    if (entry == null) return;
    entry.executor.clearPreviewCaches();
  }

  // ---------------------------------------------------------------------------
  // McpHostAdapter 实现
  // ---------------------------------------------------------------------------

  @override
  String get serverInstructions => mcpStoryEditingInstructions;

  @override
  String? get activeEditorProjectId => _binding?.activeProjectId();

  @override
  bool isBuiltinAgentRunning(String projectId) =>
      _binding?.isBuiltinAgentActive(projectId) ?? false;

  @override
  bool get hasLore => loreProvider != null;

  @override
  Future<List<McpProjectSummary>> listProjects() async {
    final byId = <String, EditorProject>{};
    try {
      for (final project in await storage.list()) {
        if (project.deletedAt != null) continue;
        byId[project.id] = project;
      }
    } catch (_) {
      // 读取本地目录失败时仍尝试返回当前编辑器已打开的作品。
    }
    final activeId = activeEditorProjectId;
    if (activeId != null) {
      final live = _binding?.liveProjectForProject?.call(activeId);
      if (live != null && live.deletedAt == null) {
        byId[live.id] = live;
      }
    }
    final list = byId.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    for (final project in list) {
      _projectTitles[project.id] = project.title;
    }
    return [
      for (final project in list)
        McpProjectSummary(
          id: project.id,
          title: project.title,
          updatedAt: project.updatedAt,
          sceneCount: project.scenes.length,
          beatCount: project.scenes.fold<int>(
            0,
            (sum, scene) => sum + scene.beats.length,
          ),
          isCurrentlyOpenInEditor: project.id == activeId,
        ),
    ];
  }

  @override
  List<McpToolDefinition> listSharedTools({
    required bool canWrite,
    required bool hasLore,
  }) {
    return StoryEditorToolRegistry.buildSharedToolSpecs(
          canWrite: canWrite,
          hasLore: hasLore,
          includeSourceRead: false,
          assetImportMode: StoryAssetImportMode.filePath,
          includeEvidenceImage: true,
        )
        .map(
          (spec) => McpToolDefinition(
            name: spec.name,
            description: spec.description,
            inputSchema: spec.inputSchema,
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<Map<String, Object?>> openProjectSession({
    required String projectId,
    required McpClientSession session,
    required bool canWrite,
  }) async {
    final entry = await _ensureWorkspaceEntry(projectId);
    final latestSession = auth.session(session.mcpSessionId) ?? session;
    final effectiveCanWrite =
        canWrite && auth.canSessionWrite(latestSession, projectId);
    if (effectiveCanWrite && isBuiltinAgentRunning(projectId)) {
      throw const McpToolError(
        code: 'WRITER_BUSY',
        message: '内置剧情助手正在运行，外部 MCP 写入暂不可用',
        hint: '请等待内置剧情助手完成或由用户停止后重试',
        retryable: true,
      );
    }
    final wsSession = _ensureWorkspaceSession(
      workspace: entry.workspace,
      session: latestSession,
      canWrite: effectiveCanWrite,
    );
    final project = entry.workspace.project;
    _projectTitles[projectId] = project.title;
    return {
      'revision': entry.workspace.revision,
      'projectId': projectId,
      'title': project.title,
      'sceneCount': project.scenes.length,
      'beatCount': project.scenes.fold<int>(
        0,
        (sum, scene) => sum + scene.beats.length,
      ),
      'canWrite': wsSession.canWrite,
      'isOpenInEditor': activeEditorProjectId == projectId,
      'workspaceSessionId': wsSession.id,
      if (wsSession.leaseToken != null) 'leaseToken': wsSession.leaseToken,
    };
  }

  @override
  Future<void> releaseProjectSession({
    required String projectId,
    required McpClientSession session,
  }) async {
    final wsSessionId = session.workspaceSessionId;
    final workspace = _resolveExistingWorkspace(projectId);
    if (workspace != null && wsSessionId != null) {
      try {
        workspace.revokeSession(wsSessionId);
      } catch (_) {
        // 租约可能已被接管或已失效。
      }
    }
    session.workspaceSessionId = null;
    session.leaseToken = null;
  }

  @override
  Future<McpToolCallResult> executeSharedTool({
    required String projectId,
    required McpClientSession session,
    required String toolName,
    required Map<String, Object?> arguments,
    required bool allowImages,
    required McpCancelToken cancelToken,
  }) async {
    cancelToken.ensureNotCancelled();
    final entry = await _ensureWorkspaceEntry(projectId);
    cancelToken.ensureNotCancelled();
    final latestSession = auth.session(session.mcpSessionId) ?? session;
    final isWriteTool = toolName == 'story_patch' || toolName == 'asset_import';
    final canWrite = auth.canSessionWrite(latestSession, projectId);
    if (isWriteTool) {
      if (!canWrite) {
        throw const McpToolError(
          code: 'NOT_AUTHORIZED',
          message: '当前会话无写入许可或已被接管',
        );
      }
      if (isBuiltinAgentRunning(projectId)) {
        throw const McpToolError(
          code: 'WRITER_BUSY',
          message: '内置剧情助手正在运行，外部 MCP 写入暂不可用',
          retryable: true,
        );
      }
    }
    final wsSession = _ensureWorkspaceSession(
      workspace: entry.workspace,
      session: latestSession,
      canWrite: isWriteTool && canWrite,
    );
    void Function()? previewCancelListener;
    final execResult = await entry.executor.execute(
      toolName,
      arguments,
      allowImages: allowImages,
      allowEvidenceImages: allowImages,
      isActive: () =>
          !_disposed &&
          !cancelToken.isCancelled &&
          !(auth.session(session.mcpSessionId)?.revoked ?? true),
      isWriteLeaseValid: () {
        final current = auth.session(session.mcpSessionId);
        return !_disposed &&
            !cancelToken.isCancelled &&
            current != null &&
            auth.canSessionWrite(current, projectId) &&
            !isBuiltinAgentRunning(projectId) &&
            wsSession.canWrite;
      },
      addCancelListener: cancelToken.addListener,
      removeCancelListener: cancelToken.removeListener,
      onPreviewTokenCreated: (previewToken) {
        previewCancelListener = () => previewToken.cancel();
        cancelToken.addListener(previewCancelListener!);
      },
      onPreviewTokenDisposed: (_) {
        final listener = previewCancelListener;
        if (listener != null) {
          cancelToken.removeListener(listener);
          previewCancelListener = null;
        }
      },
    );
    cancelToken.ensureNotCancelled();
    final images = <McpImageContent>[
      if (allowImages)
        for (final item in execResult.images)
          McpImageContent(
            bytes: item.bytes,
            mimeType: item.mimeType,
            label: item.label,
          ),
    ];
    if (allowImages &&
        (toolName == 'story_patch' || toolName == 'story_preview') &&
        execResult.previewReport != null &&
        images.length < _maxPreviewFramesReturned) {
      final remaining = _maxPreviewFramesReturned - images.length;
      final previewFrames = await _encodePreviewKeyframes(
        execResult.previewReport!,
        maxFrames: remaining,
      );
      images.addAll(previewFrames);
    }
    return McpToolCallResult(
      payload: execResult.payload,
      text: execResult.jsonText,
      images: images,
      isError: execResult.isError,
    );
  }

  @override
  Future<McpToolCallResult> executeGlobalLoreTool({
    required String toolName,
    required Map<String, Object?> arguments,
    required McpCancelToken cancelToken,
  }) async {
    final result = await StoryEditorToolExecutor.executeLoreTool(
      loreProvider: loreProvider,
      toolName: toolName,
      arguments: arguments,
      isActive: () => !_disposed && !cancelToken.isCancelled,
      addCancelListener: cancelToken.addListener,
      removeCancelListener: cancelToken.removeListener,
    );
    cancelToken.ensureNotCancelled();
    return McpToolCallResult(
      payload: result.payload,
      text: result.jsonText,
      isError: result.isError,
    );
  }

  @override
  Future<McpToolCallResult> importAuthorizedFile({
    required String projectId,
    required McpClientSession session,
    required File verifiedFile,
    String? displayName,
  }) async {
    final latestSession = auth.session(session.mcpSessionId) ?? session;
    if (!auth.canSessionWrite(latestSession, projectId)) {
      throw const McpToolError(
        code: 'NOT_AUTHORIZED',
        message: '当前会话无写入许可或已被接管',
      );
    }
    if (isBuiltinAgentRunning(projectId)) {
      throw const McpToolError(
        code: 'WRITER_BUSY',
        message: '内置剧情助手正在运行，外部 MCP 写入暂不可用',
        retryable: true,
      );
    }
    final entry = await _ensureWorkspaceEntry(projectId);
    final wsSession = _ensureWorkspaceSession(
      workspace: entry.workspace,
      session: latestSession,
      canWrite: true,
    );
    final Uint8List bytes;
    try {
      bytes = await _readBoundedFileBytes(verifiedFile, auth.maxAssetBytes);
    } on McpToolError {
      rethrow;
    } on FileSystemException catch (error) {
      throw McpToolError(
        code: 'INVALID_ARGUMENT',
        message: '无法读取待导入文件：${error.message}',
      );
    }
    final name = (displayName != null && displayName.trim().isNotEmpty)
        ? displayName.trim()
        : _basename(verifiedFile.path);
    try {
      final result = await entry.workspace.assetImport(
        sessionId: wsSession.id,
        leaseToken: wsSession.leaseToken!,
        bytes: bytes,
        name: name,
      );
      return McpToolCallResult(
        payload: {
          'ok': true,
          'assetKey': result.assetKey,
          'name': result.name,
          'sizeBytes': result.sizeBytes,
          'reused': result.reused,
        },
      );
    } on EditorToolError catch (error) {
      throw _toMcpToolError(error);
    }
  }

  @override
  Future<McpToolCallResult> undoLastBatch({
    required String projectId,
    required McpClientSession session,
    int? expectedBaseRevision,
  }) async {
    await _binding?.onBeforePatchApply(projectId);
    final latestSession = auth.session(session.mcpSessionId) ?? session;
    if (!auth.canSessionWrite(latestSession, projectId)) {
      throw const McpToolError(
        code: 'NOT_AUTHORIZED',
        message: '当前会话无写入许可或已被接管',
      );
    }
    if (isBuiltinAgentRunning(projectId)) {
      throw const McpToolError(
        code: 'WRITER_BUSY',
        message: '内置剧情助手正在运行，外部 MCP 撤回暂不可用',
        retryable: true,
      );
    }
    final entry = await _ensureWorkspaceEntry(projectId);
    final wsSessionId = latestSession.workspaceSessionId;
    if (wsSessionId == null || wsSessionId.isEmpty) {
      throw const McpToolError(
        code: 'INVALID_OPERATION',
        message: '当前会话尚无可撤销的批次',
      );
    }
    final wsSession = entry.workspace.sessionFor(wsSessionId);
    if (wsSession == null ||
        wsSession.revoked ||
        !wsSession.canWrite ||
        entry.workspace.currentWriter?.id != wsSession.id) {
      throw const McpToolError(
        code: 'NOT_AUTHORIZED',
        message: '当前会话已不再持有有效写租约，无法撤销批次',
      );
    }
    try {
      final outcome = await entry.workspace.undoLastBatch(
        sessionId: wsSessionId,
        expectedBaseRevision: expectedBaseRevision,
        restrictToSession: true,
      );
      final affectedBeatRefs = _extractBeatRefs(entry.workspace.refs, outcome);
      await _persistAndNotifyPatch(
        projectId: projectId,
        outcome: outcome,
        summary: '撤回外部 MCP 上一批次',
        affectedBeatRefs: affectedBeatRefs,
        isUndo: true,
      );
      entry.executor.clearPreviewCaches();
      return McpToolCallResult(
        payload: {
          'ok': true,
          'applied': true,
          'isUndo': true,
          'revision': outcome.revision,
          'changes': outcome.changes,
          'affectedRefs': outcome.affectedRefs,
          'removedRefs': outcome.removedRefs,
          'warnings': outcome.warnings,
        },
      );
    } on EditorToolError catch (error) {
      throw _toMcpToolError(error);
    }
  }

  @override
  Future<Map<String, Object?>> focusTarget({
    required String projectId,
    String? sceneRef,
    String? beatRef,
    String? commandRef,
  }) async {
    final binding = _binding;
    if (binding == null || binding.activeProjectId() != projectId) {
      return {
        'ok': true,
        'focused': false,
        'projectId': projectId,
        'note': '目标作品当前未在剧情编辑器打开',
      };
    }
    return binding.onFocusTarget(
      projectId,
      sceneRef: sceneRef,
      beatRef: beatRef,
      commandRef: commandRef,
    );
  }

  // ---------------------------------------------------------------------------
  // 工作区托管、写租约与试播资源
  // ---------------------------------------------------------------------------

  Future<_ManagedWorkspaceEntry> _ensureWorkspaceEntry(String projectId) async {
    final bridgeWorkspace = _binding?.workspaceForProject(projectId);
    final existing = _managed[projectId];
    if (bridgeWorkspace != null) {
      if (existing != null && identical(existing.workspace, bridgeWorkspace)) {
        return existing;
      }
      if (existing != null) {
        existing.executor.clearPreviewCaches();
      }
      final entry = await _createManagedEntry(
        projectId: projectId,
        workspace: bridgeWorkspace,
        ownedWorkspace: false,
      );
      _managed[projectId] = entry;
      return entry;
    }

    if (existing != null && existing.ownedWorkspace) {
      return existing;
    }
    if (existing != null) {
      existing.executor.clearPreviewCaches();
      _managed.remove(projectId);
    }

    final project = await _loadProjectForWorkspace(projectId);
    final materialIndex = await _loadMaterialIndexSafely();
    final catalog = await _loadCatalogSafely();
    final startGen = _generation;
    final workspace = await EditorWorkspaceService.open(
      project: project,
      sessionStore: agentSessionStore,
      assetLimitProvider: () => store.playbackSettings.editorAssetLimitBytes,
      repository: EditorStorageWorkspaceRepository(storage),
      materialIndex: materialIndex,
      catalog: catalog,
    );
    // 打开期间若触发备份恢复重载，避免写入旧快照到托管表。
    if (_disposed || startGen != _generation) {
      throw const McpToolError(
        code: 'CANCELLED',
        message: '工作区已重新加载，请重试',
        retryable: true,
      );
    }
    final entry = await _createManagedEntry(
      projectId: projectId,
      workspace: workspace,
      ownedWorkspace: true,
      catalog: catalog,
      materialIndex: materialIndex,
    );
    _managed[projectId] = entry;
    _projectTitles[projectId] = project.title;
    return entry;
  }

  Future<EditorProject> _loadProjectForWorkspace(String projectId) async {
    final live = _binding?.liveProjectForProject?.call(projectId);
    if (live != null && live.deletedAt == null) return live;
    final drafts = await storage.list();
    for (final draft in drafts) {
      if (draft.id == projectId && draft.deletedAt == null) {
        return draft;
      }
    }
    throw McpToolError(
      code: 'NOT_FOUND',
      message: '找不到作品 $projectId',
    );
  }

  Future<_ManagedWorkspaceEntry> _createManagedEntry({
    required String projectId,
    required EditorWorkspaceService workspace,
    required bool ownedWorkspace,
    MediaCatalog? catalog,
    EditorMaterialIndex? materialIndex,
  }) async {
    final resolvedCatalog = catalog ?? workspace.catalog;
    final resolvedMaterialIndex = materialIndex ?? workspace.materialIndex;
    final previewService =
        previewServiceOverride ??
        _buildPreviewService(
          resolvedCatalog,
          materialIndex: resolvedMaterialIndex,
        );
    late final StoryEditorToolExecutor executor;
    executor = StoryEditorToolExecutor(
      workspace: workspace,
      previewService: previewService,
      sessionProvider: () => _activeWorkspaceSessionForProject(projectId),
      loreProvider: loreProvider,
      assetThumbnailLoader: (key) =>
          _loadAssetThumbnail(key, loadedCatalog: resolvedCatalog),
      assetImportMode: StoryAssetImportMode.filePath,
      onBeforePatchApply: () => _binding?.onBeforePatchApply(projectId),
      onBeforeFirstWrite: () => _binding?.onMaterializeTransient(projectId),
      onPatchCommitted: (outcome, operations) async {
        final summary = _summarizePatch(outcome, operations);
        final affectedBeatRefs = _extractBeatRefs(workspace.refs, outcome);
        await _persistAndNotifyPatch(
          projectId: projectId,
          outcome: outcome,
          summary: summary,
          affectedBeatRefs: affectedBeatRefs,
          isUndo: false,
        );
      },
    );
    return _ManagedWorkspaceEntry(
      projectId: projectId,
      workspace: workspace,
      executor: executor,
      previewService: previewService,
      catalog: resolvedCatalog,
      ownedWorkspace: ownedWorkspace,
    );
  }

  EditorSession? _activeWorkspaceSessionForProject(String projectId) {
    final workspace = _resolveExistingWorkspace(projectId);
    if (workspace == null) return null;
    final writer = workspace.currentWriter;
    if (writer != null && writer.ownerKind == EditorSessionOwnerKind.mcp) {
      return writer;
    }
    for (final session in auth.activeSessions) {
      if (session.boundProjectId == projectId &&
          session.workspaceSessionId != null) {
        final wsSession = workspace.sessionFor(session.workspaceSessionId!);
        if (wsSession != null && !wsSession.revoked) return wsSession;
      }
    }
    return null;
  }

  EditorSession _ensureWorkspaceSession({
    required EditorWorkspaceService workspace,
    required McpClientSession session,
    required bool canWrite,
  }) {
    final existingId = session.workspaceSessionId;
    final existing = existingId == null
        ? null
        : workspace.sessionFor(existingId);
    final allowedDirs = auth.allowedImportDirs.toSet();
    final permission = canWrite
        ? SessionPermission.readWrite(
            allowImageEgress: auth.allowImageReturn,
            allowedImportDirs: allowedDirs,
          )
        : SessionPermission.readOnly(
            allowImageEgress: auth.allowImageReturn,
            allowedImportDirs: allowedDirs,
          );

    if (canWrite) {
      if (existing != null &&
          existing.canWrite &&
          existing.ownerKind == EditorSessionOwnerKind.mcp &&
          workspace.currentWriter?.id == existing.id &&
          _setEquals(existing.permission.allowedImportDirs, allowedDirs) &&
          existing.permission.allowImageEgress == auth.allowImageReturn) {
        session.leaseToken = existing.leaseToken;
        return existing;
      }
      final currentWriter = workspace.currentWriter;
      final EditorSession wsSession;
      if (currentWriter == null) {
        wsSession = workspace.openSession(
          ownerKind: EditorSessionOwnerKind.mcp,
          permission: permission,
        );
      } else {
        wsSession = workspace.takeover(
          ownerKind: EditorSessionOwnerKind.mcp,
          permission: permission,
        );
      }
      session.workspaceSessionId = wsSession.id;
      session.leaseToken = wsSession.leaseToken;
      return wsSession;
    }

    // 只读调用绝不覆盖已有的有效可写 MCP 会话绑定，避免导致后续 story_undo 失效或遗留孤儿写租约。
    if (existing != null &&
        !existing.revoked &&
        existing.ownerKind == EditorSessionOwnerKind.mcp) {
      if (existing.canWrite) {
        session.leaseToken = existing.leaseToken;
      }
      return existing;
    }
    final wsSession = workspace.openSession(
      ownerKind: EditorSessionOwnerKind.mcp,
      permission: permission,
    );
    session.workspaceSessionId = wsSession.id;
    session.leaseToken = null;
    return wsSession;
  }

  /// 有界读取待导入文件字节，防止校验后被替换为超大文件导致内存耗尽。
  static Future<Uint8List> _readBoundedFileBytes(
    File file,
    int maxBytes,
  ) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in file.openRead()) {
      builder.add(chunk);
      if (builder.length > maxBytes) {
        throw McpToolError(
          code: 'INVALID_ARGUMENT',
          message: '文件体积超出上限（最大 ${(maxBytes / (1024 * 1024)).toStringAsFixed(0)} MiB）',
        );
      }
    }
    return builder.takeBytes();
  }

  Future<void> _persistAndNotifyPatch({
    required String projectId,
    required PatchOutcome outcome,
    required String summary,
    required List<String> affectedBeatRefs,
    required bool isUndo,
  }) async {
    _projectTitles[projectId] = outcome.project.title;
    final binding = _binding;
    final isOpenInEditor = binding?.activeProjectId() == projectId;
    if (!isOpenInEditor) {
      await storage.save(outcome.project);
      onBackgroundProjectSaved?.call(outcome.project);
      binding?.onBackgroundProjectSaved?.call(outcome.project);
    }
    binding?.onPatchApplied(
      projectId,
      outcome.project,
      summary: summary,
      affectedBeatRefs: affectedBeatRefs,
      isUndo: isUndo,
    );
  }

  EditorPreviewResources _ensurePreviewResources() {
    return _previewResources ??= EditorPreviewResources(store);
  }

  Future<EditorMaterialIndex?> _loadMaterialIndexSafely() async {
    final provider = materialIndexProvider;
    if (provider == null) return null;
    try {
      return await provider();
    } catch (_) {
      return null;
    }
  }

  Future<MediaCatalog?> _loadCatalogSafely() async {
    final provider = catalogProvider;
    if (provider == null) return null;
    try {
      return await provider();
    } catch (_) {
      return null;
    }
  }

  Future<StageBundleResources?> _loadBundleResourcesSafely() {
    final existing = _bundleResources;
    if (existing != null) return Future.value(existing);
    return _bundleResourcesFuture ??= () async {
      try {
        final loaded = await StageBundleResources.load();
        if (_disposed) {
          loaded.dispose();
          return null;
        }
        _bundleResources = loaded;
        return loaded;
      } catch (_) {
        return null;
      }
    }();
  }

  StoryPreviewService _buildPreviewService(
    MediaCatalog? catalog, {
    EditorMaterialIndex? materialIndex,
  }) {
    return StoryPreviewService(
      renderer: catalog == null
          ? null
          : StagePreviewFrameRenderer.basic(catalog: catalog),
      stagePreparer: _preparePreviewStage,
      catalog: catalog,
      characterNameResolver: materialIndex == null
          ? null
          : (key) {
              final label = materialIndex
                  .describe(type: FieldType.character, key: key)
                  .label
                  .trim();
              if (label.isEmpty || label == key) return null;
              return label;
            },
    );
  }

  /// 为 MCP 离屏试播准备带真实纹理与舞台资源的渲染上下文；失败或超时降级无纹理路径。
  Future<PreviewPreparedStage?> _preparePreviewStage(
    PreviewRequest request,
    PreviewCancellationToken token,
  ) async {
    if (_disposed || token.isCancelled) return null;
    final CompiledProject compiled;
    try {
      compiled = request.project.compile();
    } on FormatException {
      return null;
    }
    final resources = _ensurePreviewResources();
    var active = true;
    final prepareFuture = resources.prepare(
      request.project,
      compiled,
      end: compiled.script.commands.length,
      audible: false,
      active: () => active && !_disposed && !token.isCancelled,
    );
    final PreparedStage prepared;
    try {
      prepared = await prepareFuture.timeout(
        _previewPrepareTimeout,
        onTimeout: () {
          active = false;
          throw TimeoutException('MCP 离屏试播纹理准备超时');
        },
      );
    } on TimeoutException {
      return null;
    } catch (_) {
      active = false;
      return null;
    }
    if (_disposed || token.isCancelled) {
      prepared.dispose();
      return null;
    }
    final bundle = await _loadBundleResourcesSafely();
    if (_disposed || token.isCancelled) {
      prepared.dispose();
      return null;
    }
    var hasVisualMediaRef = false;
    prepared.catalog.collect(
      compiled.script,
      <String>[],
      onReference: (_, ref) {
        if (ref.kind != AssetKind.music &&
            ref.kind != AssetKind.sfx &&
            ref.kind != AssetKind.video &&
            ref.files.isNotEmpty) {
          hasVisualMediaRef = true;
        }
      },
    );
    if (!hasVisualMediaRef) {
      hasVisualMediaRef = compiled.script.commands.any(
        (c) =>
            (c.tag == 'bgeffect' || c.tag == 'effect') &&
            c.value('name').isNotEmpty,
      );
    }
    final hasMissingTexture = prepared.warnings.any(
      (warning) =>
          warning.message.contains('无法加载图片') ||
          warning.message.contains('无法加载特效'),
    );
    final canRenderRealFrame =
        prepared.textures.isNotEmpty ||
        (!hasVisualMediaRef && !hasMissingTexture);
    final painter = StageFramePainter(
      catalog: prepared.catalog,
      textures: prepared.textures,
      slideMask: bundle?.slideMask,
      slideMaskShader: bundle?.slideMaskShader,
      sprites: bundle?.sprites ?? const {},
      fontFamily: bundle?.fontFamily ?? StageBundleResources.defaultFontFamily,
    );
    return PreviewPreparedStage(
      renderer: StagePreviewFrameRenderer(
        painter: painter,
        hasVisualAssets: canRenderRealFrame,
      ),
      catalog: prepared.catalog,
      effectAssets: prepared.engine.effectAssets,
      characterArtSize: (key) {
        final art = prepared.catalog.character(key);
        return art == null ? null : ui.Offset(art.size.width, art.size.height);
      },
      imageNaturalWidth: (key) => prepared
          .textures[prepared.catalog.image(key, cg: true)]
          ?.width
          .toDouble(),
      warnings: [for (final warning in prepared.warnings) warning.message],
      onDispose: prepared.dispose,
    );
  }

  Future<Uint8List?> _loadAssetThumbnail(
    String refId, {
    required MediaCatalog? loadedCatalog,
  }) async {
    final override = officialThumbnailLoader;
    if (override != null) return override(refId);
    final trimmed = refId.trim();
    if (trimmed.isEmpty || _disposed) return null;
    final resources = _ensurePreviewResources();
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    Duration remaining() => deadline.difference(DateTime.now());
    MediaCatalog? catalog = loadedCatalog;
    if (catalog == null) {
      final left = remaining();
      if (left <= Duration.zero) return null;
      try {
        catalog = await resources.pickerCatalog().timeout(left);
      } catch (_) {
        return null;
      }
    }
    if (_disposed) return null;
    final candidates = <Uri>[];
    final characterBody = catalog.character(trimmed)?.body;
    if (characterBody != null) {
      candidates.add(characterBody);
    } else if (catalog.backgroundPpu.containsKey(trimmed.toLowerCase())) {
      candidates.add(catalog.image(trimmed, cg: false));
    } else {
      candidates.add(catalog.image(trimmed, cg: false));
      candidates.add(catalog.image(trimmed, cg: true));
    }
    for (final uri in candidates) {
      if (_disposed) return null;
      final left = remaining();
      if (left <= Duration.zero) return null;
      try {
        final bytes = await resources.store.loadTransient(uri).timeout(left);
        if (bytes.isNotEmpty && detectImageMimeType(bytes) != null) {
          return bytes;
        }
      } catch (_) {
        // 单个候选失败或超时时继续尝试下一候选。
      }
    }
    return null;
  }

  Future<List<McpImageContent>> _encodePreviewKeyframes(
    PreviewReport report, {
    required int maxFrames,
  }) async {
    if (maxFrames <= 0) return const [];
    final available = [
      for (final frame in report.frames)
        if (frame.pngBytes != null &&
            frame.pngBytes!.isNotEmpty &&
            !frame.imageOmitted)
          frame,
    ];
    if (available.isEmpty) return const [];
    final selected = <PreviewFrame>[];
    if (available.length <= maxFrames) {
      selected.addAll(available);
    } else if (maxFrames == 1) {
      selected.add(available.first);
    } else {
      for (var i = 0; i < maxFrames; i++) {
        final idx =
            ((i * (available.length - 1)) / (maxFrames - 1)).round().clamp(
              0,
              available.length - 1,
            );
        selected.add(available[idx]);
      }
    }
    final result = <McpImageContent>[];
    for (final frame in selected) {
      final raw = frame.pngBytes!;
      final jpeg = await _runEncodePreviewFrameJpeg(raw);
      if (jpeg != null && jpeg.isNotEmpty) {
        result.add(
          McpImageContent(
            bytes: jpeg,
            mimeType: 'image/jpeg',
            label: frame.frameId,
          ),
        );
      } else {
        result.add(
          McpImageContent(
            bytes: raw,
            mimeType: 'image/png',
            label: frame.frameId,
          ),
        );
      }
    }
    return result;
  }

  static String _summarizePatch(
    PatchOutcome outcome,
    List<Map<String, Object?>> operations,
  ) {
    final count = outcome.changes.isNotEmpty
        ? outcome.changes.length
        : operations.length;
    if (count == 0) return '更新作品';
    final firstOp = operations.isNotEmpty ? operations.first['op'] : null;
    if (firstOp is String && firstOp.trim().isNotEmpty) {
      return count == 1 ? firstOp.trim() : '${firstOp.trim()} 等 $count 处';
    }
    return '修改 $count 处';
  }

  static List<String> _extractBeatRefs(
    EditorRefTable refs,
    PatchOutcome outcome,
  ) {
    final result = <String>[];
    for (final ref in outcome.affectedRefs) {
      if (refs.beatLocation(ref) != null) {
        if (!result.contains(ref)) result.add(ref);
        continue;
      }
      final cmdLoc = refs.commandLocation(ref);
      if (cmdLoc != null) {
        final beatRef = refs.beatRefAt(cmdLoc.scene, cmdLoc.beat);
        if (beatRef != null && !result.contains(beatRef)) {
          result.add(beatRef);
        }
      }
    }
    return result;
  }

  static McpToolError _toMcpToolError(EditorToolError error) => McpToolError(
    code: error.code,
    message: error.message,
    hint: error.suggestedAction,
    retryable: error.retryable,
    details: error.details,
  );

  static String _basename(String path) {
    final normalized = path.replaceAll(r'\', '/');
    final idx = normalized.lastIndexOf('/');
    final name = idx >= 0 ? normalized.substring(idx + 1) : normalized;
    return name.trim().isEmpty ? 'asset' : name.trim();
  }

  static bool _setEquals(Set<String> left, Set<String> right) {
    if (left.length != right.length) return false;
    for (final item in left) {
      if (!right.contains(item)) return false;
    }
    return true;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _binding = null;
    for (final entry in _managed.values) {
      entry.executor.clearPreviewCaches();
    }
    _managed.clear();
    server.removeListener(_onDependencyChanged);
    auth.removeListener(_onDependencyChanged);
    server.dispose();
    auth.dispose();
    _bundleResources?.dispose();
    _bundleResources = null;
    _previewResources?.dispose();
    _previewResources = null;
    super.dispose();
  }
}

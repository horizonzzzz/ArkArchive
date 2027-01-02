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
  }) : auth = auth ?? McpAuthManager() {
    server = McpHttpServer(auth: this.auth, adapter: this);
    this.auth.addListener(_onDependencyChanged);
    server.addListener(_onDependencyChanged);
    _editIdleTimer = Timer.periodic(_editIdlePruneInterval, (_) {
      _pruneIdleEdits();
    });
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
  final Set<String> _deletingProjects = <String>{};
  final Map<String, Future<void>> _backgroundWrites = <String, Future<void>>{};
  final Map<String, EditorProject> _pendingManualProjects =
      <String, EditorProject>{};
  final Map<String, Future<_ManagedWorkspaceEntry>> _openingWorkspaces =
      <String, Future<_ManagedWorkspaceEntry>>{};
  final Map<String, _ManagedWorkspaceEntry> _managed =
      <String, _ManagedWorkspaceEntry>{};
  final Map<String, String> _projectTitles = <String, String>{};
  Timer? _editIdleTimer;
  static const Duration _editIdlePruneInterval = Duration(seconds: 30);

  void _onDependencyChanged() {
    if (_disposed) return;
    _releaseStaleMcpWriters();
    notifyListeners();
  }

  void _pruneIdleEdits() {
    if (_disposed) return;
    final expired = auth.pruneExpiredEditSessions();
    if (expired.isEmpty) return;
    _releaseStaleMcpWriters();
    if (!_disposed) notifyListeners();
  }

  void _releaseStaleMcpWriters() {
    final projectIds = <String>{
      ..._managed.keys,
      for (final session in auth.activeSessions) ?session.boundProjectId,
      ?activeEditorProjectId,
    };
    for (final projectId in projectIds) {
      if (auth.hasActiveEditingSessionForProject(projectId)) continue;
      final workspace = _resolveExistingWorkspace(projectId);
      final writer = workspace?.currentWriter;
      if (workspace != null &&
          writer != null &&
          writer.ownerKind == EditorSessionOwnerKind.mcp) {
        workspace.takeover(
          ownerKind: EditorSessionOwnerKind.manual,
          permission: const SessionPermission.readWrite(),
        );
      }
    }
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

  String? get clientConfigJson {
    final url =
        server.endpointUrl ??
        'http://127.0.0.1:${config.port}$kMcpEndpointPath';
    return buildMcpClientConfigJson(endpointUrl: url);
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
          hasActiveWriterSession: hasActiveWritableSessionForProject(
            summary.id,
          ),
        ),
    ];
  }

  /// 当前全部活跃外部客户端会话视图。
  List<McpActiveSessionView> get activeSessionViews {
    return [
      for (final session in auth.activeSessions) _toActiveSessionView(session),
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

  /// 指定作品当前是否存在活跃（未超时）的外部编辑回合。
  bool hasActiveWritableSessionForProject(String projectId) {
    return hasActiveEditingSessionForProject(projectId);
  }

  /// 指定作品当前是否存在活跃（未超时）的外部编辑回合。
  bool hasActiveEditingSessionForProject(String projectId) {
    final id = projectId.trim();
    if (id.isEmpty) return false;
    return auth.hasActiveEditingSessionForProject(id);
  }

  McpActiveSessionView _toActiveSessionView(McpClientSession session) {
    final projectId = session.boundProjectId ?? '';
    final title = projectId.isEmpty ? '未绑定作品' : _resolveProjectTitle(projectId);
    final activeEdit = projectId.isEmpty
        ? null
        : auth.activeEditForSession(session.mcpSessionId, projectId);
    final isEditing =
        activeEdit != null && !auth.isEditSessionExpired(activeEdit);
    return McpActiveSessionView(
      sessionId: session.mcpSessionId,
      clientName: session.clientName,
      boundProjectId: projectId,
      boundProjectTitle: title,
      canWrite: isEditing,
      writeCount: session.writeCount,
      isEditing: isEditing,
      editReason: isEditing ? activeEdit.editReason : '',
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

  Future<void> initializeFromSettings() async {
    if (_disposed) return;
    final current = config;
    _syncAuthFromConfig(current);
    if (current.enabled) {
      await _startServerSafely(current.port);
    } else {
      _runtimeError = null;
      if (server.isRunning) {
        await server.stop();
      }
      if (!_disposed) notifyListeners();
    }
  }

  void _syncAuthFromConfig(AiMcpConfig nextConfig) {
    final desiredIds = nextConfig.authorizedProjectIds.toSet();
    for (final existing in List<McpProjectGrant>.of(auth.grants)) {
      if (!desiredIds.contains(existing.projectId)) {
        auth.revokeProject(existing.projectId);
        _relinquishMcpWriterIfAny(existing.projectId);
        _disposeManagedWorkspace(existing.projectId);
      }
    }
    for (final id in desiredIds) {
      auth.syncProjectGrant(id, title: _projectTitles[id]);
    }
    auth.allowedImportDirs = nextConfig.allowedImportDirs;
  }

  Future<AiMcpConfig?> _updateMcpConfigSafely(
    AiMcpConfig Function(AiMcpConfig current) updater,
  ) async {
    try {
      final updated = await aiSettingsRepository.updateMcpConfig(updater);
      return updated.mcp;
    } catch (error) {
      _runtimeError = '保存 MCP 配置失败：$error';
      if (!_disposed) notifyListeners();
      return null;
    }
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
    final updated = await _updateMcpConfigSafely(
      (current) => current.copyWith(enabled: enabled),
    );
    if (updated == null || _disposed) return;
    final latest = config;
    _syncAuthFromConfig(latest);
    if (latest.enabled) {
      await _startServerSafely(latest.port);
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
    final updated = await _updateMcpConfigSafely(
      (current) => current.copyWith(port: port),
    );
    if (updated == null || _disposed) return;
    final latest = config;
    _syncAuthFromConfig(latest);
    if (latest.enabled) {
      if (server.isRunning) {
        await server.stop();
      }
      await _startServerSafely(latest.port);
    } else if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> authorizeProject(String projectId, {String? title}) async {
    final id = projectId.trim();
    if (id.isEmpty) return;
    if (title != null && title.trim().isNotEmpty) {
      _projectTitles[id] = title.trim();
    } else {
      _refreshKnownTitle(id);
    }
    final updated = await _updateMcpConfigSafely(
      (current) => current.withProjectGrant(id),
    );
    if (updated == null || _disposed) return;
    final latest = config;
    _syncAuthFromConfig(latest);
    if (latest.isProjectAuthorized(id)) {
      _deletingProjects.remove(id);
      auth.authorizeProject(id, title: _projectTitles[id]);
    }
    notifyListeners();
  }

  Future<void> revokeProject(String projectId) async {
    final id = projectId.trim();
    if (id.isEmpty) return;
    final updated = await _updateMcpConfigSafely(
      (current) => current.withoutProjectGrant(id),
    );
    if (updated == null || _disposed) return;
    final latest = config;
    _syncAuthFromConfig(latest);
    if (!latest.isProjectAuthorized(id)) {
      auth.revokeProject(id);
      _relinquishMcpWriterIfAny(id);
      _disposeManagedWorkspace(id);
    }
    notifyListeners();
  }

  Future<void> addImportDir(String dir) async {
    final trimmed = dir.trim();
    if (trimmed.isEmpty) return;
    final updated = await _updateMcpConfigSafely((current) {
      if (current.allowedImportDirs.contains(trimmed)) return current;
      return current.copyWith(
        allowedImportDirs: [...current.allowedImportDirs, trimmed],
      );
    });
    if (updated == null || _disposed) return;
    auth.allowedImportDirs = updated.allowedImportDirs;
    notifyListeners();
  }

  Future<void> removeImportDir(String dir) async {
    final trimmed = dir.trim();
    final updated = await _updateMcpConfigSafely(
      (current) => current.copyWith(
        allowedImportDirs: current.allowedImportDirs
            .where((item) => item != trimmed)
            .toList(growable: false),
      ),
    );
    if (updated == null || _disposed) return;
    auth.allowedImportDirs = updated.allowedImportDirs;
    notifyListeners();
  }

  /// 立即打断指定作品当前活跃编辑回合、取消在途请求并释放工作区写租约给 manual。
  void stopAndTakeOverProject(String projectId) {
    final id = projectId.trim();
    if (id.isEmpty) return;
    server.cancelInflightForProject(id, reason: 'stop and take over');
    auth.stopAndTakeOverProject(id);
    _relinquishMcpWriterIfAny(id);
    if (!_disposed) notifyListeners();
  }

  /// 立即打断单个外部 MCP 会话持有的活跃编辑回合、取消在途请求并释放写租约给 manual。
  void stopAndTakeOverSession(String sessionId) {
    final session = auth.session(sessionId);
    final boundId = session?.boundProjectId;
    final wsSessionId = session?.workspaceSessionId;
    final edit = auth.activeEditOfSession(sessionId);
    final projectIds = <String>{
      ?boundId,
      ?edit?.projectId,
    };
    server.cancelInflightForSession(sessionId, reason: 'stop and take over');
    auth.stopAndTakeOverSession(sessionId);
    for (final projectId in projectIds) {
      final workspace = _resolveExistingWorkspace(projectId);
      if (workspace == null) continue;
      final writer = workspace.currentWriter;
      if (writer != null &&
          writer.ownerKind == EditorSessionOwnerKind.mcp &&
          (wsSessionId == null || writer.id == wsSessionId)) {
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
    await prepareForProjectDeletion(id);
    final updated = await _updateMcpConfigSafely(
      (current) => current.withoutProjectGrant(id),
    );
    if (updated != null && !_disposed) {
      auth.allowedImportDirs = updated.allowedImportDirs;
    }
    _projectTitles.remove(id);
    if (!_disposed) notifyListeners();
    _deletingProjects.remove(id);
  }

  /// 在删除作品写盘前中止其全部 MCP 在途请求与后台落盘，防止删除被旧补丁覆盖。
  Future<void> prepareForProjectDeletion(String projectId) async {
    final id = projectId.trim();
    if (id.isEmpty) return;
    _deletingProjects.add(id);
    _openingWorkspaces.remove(id);
    auth.revokeProject(id);
    server.cancelInflightForProject(id, reason: 'project deleting');
    _relinquishMcpWriterIfAny(id);
    _disposeManagedWorkspace(id);
    _pendingManualProjects.remove(id);
    final pending = _backgroundWrites[id];
    if (pending != null) {
      try {
        await pending;
      } catch (_) {
        // 后台落盘失败不应阻断删除流程。
      }
    }
    if (!_disposed) notifyListeners();
  }

  /// 删除写盘失败时解除删除标记并恢复持久化授权。
  void cancelProjectDeletion(String projectId) {
    final id = projectId.trim();
    if (id.isEmpty) return;
    _deletingProjects.remove(id);
    if (_disposed) return;
    _syncAuthFromConfig(config);
    notifyListeners();
  }

  /// 远程备份恢复影响创作后，丢弃全部后台托管工作区并重置活跃会话租约。
  void handleExternalProjectsReloaded() {
    _invalidateForExternalReload();
    if (!_disposed) notifyListeners();
  }

  /// 备份恢复写盘前先中止在途 MCP 请求并等待已在进行的后台落盘结束。
  Future<void> prepareForExternalReload() async {
    _invalidateForExternalReload();
    final pending = _backgroundWrites.values.toList(growable: false);
    if (pending.isNotEmpty) {
      await Future.wait([
        for (final future in pending) future.catchError((Object _) {}),
      ]);
    }
    if (!_disposed) notifyListeners();
  }

  void _invalidateForExternalReload() {
    _generation++;
    server.cancelAllInflight(reason: 'projects reloaded');
    auth.clearAllEditState();
    final activeId = activeEditorProjectId;
    final ids = <String>{
      ..._managed.keys,
      ..._backgroundWrites.keys,
      ?activeId,
    };
    for (final session in auth.activeSessions) {
      final boundId = session.boundProjectId;
      final wsSessionId = session.workspaceSessionId;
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
    }
    for (final id in ids) {
      _relinquishMcpWriterIfAny(id);
      _disposeManagedWorkspace(id);
    }
    for (final session in auth.activeSessions) {
      session.workspaceSessionId = null;
      session.leaseToken = null;
    }
    _pendingManualProjects.clear();
    _openingWorkspaces.clear();
  }

  /// 同步编辑器手动编辑/撤销/重做后的最新作品到控制器独立托管的工作区。
  ///
  /// 若该作品的 workspace 已与内置助手 bridge 共享，则跳过以避免双重推进版本号。
  void syncManualProject(EditorProject next) {
    if (_disposed) return;
    if (_deletingProjects.contains(next.id)) return;
    _projectTitles[next.id] = next.title;
    final entry = _managed[next.id];
    if (entry == null) {
      _pendingManualProjects[next.id] = next;
      return;
    }
    final bridgeWorkspace = _binding?.workspaceForProject(next.id);
    if (!identical(entry.workspace, bridgeWorkspace)) {
      try {
        entry.workspace.syncExternalProject(next, bumpRevision: true);
      } catch (_) {
        // 同步异常不应阻断用户本地手动编辑。
      }
    }
    _pendingManualProjects.remove(next.id);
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
  String get serverInstructions => mcpServerEditingInstructions;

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
    const editSessionNote =
        '\n\n【MCP 编辑回合要求】调用前必须先调用 story_edit_session(action="begin") '
        '开启编辑回合并获取编辑锁；完成后调用 story_edit_session(action="end") 结束。'
        '若返回 EDIT_INTERRUPTED，表示用户已停止并接管本轮编辑，必须立即停止后续编辑并告知用户，'
        '未经用户明确同意不要再次调用 story_edit_session(action="begin")。';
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
            description:
                (spec.name == 'story_patch' || spec.name == 'asset_import')
                ? '${spec.description}$editSessionNote'
                : spec.description,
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
    final wsSession = _ensureWorkspaceSession(
      workspace: entry.workspace,
      session: latestSession,
      canWrite: false,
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
      'canWrite': false,
      'isEditing': auth.isSessionEditingProject(
        latestSession.mcpSessionId,
        projectId,
      ),
      'isOpenInEditor': activeEditorProjectId == projectId,
      'workspaceSessionId': wsSession.id,
      if (wsSession.leaseToken != null) 'leaseToken': wsSession.leaseToken,
    };
  }

  McpToolError _editRequiredError() => const McpToolError(
    code: 'EDIT_SESSION_REQUIRED',
    message: kMcpEditRequiredMessage,
    hint: '请先调用 story_edit_session(action="begin") 开启编辑回合',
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
  );

  String _requireActiveEditForWrite(
    McpClientSession session,
    String projectId,
  ) {
    final current = auth.session(session.mcpSessionId) ?? session;
    final termination = auth.editTerminationFor(
      current.mcpSessionId,
      projectId,
    );
    if (termination?.kind == McpEditTerminationKind.interrupted) {
      throw _editInterruptedError();
    }
    if (termination?.kind == McpEditTerminationKind.idleTimeout) {
      throw _editTimeoutError();
    }
    final edit = auth.activeEditForSession(current.mcpSessionId, projectId);
    if (edit == null) {
      throw _editRequiredError();
    }
    if (auth.isEditSessionExpired(edit)) {
      auth.pruneExpiredEditSessions();
      throw _editTimeoutError();
    }
    auth.touchActiveEditForSession(current.mcpSessionId, projectId);
    return edit.editId;
  }

  bool _editStillMatches(
    McpClientSession session,
    String projectId,
    String editId,
  ) {
    final current = auth.session(session.mcpSessionId);
    return current != null &&
        auth.activeEditForSession(current.mcpSessionId, projectId)?.editId ==
            editId;
  }

  Never _throwEditInactive(McpClientSession session, String projectId) {
    final current = auth.session(session.mcpSessionId) ?? session;
    final before = auth.editTerminationFor(current.mcpSessionId, projectId);
    if (before?.kind == McpEditTerminationKind.interrupted) {
      throw _editInterruptedError();
    }
    if (before?.kind == McpEditTerminationKind.idleTimeout) {
      throw _editTimeoutError();
    }
    auth.pruneExpiredEditSessions();
    final after = auth.editTerminationFor(current.mcpSessionId, projectId);
    if (after?.kind == McpEditTerminationKind.interrupted) {
      throw _editInterruptedError();
    }
    if (after?.kind == McpEditTerminationKind.idleTimeout) {
      throw _editTimeoutError();
    }
    throw _editRequiredError();
  }

  @override
  Future<Map<String, Object?>> beginEditSession({
    required String projectId,
    required McpClientSession session,
    required McpEditSession edit,
  }) async {
    final latestSession = auth.session(session.mcpSessionId) ?? session;
    if (isBuiltinAgentRunning(projectId)) {
      throw const McpToolError(
        code: 'WRITER_BUSY',
        message: '内置剧情助手正在运行，外部 MCP 写入暂不可用',
        hint: '请等待内置剧情助手完成或由用户停止后重试',
        retryable: true,
      );
    }
    if (_disposed ||
        auth
                .activeEditForSession(latestSession.mcpSessionId, projectId)
                ?.editId !=
            edit.editId) {
      _throwEditInactive(latestSession, projectId);
    }
    final entry = await _ensureWorkspaceEntry(projectId);
    if (_disposed ||
        auth
                .activeEditForSession(latestSession.mcpSessionId, projectId)
                ?.editId !=
            edit.editId) {
      _throwEditInactive(latestSession, projectId);
    }
    final wsSession = _ensureWorkspaceSession(
      workspace: entry.workspace,
      session: latestSession,
      canWrite: true,
    );
    if (!wsSession.canWrite ||
        wsSession.leaseToken == null ||
        entry.workspace.currentWriter?.id != wsSession.id) {
      throw const McpToolError(
        code: 'NOT_AUTHORIZED',
        message: '当前会话无法获取作品写租约',
      );
    }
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
      'canWrite': true,
      'isEditing': true,
      'workspaceSessionId': wsSession.id,
      if (wsSession.leaseToken != null) 'leaseToken': wsSession.leaseToken,
    };
  }

  @override
  Future<Map<String, Object?>> endEditSession({
    required String projectId,
    required McpClientSession session,
    required McpEditSession edit,
  }) async {
    final latestSession = auth.session(session.mcpSessionId) ?? session;
    final workspace = _resolveExistingWorkspace(projectId);
    final wsSessionId = latestSession.workspaceSessionId;
    if (workspace != null && wsSessionId != null) {
      if (workspace.currentWriter?.id == wsSessionId) {
        workspace.takeover(
          ownerKind: EditorSessionOwnerKind.manual,
          permission: const SessionPermission.readWrite(),
        );
      }
      try {
        workspace.revokeSession(wsSessionId);
      } catch (_) {
        // 工作区会话可能已被接管或释放。
      }
    }
    latestSession.workspaceSessionId = null;
    latestSession.leaseToken = null;
    return {'revision': workspace?.revision ?? 0, 'projectId': projectId};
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
    final startGen = _generation;
    final latestSession = auth.session(session.mcpSessionId) ?? session;
    final isWriteTool = toolName == 'story_patch' || toolName == 'asset_import';
    final canWrite = auth.canSessionWrite(latestSession, projectId);
    String? startedEditId;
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
      startedEditId = _requireActiveEditForWrite(latestSession, projectId);
    }
    final entry = await _ensureWorkspaceEntry(projectId);
    cancelToken.ensureNotCancelled();
    if (isWriteTool &&
        !_editStillMatches(latestSession, projectId, startedEditId!)) {
      _throwEditInactive(latestSession, projectId);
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
          startGen == _generation &&
          !_deletingProjects.contains(projectId) &&
          !cancelToken.isCancelled &&
          !(auth.session(session.mcpSessionId)?.revoked ?? true) &&
          (startedEditId == null ||
              auth
                      .activeEditForSession(session.mcpSessionId, projectId)
                      ?.editId ==
                  startedEditId),
      isWriteLeaseValid: () {
        final current = auth.session(session.mcpSessionId);
        return !_disposed &&
            startGen == _generation &&
            !_deletingProjects.contains(projectId) &&
            !cancelToken.isCancelled &&
            current != null &&
            auth.canSessionWrite(current, projectId) &&
            (startedEditId == null ||
                auth
                        .activeEditForSession(current.mcpSessionId, projectId)
                        ?.editId ==
                    startedEditId) &&
            !isBuiltinAgentRunning(projectId) &&
            wsSession.canWrite &&
            wsSession.leaseToken != null &&
            wsSession.leaseToken == current.leaseToken &&
            entry.workspace.currentWriter?.id == wsSession.id;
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
    if (isWriteTool &&
        !_editStillMatches(latestSession, projectId, startedEditId!)) {
      _throwEditInactive(latestSession, projectId);
    }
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
      allowImages: true,
      isActive: () => !_disposed && !cancelToken.isCancelled,
      addCancelListener: cancelToken.addListener,
      removeCancelListener: cancelToken.removeListener,
    );
    cancelToken.ensureNotCancelled();
    final images = <McpImageContent>[
      for (final item in result.images)
        McpImageContent(
          bytes: item.bytes,
          mimeType: item.mimeType,
          label: item.label,
        ),
    ];
    return McpToolCallResult(
      payload: result.payload,
      text: result.jsonText,
      images: images,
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
    final startGen = _generation;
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
    final startedEditId = _requireActiveEditForWrite(latestSession, projectId);
    final entry = await _ensureWorkspaceEntry(projectId);
    if (!_editStillMatches(latestSession, projectId, startedEditId)) {
      _throwEditInactive(latestSession, projectId);
    }
    final wsSession = _ensureWorkspaceSession(
      workspace: entry.workspace,
      session: latestSession,
      canWrite: true,
    );
    if (_disposed ||
        startGen != _generation ||
        _deletingProjects.contains(projectId)) {
      throw const McpToolError(
        code: 'CANCELLED',
        message: '工作区已重新加载，请重试',
        retryable: true,
      );
    }
    final currentSession = auth.session(session.mcpSessionId) ?? session;
    if (!auth.canSessionWrite(currentSession, projectId) ||
        auth
                .activeEditForSession(currentSession.mcpSessionId, projectId)
                ?.editId !=
            startedEditId ||
        !wsSession.canWrite ||
        wsSession.leaseToken == null ||
        wsSession.leaseToken != currentSession.leaseToken ||
        entry.workspace.currentWriter?.id != wsSession.id) {
      if (auth
              .activeEditForSession(currentSession.mcpSessionId, projectId)
              ?.editId !=
          startedEditId) {
        _throwEditInactive(currentSession, projectId);
      }
      throw const McpToolError(
        code: 'NOT_AUTHORIZED',
        message: '当前会话无写入许可或已被接管',
      );
    }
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
      if (_disposed ||
          startGen != _generation ||
          _deletingProjects.contains(projectId)) {
        throw const McpToolError(
          code: 'CANCELLED',
          message: '工作区已重新加载，请重试',
          retryable: true,
        );
      }
      if (!_editStillMatches(latestSession, projectId, startedEditId)) {
        _throwEditInactive(latestSession, projectId);
      }
      final importSession = auth.session(session.mcpSessionId) ?? session;
      if (!importSession.canWrite ||
          !wsSession.canWrite ||
          wsSession.leaseToken == null ||
          wsSession.leaseToken != importSession.leaseToken ||
          entry.workspace.currentWriter?.id != wsSession.id) {
        throw const McpToolError(
          code: 'NOT_AUTHORIZED',
          message: '当前会话无写入许可或已被接管',
        );
      }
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
    final startGen = _generation;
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
    final startedEditId = _requireActiveEditForWrite(latestSession, projectId);
    await _binding?.onBeforePatchApply(projectId);
    if (!_editStillMatches(latestSession, projectId, startedEditId)) {
      _throwEditInactive(latestSession, projectId);
    }
    final entry = await _ensureWorkspaceEntry(projectId);
    if (!_editStillMatches(latestSession, projectId, startedEditId)) {
      _throwEditInactive(latestSession, projectId);
    }
    if (_disposed ||
        startGen != _generation ||
        _deletingProjects.contains(projectId)) {
      throw const McpToolError(
        code: 'CANCELLED',
        message: '工作区已重新加载，请重试',
        retryable: true,
      );
    }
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
        wsSession.leaseToken == null ||
        wsSession.leaseToken != latestSession.leaseToken ||
        entry.workspace.currentWriter?.id != wsSession.id ||
        auth
                .activeEditForSession(latestSession.mcpSessionId, projectId)
                ?.editId !=
            startedEditId) {
      if (auth
              .activeEditForSession(latestSession.mcpSessionId, projectId)
              ?.editId !=
          startedEditId) {
        _throwEditInactive(latestSession, projectId);
      }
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
        expectedGeneration: startGen,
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
      final startGen = _generation;
      final entry = await _createManagedEntry(
        projectId: projectId,
        workspace: bridgeWorkspace,
        ownedWorkspace: false,
      );
      if (_disposed || startGen != _generation) {
        entry.executor.clearPreviewCaches();
        throw const McpToolError(
          code: 'CANCELLED',
          message: '工作区已重新加载，请重试',
          retryable: true,
        );
      }
      _managed[projectId] = entry;
      _pendingManualProjects.remove(projectId);
      _projectTitles[projectId] = entry.workspace.project.title;
      return entry;
    }

    if (existing != null && existing.ownedWorkspace) {
      return existing;
    }
    if (existing != null) {
      existing.executor.clearPreviewCaches();
      _managed.remove(projectId);
    }
    final opening = _openingWorkspaces[projectId];
    if (opening != null) return opening;
    final future = _openOwnedWorkspace(projectId);
    _openingWorkspaces[projectId] = future;
    try {
      return await future;
    } finally {
      if (identical(_openingWorkspaces[projectId], future)) {
        _openingWorkspaces.remove(projectId);
      }
    }
  }

  Future<_ManagedWorkspaceEntry> _openOwnedWorkspace(String projectId) async {
    final startGen = _generation;
    final project = await _loadProjectForWorkspace(projectId);
    final materialIndex = await _loadMaterialIndexSafely();
    final catalog = await _loadCatalogSafely();
    if (_disposed ||
        startGen != _generation ||
        _deletingProjects.contains(projectId)) {
      throw const McpToolError(
        code: 'CANCELLED',
        message: '工作区已重新加载，请重试',
        retryable: true,
      );
    }
    final workspace = await EditorWorkspaceService.open(
      project: project,
      sessionStore: agentSessionStore,
      assetLimitProvider: () => store.playbackSettings.editorAssetLimitBytes,
      repository: EditorStorageWorkspaceRepository(storage),
      materialIndex: materialIndex,
      catalog: catalog,
    );
    if (_disposed ||
        startGen != _generation ||
        _deletingProjects.contains(projectId)) {
      throw const McpToolError(
        code: 'CANCELLED',
        message: '工作区已重新加载，请重试',
        retryable: true,
      );
    }
    final live = _binding?.liveProjectForProject?.call(projectId);
    final pending = _pendingManualProjects.remove(projectId);
    EditorProject? latest = live ?? pending;
    if (live != null && pending != null && pending.id == projectId) {
      if (!pending.updatedAt.isBefore(live.updatedAt)) latest = pending;
    }
    if (latest != null &&
        latest.id == projectId &&
        latest.deletedAt == null &&
        (!identical(latest, project) ||
            latest.updatedAt != project.updatedAt)) {
      workspace.syncExternalProject(latest, bumpRevision: true);
    }
    final entry = await _createManagedEntry(
      projectId: projectId,
      workspace: workspace,
      ownedWorkspace: true,
      catalog: catalog,
      materialIndex: materialIndex,
    );
    if (_disposed ||
        startGen != _generation ||
        _deletingProjects.contains(projectId)) {
      entry.executor.clearPreviewCaches();
      throw const McpToolError(
        code: 'CANCELLED',
        message: '工作区已重新加载，请重试',
        retryable: true,
      );
    }
    _managed[projectId] = entry;
    _projectTitles[projectId] = workspace.project.title;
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
    throw McpToolError(code: 'NOT_FOUND', message: '找不到作品 $projectId');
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
    final entryGeneration = _generation;
    late final StoryEditorToolExecutor executor;
    executor = StoryEditorToolExecutor(
      workspace: workspace,
      previewService: previewService,
      sessionProvider: () => _activeWorkspaceSessionForProject(projectId),
      loreProvider: loreProvider,
      assetThumbnailLoader: (key) =>
          _loadAssetThumbnail(key, loadedCatalog: resolvedCatalog),
      assetImportMode: StoryAssetImportMode.filePath,
      enableTurnDedupe: false,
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
          expectedGeneration: entryGeneration,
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
          message:
              '文件体积超出上限（最大 ${(maxBytes / (1024 * 1024)).toStringAsFixed(0)} MiB）',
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
    int? expectedGeneration,
  }) async {
    final expectedGen = expectedGeneration ?? _generation;
    _projectTitles[projectId] = outcome.project.title;
    final binding = _binding;
    final isOpenInEditor = binding?.activeProjectId() == projectId;
    bool isStale() =>
        _disposed ||
        expectedGen != _generation ||
        _deletingProjects.contains(projectId) ||
        !auth.isAuthorized(projectId);
    if (isStale()) return;
    if (!isOpenInEditor) {
      final previous = _backgroundWrites[projectId] ?? Future<void>.value();
      final done = Completer<void>();
      final chained = done.future;
      _backgroundWrites[projectId] = chained;
      try {
        try {
          await previous;
        } catch (_) {
          // 前序后台落盘失败不应阻断后续补丁。
        }
        if (isStale()) return;
        await storage.save(outcome.project);
        if (!isStale()) {
          onBackgroundProjectSaved?.call(outcome.project);
          binding?.onBackgroundProjectSaved?.call(outcome.project);
        }
      } finally {
        if (!done.isCompleted) done.complete();
        if (identical(_backgroundWrites[projectId], chained)) {
          _backgroundWrites.remove(projectId);
        }
      }
    }
    if (isStale()) return;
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
        final idx = ((i * (available.length - 1)) / (maxFrames - 1))
            .round()
            .clamp(0, available.length - 1);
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
    _editIdleTimer?.cancel();
    _binding = null;
    _deletingProjects.clear();
    _backgroundWrites.clear();
    _pendingManualProjects.clear();
    _openingWorkspaces.clear();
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

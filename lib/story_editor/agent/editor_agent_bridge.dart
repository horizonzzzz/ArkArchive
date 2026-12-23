import 'dart:async';
// ignore_for_file: prefer_initializing_formals

import 'package:flutter/foundation.dart';

import 'package:arknights_story_player/story_editor/agent/agent_chat_panel.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/builtin_agent_controller.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/mcp/mcp_ipc_host.dart';
import 'package:arknights_story_player/story_editor/mcp/mcp_session_auth.dart';
import 'package:arknights_story_player/story_editor/preview_runner/story_preview_service.dart';
import 'package:arknights_story_player/story_editor/platform/editor_platform.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';

/// 外部 MCP 会话当前占用作品的只读快照，用于编辑器顶部横幅。
class EditorExternalSessionInfo {
  const EditorExternalSessionInfo({
    required this.sessionId,
    required this.clientId,
    required this.clientName,
    required this.canWrite,
    required this.writeScope,
  });

  final String sessionId;
  final String clientId;
  final String clientName;
  final bool canWrite;
  final EditorScope writeScope;

  String get permissionLabel => canWrite ? '可写' : '只读';

  String get writeScopeLabel {
    if (!canWrite) return '仅只读';
    if (writeScope.wholeProject) return '全作品';
    final parts = <String>[
      if (writeScope.sceneRefs.isNotEmpty)
        '幕 ${(writeScope.sceneRefs.toList()..sort()).join('、')}',
      if (writeScope.beatRefs.isNotEmpty)
        '分镜 ${(writeScope.beatRefs.toList()..sort()).join('、')}',
    ];
    return parts.isEmpty ? '未指定范围' : parts.join('；');
  }

  String get lastActionLabel => canWrite ? '外部写入会话进行中' : '外部只读会话进行中';
}

/// 把编辑器、内置 Agent 控制器与桌面 MCP 宿主桥接给 `AgentChatPanel` 的控制器。
///
/// 页面只保留布局与弹层，会话生命周期、补丁工作副本动作和 MCP 状态都集中在这里。
class EditorAgentBridge extends ChangeNotifier {
  EditorAgentBridge({
    required EditorStorage storage,
    required AssetStore store,
    required EditorActiveContext Function() activeContextProvider,
    required void Function(EditorProject project) onProjectMerged,
    required void Function(EditorProject project) onProjectSavedAsNew,
    required Future<void> Function(EditorProject workingCopy)
    onPlayWorkingCopy,
    required void Function(EditorProject original, EditorProject workingCopy)
    onCompareBeforeAfter,
    required void Function(List<String> issues) onLocateIssue,
    required void Function(String message, {bool isError}) onNotice,
    AiSettingsRepository? aiSettingsRepository,
    ChatModelAdapter? chatModelAdapter,
    ImageGenService? imageGenService,
    AgentSessionStore? agentSessionStore,
    McpIpcHost? mcpIpcHost,
    StoryPreviewService? previewService,
  }) : _previewService = previewService,
       _storage = storage,
       _activeContextProvider = activeContextProvider,
       _onProjectMerged = onProjectMerged,
       _onProjectSavedAsNew = onProjectSavedAsNew,
       _onPlayWorkingCopy = onPlayWorkingCopy,
       _onCompareBeforeAfter = onCompareBeforeAfter,
       _onLocateIssue = onLocateIssue,
       _onNotice = onNotice,
       _settingsRepository =
           aiSettingsRepository ??
           AiSettingsRepository(store: store, secretStore: MemoryAiSecretStore()),
       _ownsSettingsRepository = aiSettingsRepository == null,
       _modelAdapter = chatModelAdapter ?? const DartanticChatModelAdapter(),
       _imageGenService = imageGenService ?? ImageGenService(),
       _sessionStore = agentSessionStore ?? MemoryAgentSessionStore(),
       _mcpIpcHost = mcpIpcHost {
    _mcpIpcHost?.addListener(_onHostChanged);
    if (_ownsSettingsRepository) {
      unawaited(_loadSettingsSafely());
    }
    _focusTargets.add(this);
  }

  final EditorStorage _storage;
  final EditorActiveContext Function() _activeContextProvider;
  final void Function(EditorProject project) _onProjectMerged;
  final void Function(EditorProject project) _onProjectSavedAsNew;
  final Future<void> Function(EditorProject workingCopy) _onPlayWorkingCopy;
  final void Function(EditorProject original, EditorProject workingCopy)
  _onCompareBeforeAfter;
  final void Function(List<String> issues) _onLocateIssue;
  final void Function(String message, {bool isError}) _onNotice;
  final AiSettingsRepository _settingsRepository;
  final bool _ownsSettingsRepository;
  final ChatModelAdapter _modelAdapter;
  final ImageGenService _imageGenService;
  final AgentSessionStore _sessionStore;
  final McpIpcHost? _mcpIpcHost;
  final StoryPreviewService? _previewService;
  static final List<EditorAgentBridge> _focusTargets = [];

  /// 交给 `McpIpcHost(focusHandler: ...)` 的全局温和定位入口。
  static Future<Map<String, Object?>> focusHandler({
    required String sessionId,
    required String projectId,
    String? sceneRef,
    String? beatRef,
    String? commandRef,
  }) async {
    for (final bridge in List<EditorAgentBridge>.of(_focusTargets)) {
      final result = await bridge.handleStoryFocus(
        sessionId: sessionId,
        projectId: projectId,
        sceneRef: sceneRef,
        beatRef: beatRef,
        commandRef: commandRef,
      );
      if (result['reason'] != 'project_not_open') return result;
    }
    return const <String, Object?>{
      'focused': false,
      'reason': 'project_not_open',
    };
  }

  EditorWorkspaceService? _workspace;
  BuiltinAgentController? _controller;
  EditorProject? _originalProject;
  int _bindGeneration = 0;
  bool _disposed = false;
  bool _busy = false;
  bool _pageActive = true;
  bool _pageMounted = true;
  bool _followEnabled = true;
  String? _lastActionMessage;
  bool _lastActionIsError = false;
  String? _lastErrorText;

  EditorWorkspaceService? get workspace => _workspace;
  EditorProject? get originalProject => _originalProject;
  BuiltinAgentController? get controller => _controller;
  bool get isReady => _workspace != null && _controller != null;
  bool get isBusy => _busy;
  String? get lastActionMessage => _lastActionMessage;
  bool get lastActionIsError => _lastActionIsError;

  /// 是否已配置可用的对话模型；未配置时面板内给出引导。
  bool get isChatConfigured {
    final chat = _settingsRepository.current.chat;
    return chat.enabled &&
        chat.baseUrl.trim().isNotEmpty &&
        chat.modelId.trim().isNotEmpty;
  }

  Future<void> _loadSettingsSafely() async {
    try {
      await _settingsRepository.loadSettings();
      if (!_disposed) notifyListeners();
    } catch (_) {
      // 读取失败时保持未配置状态，由面板内引导提示用户重新设置。
    }
  }

  Future<void>? loadSettingsIfNeeded() async {
    if (!_ownsSettingsRepository) return;
    try {
      await _settingsRepository.loadSettings();
      notifyListeners();
    } catch (_) {
      // 读取失败时保持未配置状态，由面板内引导提示用户重新设置。
    }
  }

  void setPageState({
    required bool active,
    required bool mounted,
    bool followEnabled = true,
  }) {
    _pageActive = active;
    _pageMounted = mounted;
    _followEnabled = followEnabled;
  }

  Future<void> bindProject(EditorProject project) async {
    final generation = ++_bindGeneration;
    await _detachController();
    final workspace = await EditorWorkspaceService.open(
      project: project,
      sessionStore: _sessionStore,
      repository: EditorStorageWorkspaceRepository(_storage),
    );
    if (_disposed || generation != _bindGeneration) return;
    _workspace = workspace;
    _originalProject = project;
    final controller = BuiltinAgentController(
      workspace: workspace,
      previewService:
          _previewService ??
          StoryPreviewService(renderer: StagePreviewFrameRenderer.basic()),
      imageGenService: _imageGenService,
      sessionStore: _sessionStore,
      modelAdapter: _modelAdapter,
      settingsProvider: () => _settingsRepository.current,
      chatApiKeyProvider: _settingsRepository.readChatApiKey,
      imageApiKeyProvider: _settingsRepository.readImageApiKey,
      activeContextProvider: () => _activeContextProvider(),
    );
    _controller = controller;
    controller.addListener(_onControllerChanged);
    try {
      await controller.restoreFromStore();
    } catch (_) {
      // 会话记录损坏时从空白历史继续，不影响编辑。
    }
    if (_disposed || generation != _bindGeneration) return;
    _attachWritableSession(workspace);
    _lastActionMessage = null;
    _lastErrorText = null;
    notifyListeners();
  }

  Future<void> unbind() async {
    _bindGeneration++;
    await _detachController();
    _workspace = null;
    _originalProject = null;
    _lastActionMessage = null;
    _lastActionIsError = false;
    _lastErrorText = null;
    notifyListeners();
  }

  Future<void> _detachController() async {
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      controller.removeListener(_onControllerChanged);
      try {
        controller.stop();
      } catch (_) {}
      controller.dispose();
    }
  }

  void _onControllerChanged() {
    if (_disposed) return;
    notifyListeners();
  }

  void _onHostChanged() {
    if (_disposed) return;
    notifyListeners();
  }

  void _attachWritableSession(EditorWorkspaceService workspace) {
    final writer = workspace.currentWriter;
    if (writer != null &&
        writer.ownerKind == EditorSessionOwnerKind.builtinAgent &&
        writer.permission.canWrite) {
      _controller?.attachSession(writer);
      return;
    }
    if (writer != null) return;
    try {
      final session = workspace.openSession(
        ownerKind: EditorSessionOwnerKind.builtinAgent,
        permission: const SessionPermission.readWrite(),
      );
      _controller?.attachSession(session);
    } on EditorToolError catch (error) {
      _lastErrorText = error.message;
    }
  }

  EditorSession? _activeWriterSession() {
    final workspace = _workspace;
    if (workspace == null) return null;
    final writer = workspace.currentWriter;
    if (writer != null &&
        writer.ownerKind == EditorSessionOwnerKind.builtinAgent &&
        writer.permission.canWrite) {
      return writer;
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // AgentChatPanel 视图模型
  // ---------------------------------------------------------------------------

  String get workingCopyName {
    final title = _originalProject?.title;
    if (title == null || title.isEmpty) return '工作副本';
    return '$title · 工作副本';
  }

  String get writableScopeLabel => '全作品';

  EditorActiveContext? get activeContext {
    if (!isReady) return null;
    final context = _activeContextProvider();
    if (context.sceneRef == null &&
        context.beatRef == null &&
        context.commandRefs.isEmpty) {
      return null;
    }
    return context;
  }

  BuiltinAgentRunState get runState =>
      _controller?.state ?? BuiltinAgentRunState.idle;

  bool get isRunning =>
      runState == BuiltinAgentRunState.running ||
      runState == BuiltinAgentRunState.awaitingImageConfirmation;

  String get statusLabel {
    if (_lastErrorText != null && runState == BuiltinAgentRunState.idle) {
      return '待处理';
    }
    return switch (runState) {
      BuiltinAgentRunState.idle => '空闲',
      BuiltinAgentRunState.running => '正在检查并修改工作副本',
      BuiltinAgentRunState.awaitingImageConfirmation => '等待确认生图',
      BuiltinAgentRunState.stopped => '已停止',
      BuiltinAgentRunState.failed => '运行失败',
      BuiltinAgentRunState.completed => '已交付',
    };
  }

  String? get errorText => _controller?.lastError ?? _lastErrorText;

  String? get noticeText => _controller?.lastNotice;

  List<AgentChatMessageView> get messageViews {
    final controller = _controller;
    if (controller == null) return const [];
    final views = <AgentChatMessageView>[];
    final messages = controller.messages;
    for (var i = 0; i < messages.length; i++) {
      final message = messages[i];
      final role = switch (message.role) {
        AgentMessageRole.user => AgentChatRole.user,
        AgentMessageRole.assistant => AgentChatRole.assistant,
        AgentMessageRole.system || AgentMessageRole.tool => AgentChatRole.system,
      };
      final toolSummary = message.role == AgentMessageRole.tool
          ? '工具 · ${message.toolName ?? '执行完成'}'
          : null;
      views.add(
        AgentChatMessageView(
          id: 'msg-$i',
          role: role,
          body: message.text,
          toolSummary: toolSummary,
        ),
      );
    }
    final proposal = controller.pendingImageProposal;
    if (proposal != null) {
      views.add(
        AgentChatMessageView(
          id: 'proposal-${proposal.proposalId}',
          role: AgentChatRole.assistant,
          body: '',
          proposal: proposal,
          proposalImages: controller.lastGeneratedImages,
          proposalFailure: controller.lastImageGenResult?.failure,
          proposalDownloadHost: proposal.serviceDomain,
        ),
      );
    }
    return views;
  }

  List<AgentShotChecklistItem> get checklist {
    final controller = _controller;
    if (controller == null) return const [];
    return [
      for (final constraint in controller.constraints)
        if (constraint.active)
          AgentShotChecklistItem(
            id: constraint.id,
            label: constraint.text,
            kind: switch (constraint.kind) {
              ConstraintKind.hardRequirement =>
                AgentShotChecklistKind.hardRequirement,
              ConstraintKind.preference => AgentShotChecklistKind.preference,
              ConstraintKind.inference => AgentShotChecklistKind.inference,
            },
            completed: false,
          ),
    ];
  }

  AgentDeliverySummary? get deliverySummary {
    final delivery = _controller?.lastDelivery;
    if (delivery == null) return null;
    final statusLabel = switch (delivery.verdict) {
      PreviewVerdict.passed => '通过',
      PreviewVerdict.partial => '部分通过',
      PreviewVerdict.failed => '未通过',
    };
    return AgentDeliverySummary(
      versionLabel: 'v${delivery.revision}',
      statusLabel: statusLabel,
      warnings: delivery.unresolvedIssues,
      visuallyVerified: delivery.visualVerified,
      manualReviewNote: delivery.visualPendingReview
          ? '视觉检查尚未人工复核，请播放确认。'
          : (delivery.summary.trim().isEmpty ? null : delivery.summary),
    );
  }

  AgentProposalActions get proposalActions {
    final controller = _controller;
    if (controller == null) return const AgentProposalActions();
    return AgentProposalActions(
      onConfirm: () {
        final proposal = controller.pendingImageProposal;
        if (proposal == null) return;
        unawaited(
          controller.confirmPendingProposal(
            confirmationFingerprint: proposal.confirmationFingerprint,
            requestId: proposal.proposalId,
            continueRun: true,
          ),
        );
      },
      onTextOnly: () => unawaited(
        controller.rejectPendingProposal(reason: '用户选择仅使用文字稿'),
      ),
      onSkip: () => unawaited(
        controller.rejectPendingProposal(reason: '用户跳过本次生图'),
      ),
      onCancel: controller.stop,
      onAbandon: controller.stop,
      onDiscard: () => unawaited(
        controller.rejectPendingProposal(reason: '用户放弃生成图'),
      ),
      onApplyToBeat: (image) {
        final proposal = controller.pendingImageProposal;
        if (proposal == null) return;
        final index = controller.lastGeneratedImages.indexWhere(
          (item) => item.sha256 == image.sha256,
        );
        if (index < 0) return;
        unawaited(
          controller.adoptGeneratedImage(
            proposalId: proposal.proposalId,
            imageIndex: index,
            continueRun: true,
          ),
        );
      },
    );
  }

  // ---------------------------------------------------------------------------
  // 动作
  // ---------------------------------------------------------------------------

  Future<void> sendMessage(
    String text,
    List<AgentAttachmentDraft> attachments,
  ) async {
    final controller = _controller;
    final workspace = _workspace;
    if (controller == null || workspace == null) {
      _setNotice('剧情助手尚未就绪，请稍后再试', isError: true);
      return;
    }
    if (!isChatConfigured) {
      _setNotice('尚未配置对话模型，请先在 AI 设置中填写服务地址与模型', isError: true);
      return;
    }
    final trimmed = text.trim();
    if (trimmed.isEmpty && attachments.isEmpty) return;
    if (_activeWriterSession() == null &&
        workspace.currentWriter == null &&
        controller.session != null &&
        !controller.session!.canWrite) {
      _attachWritableSession(workspace);
    }
    _lastErrorText = null;
    await controller.sendUserMessage(trimmed);
  }

  void stop() {
    final controller = _controller;
    if (controller == null) return;
    controller.stop();
    _setNotice('已停止当前运行，可继续调整后重试');
  }

  Future<void> playWorkingCopy() async {
    final workspace = _workspace;
    if (workspace == null) return;
    await _onPlayWorkingCopy(workspace.project);
  }

  void compareBeforeAfter() {
    final original = _originalProject;
    final workspace = _workspace;
    if (original == null || workspace == null) return;
    _onCompareBeforeAfter(original, workspace.project);
  }

  void locateIssue() {
    final issues = _controller?.lastDelivery?.unresolvedIssues ?? const <String>[];
    _onLocateIssue(issues);
  }

  Future<void> mergeBackToOriginal() async {
    if (_busy) return;
    final workspace = _workspace;
    final session = _activeWriterSession();
    if (workspace == null || session == null) {
      _setNotice('当前没有可合并的工作副本写会话，请先继续对话或停止并接管', isError: true);
      return;
    }
    _busy = true;
    notifyListeners();
    try {
      final result = await workspace.mergeBackToOriginal(
        sessionId: session.id,
        leaseToken: session.leaseToken!,
      );
      _lastErrorText = null;
      _originalProject = result.project;
      _setNotice('已合并回原作品：${result.project.title}（${result.snapshotName}）');
      _onProjectMerged(result.project);
    } on EditorToolError catch (error) {
      _lastErrorText = error.message;
      _setNotice(error.message, isError: true);
    } catch (_) {
      const message = '合并失败，原作品未被修改';
      _lastErrorText = message;
      _setNotice(message, isError: true);
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> saveAsNewProject() async {
    if (_busy) return;
    final workspace = _workspace;
    final original = _originalProject;
    final session = _activeWriterSession();
    if (workspace == null || original == null || session == null) {
      _setNotice('当前没有可另存的工作副本写会话', isError: true);
      return;
    }
    _busy = true;
    notifyListeners();
    try {
      final saved = await workspace.saveAsNewProject(
        sessionId: session.id,
        leaseToken: session.leaseToken!,
        title: '${original.title}（助手副本）',
      );
      _lastErrorText = null;
      _setNotice('已另存为新作品「${saved.title}」');
      _onProjectSavedAsNew(saved);
    } on EditorToolError catch (error) {
      _lastErrorText = error.message;
      _setNotice(error.message, isError: true);
    } catch (_) {
      const message = '另存为新作品失败，请稍后重试';
      _lastErrorText = message;
      _setNotice(message, isError: true);
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> discardCopy() async {
    final controller = _controller;
    final workspace = _workspace;
    final projectId = workspace?.projectId ?? _originalProject?.id;
    if (controller != null) {
      controller.stop();
    }
    if (projectId != null) {
      try {
        await _sessionStore.cleanupTempForProject(projectId);
      } catch (_) {}
    }
    _setNotice('已放弃工作副本，原作品未受影响');
  }

  // ---------------------------------------------------------------------------
  // MCP 外部会话联动
  // ---------------------------------------------------------------------------

  List<McpSessionGrant> _activeExternalSessions() {
    final host = _mcpIpcHost;
    final projectId = _workspace?.projectId ?? _originalProject?.id;
    if (host == null || projectId == null) return const [];
    final sessions = <McpSessionGrant>[];
    for (final client in host.auth.clients) {
      if (!client.isActive || !client.isAuthorized) continue;
      for (final session in host.auth.sessionsForClient(client.clientId)) {
        if (session.projectId != projectId || !session.active) continue;
        if (session.writeRevoked) continue;
        sessions.add(session);
      }
    }
    sessions.sort((a, b) {
      if (a.writable == b.writable) {
        return b.createdAt.compareTo(a.createdAt);
      }
      return a.writable ? -1 : 1;
    });
    return sessions;
  }

  EditorExternalSessionInfo? get mcpSessionStatus {
    final host = _mcpIpcHost;
    final sessions = _activeExternalSessions();
    if (host == null || sessions.isEmpty) return null;
    final session = sessions.first;
    final client = host.auth.client(session.clientId);
    final canWrite = session.writable;
    final scope = canWrite ? session.writeScope : session.readScope;
    return EditorExternalSessionInfo(
      sessionId: session.sessionId,
      clientId: session.clientId,
      clientName: client?.clientName ?? session.clientId,
      canWrite: canWrite,
      writeScope: scope,
    );
  }

  Future<void> takeOverExternalSessions() async {
    final host = _mcpIpcHost;
    final projectId = _workspace?.projectId ?? _originalProject?.id;
    if (host == null || projectId == null) return;
    await host.takeoverProject(projectId);
    final workspace = _workspace;
    if (workspace != null) {
      final writer = workspace.currentWriter;
      if (writer != null && writer.ownerKind == EditorSessionOwnerKind.mcp) {
        try {
          workspace.takeover(ownerKind: EditorSessionOwnerKind.manual);
        } on EditorToolError catch (_) {}
      }
      if (_activeWriterSession() == null) {
        _attachWritableSession(workspace);
      }
    }
    _setNotice('已停止外部 MCP 写入并接管作品');
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // story_focus：只读温和定位
  // ---------------------------------------------------------------------------

  Future<Map<String, Object?>> handleStoryFocus({
    required String sessionId,
    required String projectId,
    String? sceneRef,
    String? beatRef,
    String? commandRef,
  }) async {
    final workspace = _workspace;
    if (!_pageMounted || !_pageActive) {
      return const <String, Object?>{
        'focused': false,
        'reason': 'editor_inactive',
      };
    }
    if (!_followEnabled) {
      return const <String, Object?>{
        'focused': false,
        'reason': 'follow_disabled',
      };
    }
    if (workspace == null || workspace.projectId != projectId) {
      return const <String, Object?>{
        'focused': false,
        'reason': 'project_not_open',
      };
    }
    final refs = workspace.refs;
    final sceneIndex = sceneRef == null
        ? null
        : refs.sceneIndex(sceneRef);
    final beatLocation = beatRef == null ? null : refs.beatLocation(beatRef);
    final commandLocation = commandRef == null
        ? null
        : refs.commandLocation(commandRef);
    if (sceneRef != null && sceneIndex == null) {
      return const <String, Object?>{
        'focused': false,
        'reason': 'invalid_scene_ref',
      };
    }
    if (beatRef != null && beatLocation == null) {
      return const <String, Object?>{
        'focused': false,
        'reason': 'invalid_beat_ref',
      };
    }
    if (commandRef != null && commandLocation == null) {
      return const <String, Object?>{
        'focused': false,
        'reason': 'invalid_command_ref',
      };
    }
    final targetScene =
        beatLocation?.scene ??
        commandLocation?.scene ??
        sceneIndex;
    if (targetScene == null) {
      return const <String, Object?>{
        'focused': false,
        'reason': 'no_target',
      };
    }
    final targetBeat =
        commandLocation?.beat ?? beatLocation?.beat;
    final targetCommand = commandLocation?.command;
    await _onStoryFocus(
      sceneIndex: targetScene,
      beatIndex: targetBeat,
      commandIndex: targetCommand,
    );
    return <String, Object?>{
      'focused': true,
      'sceneIndex': targetScene,
      'beatIndex': ?targetBeat,
      'commandIndex': ?targetCommand,
    };
  }

  Future<void> Function({
    required int sceneIndex,
    int? beatIndex,
    int? commandIndex,
  })?
  storyFocusCallback;

  Future<void> _onStoryFocus({
    required int sceneIndex,
    int? beatIndex,
    int? commandIndex,
  }) async {
    final callback = storyFocusCallback;
    if (callback == null) return;
    try {
      await callback(
        sceneIndex: sceneIndex,
        beatIndex: beatIndex,
        commandIndex: commandIndex,
      );
    } catch (_) {
      // 温和定位失败只降级，不影响外部调用流程。
    }
  }

  void _setNotice(String message, {bool isError = false}) {
    _lastActionMessage = message;
    _lastActionIsError = isError;
    _onNotice(message, isError: isError);
    notifyListeners();
  }

  void clearLastActionMessage() {
    if (_lastActionMessage == null) return;
    _lastActionMessage = null;
    _lastActionIsError = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _focusTargets.remove(this);
    _mcpIpcHost?.removeListener(_onHostChanged);
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      controller.removeListener(_onControllerChanged);
      try {
        controller.stop();
      } catch (_) {}
      controller.dispose();
    }
    super.dispose();
  }
}
